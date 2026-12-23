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
    fun startHotspot(r: MainActivity.Reply) {
        if (Build.VERSION.SDK_INT < 26) throw Shown("This phone is too old to create a temporary network")
        hotspot?.let { return r.ok(details(it)) }
        if (Build.VERSION.SDK_INT < 33) {
            val lm = a.getSystemService(Context.LOCATION_SERVICE) as LocationManager
            val on = if (Build.VERSION.SDK_INT >= 28) lm.isLocationEnabled else lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) || lm.isProviderEnabled(LocationManager.GPS_PROVIDER)
            if (!on) throw Shown("Turn on Location first. This Android version needs it to create the network.")
        }
        wm.startLocalOnlyHotspot(object : WifiManager.LocalOnlyHotspotCallback() {
            override fun onStarted(h: WifiManager.LocalOnlyHotspotReservation) {
                hotspot = h
                r.guard { r.ok(details(h)) }
            }

            override fun onStopped() {
                hotspot = null
            }

            override fun onFailed(reason: Int) = r.fail(
                Shown(
                    when (reason) {
                        ERROR_TETHERING_DISALLOWED -> "This phone's owner has turned hotspots off"
                        ERROR_INCOMPATIBLE_MODE -> "Turn off the phone's own hotspot first"
                        else -> "The temporary network could not be created"
                    },
                ),
            )
        }, main)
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
        if (!wm.isWifiEnabled) wm.isWifiEnabled = true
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
