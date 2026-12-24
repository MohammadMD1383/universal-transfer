package app.universaltransfer.universal_transfer

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiConfiguration
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.net.wifi.WifiNetworkSuggestion
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.widget.Toast
import androidx.annotation.RequiresApi

/** The temporary network: creating it, joining it, leaving it. */
@Suppress("DEPRECATION")
class Wifi(private val a: MainActivity) {
    private val wm = a.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val cm = a.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val main = Handler(Looper.getMainLooper())
    private var hotspot: WifiManager.LocalOnlyHotspotReservation? = null
    private var joined: ConnectivityManager.NetworkCallback? = null
    private var oldNetworkId = -1

    companion object {
        fun permissions(): List<String> = when {
            Build.VERSION.SDK_INT >= 33 -> listOf(Manifest.permission.NEARBY_WIFI_DEVICES)
            else -> listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        }
    }

    @SuppressLint("MissingPermission")
    fun startHotspot(r: MainActivity.Reply, again: Boolean = true) {
        if (Build.VERSION.SDK_INT < 26) throw Shown("This phone is too old to create a temporary network")
        hotspot?.let { return r.ok(details(it)) }
        if (Build.VERSION.SDK_INT < 33) {
            if (!located()) {
                val need = "Turn on Location. This Android version needs it to create the network."
                if (!again) throw Shown(need)
                say(need)
                return a.settle(listOf(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)), { located() }) { r.guard { startHotspot(r, again = false) } }
            }
        }
        wm.startLocalOnlyHotspot(object : WifiManager.LocalOnlyHotspotCallback() {
            override fun onStarted(h: WifiManager.LocalOnlyHotspotReservation) {
                hotspot = h
                r.guard { r.ok(details(h)) }
            }

            override fun onStopped() {
                hotspot = null
            }

            override fun onFailed(reason: Int) {
                val why = when (reason) {
                    ERROR_TETHERING_DISALLOWED -> "This phone's owner has turned hotspots off"
                    ERROR_INCOMPATIBLE_MODE -> "Turn off the phone's own hotspot first"
                    else -> "The temporary network could not be created"
                }
                if (reason != ERROR_INCOMPATIBLE_MODE || !again) return r.fail(Shown(why))
                // No app may switch that one off, or see whether it is off.
                say("Turn off the phone's own hotspot, then go back")
                val pages = listOf(Intent().setClassName("com.android.settings", "com.android.settings.TetherSettings"), Intent(Settings.ACTION_WIRELESS_SETTINGS))
                a.settle(pages, { false }) { r.guard { startHotspot(r, again = false) } }
            }
        }, main)
    }

    private fun say(t: String) = Toast.makeText(a, t, Toast.LENGTH_LONG).show()

    private fun located(): Boolean {
        val lm = a.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        return if (Build.VERSION.SDK_INT >= 28) lm.isLocationEnabled else lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) || lm.isProviderEnabled(LocationManager.GPS_PROVIDER)
    }

    @RequiresApi(26)
    private fun details(h: WifiManager.LocalOnlyHotspotReservation): Map<String, String> {
        if (Build.VERSION.SDK_INT >= 30) {
            val c = h.softApConfiguration
            val ssid = if (Build.VERSION.SDK_INT >= 33) c.wifiSsid.toString().removeSurrounding("\"") else c.ssid
            return mapOf("ssid" to (ssid ?: ""), "pass" to (c.passphrase ?: ""))
        }
        val c = h.wifiConfiguration!!
        return mapOf("ssid" to c.SSID.removeSurrounding("\""), "pass" to (c.preSharedKey ?: "").removeSurrounding("\""))
    }

    fun join(ssid: String, pass: String, r: MainActivity.Reply) {
        leave()
        if (wm.isWifiEnabled) return joinNow(ssid, pass, r)
        // Up to Android 9 an app may do it. After that only the person can.
        val pages = if (Build.VERSION.SDK_INT < 29) {
            wm.isWifiEnabled = true
            emptyList()
        } else {
            listOf(Intent(Settings.Panel.ACTION_WIFI), Intent(Settings.ACTION_WIFI_SETTINGS))
        }
        val then = { on: Boolean ->
            r.guard { if (on) joinNow(ssid, pass, r) else throw Shown("Turn on Wi-Fi to join the other device's network") }
        }
        if (pages.isEmpty()) awaitWifi(40, then) else a.settle(pages, { wm.isWifiEnabled }, then)
    }

    private fun awaitWifi(tries: Int, then: (Boolean) -> Unit) {
        if (wm.isWifiEnabled || tries == 0) then(wm.isWifiEnabled) else main.postDelayed({ awaitWifi(tries - 1, then) }, 250)
    }

    private fun joinNow(ssid: String, pass: String, r: MainActivity.Reply) {
        if (Build.VERSION.SDK_INT < 29) return joinOld(ssid, pass, r)
        val spec = WifiNetworkSpecifier.Builder().setSsid(ssid).apply { if (pass.isNotEmpty()) setWpa2Passphrase(pass) }.build()
        val req = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(spec)
            .build()
        val cb = callback(r)
        joined = cb
        cm.requestNetwork(req, cb, main, 60_000)
    }

    private fun callback(r: MainActivity.Reply) = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(n: Network) {
            // The new network has no internet, so without this Android would
            // keep sending our traffic over mobile data.
            cm.bindProcessToNetwork(n)
            r.ok()
        }

        override fun onLost(n: Network) {
            cm.bindProcessToNetwork(null)
        }

        override fun onUnavailable() {
            joined = null
            r.fail(Shown("The temporary network was not joined"))
        }
    }

    /** Android 9 and older. */
    private fun joinOld(ssid: String, pass: String, r: MainActivity.Reply) {
        val c = WifiConfiguration().apply {
            SSID = "\"$ssid\""
            if (pass.isEmpty()) allowedKeyManagement.set(WifiConfiguration.KeyMgmt.NONE) else preSharedKey = "\"$pass\""
        }
        val id = wm.addNetwork(c)
        if (id < 0) throw Shown("Join the network \"$ssid\" in Wi-Fi settings, then try again")
        oldNetworkId = id
        wm.disconnect()
        wm.enableNetwork(id, true)
        wm.reconnect()
        val until = System.currentTimeMillis() + 30_000
        val req = NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(n: Network) {
                main.post(object : Runnable {
                    // The callback may first report the network being left.
                    override fun run() {
                        if (wm.connectionInfo?.networkId == id) {
                            cm.bindProcessToNetwork(n)
                            r.ok()
                        } else if (System.currentTimeMillis() < until) {
                            main.postDelayed(this, 300)
                        }
                    }
                })
            }
        }
        joined = cb
        cm.requestNetwork(req, cb)
        main.postDelayed({ r.fail(Shown("The temporary network was not joined")) }, 31_000)
    }

    /** Keeps a network someone sent us, for normal use. */
    fun save(ssid: String, pass: String, r: MainActivity.Reply) {
        if (Build.VERSION.SDK_INT < 30) return join(ssid, pass, r)
        val s = WifiNetworkSuggestion.Builder().setSsid(ssid).apply { if (pass.isNotEmpty()) setWpa2Passphrase(pass) }.build()
        a.forResult(
            Intent(Settings.ACTION_WIFI_ADD_NETWORKS)
                .putParcelableArrayListExtra(Settings.EXTRA_WIFI_NETWORK_LIST, arrayListOf(s)),
        ) { _, _ -> r.ok() }
    }

    private fun leave() {
        joined?.let {
            try {
                cm.unregisterNetworkCallback(it)
            } catch (_: IllegalArgumentException) {
            }
            cm.bindProcessToNetwork(null)
        }
        joined = null
        if (oldNetworkId >= 0) {
            wm.removeNetwork(oldNetworkId)
            wm.reconnect()
            oldNetworkId = -1
        }
    }

    fun stop() {
        leave()
        if (Build.VERSION.SDK_INT >= 26) hotspot?.close()
        hotspot = null
    }
}
