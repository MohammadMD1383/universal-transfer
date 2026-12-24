package app.universaltransfer.universal_transfer

import android.Manifest
import android.app.DownloadManager
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.nfc.NfcAdapter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.SystemClock
import android.provider.ContactsContract
import android.provider.Settings
import android.widget.Toast
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Sends events to Dart from any thread. */
object Events {
    private val main = Handler(Looper.getMainLooper())
    var sink: EventChannel.EventSink? = null

    fun send(kind: String, vararg data: Pair<String, Any?>) {
        val m = mapOf("e" to kind, *data)
        main.post { sink?.success(m) }
    }
}

/** An error whose message is shown to the person as it is. */
class Shown(message: String) : Exception(message)

class MainActivity : FlutterActivity() {
    private val io = Executors.newCachedThreadPool()
    private val main = Handler(Looper.getMainLooper())
    private val wifi by lazy { Wifi(this) }
    private val nfc by lazy { Nfc(this) }
    private val usb by lazy { Usb(this) }
    private val files by lazy { Files(this) }
    private val permissions by lazy { Permissions(this) }
    private var multicast: WifiManager.MulticastLock? = null
    private var shared = listOf<Map<String, Any?>>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, "universal_transfer/events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                Events.sink = sink
                usb.checkAccessory()
            }

            override fun onCancel(args: Any?) {
                Events.sink = null
            }
        })
        MethodChannel(messenger, "universal_transfer/native").setMethodCallHandler { call, result ->
            try {
                handle(call, Reply(result))
            } catch (e: Exception) {
                Reply(result).fail(e)
            }
        }
        take(intent, announce = false)
    }

    /** Answers once, on the main thread, whichever thread or callback finishes first. */
    inner class Reply(private val r: MethodChannel.Result) {
        private var used = false

        fun ok(v: Any? = null) = once { r.success(v.takeIf { it !is Unit }) }

        fun fail(e: Throwable) = once {
            r.error("failed", (e as? Shown)?.message ?: e.message ?: e.javaClass.simpleName, null)
        }

        private fun once(f: () -> Unit) {
            main.post {
                if (!used) {
                    used = true
                    f()
                }
            }
        }

        /** For work that runs after a question: a problem becomes an answer, not a crash. */
        fun guard(f: () -> Unit) = try {
            f()
        } catch (e: Throwable) {
            fail(e)
        }

        /** Runs slow work off the main thread. */
        fun later(f: () -> Any?) = io.execute {
            try {
                ok(f())
            } catch (e: Throwable) {
                fail(e)
            }
        }
    }

    private fun handle(c: MethodCall, r: Reply) {
        when (c.method) {
            "caps" -> r.ok(caps())
            "permissions" -> r.ok(permissions.list())
            "askPermission" -> permissions.ask(c.argument("id")!!, r)
            "permissionSettings" -> r.ok(permissions.openSettings())
            "startHotspot" -> withPermissions(Wifi.permissions()) { ok ->
                r.guard { if (ok) wifi.startHotspot(r) else throw Shown("Allow access to nearby devices to create the temporary Wi-Fi network") }
            }
            "joinWifi" -> wifi.join(c.argument("ssid")!!, c.argument("pass")!!, r)
            "saveWifi" -> wifi.save(c.argument("ssid")!!, c.argument("pass")!!, r)
            "stopWifi" -> r.ok(wifi.stop())
            "bluetoothOn" -> bluetoothOn(c.argument("ask")!!, r)
            "nfcCard" -> r.ok(nfc.card(c.argument("on")!!))
            "nfcReply" -> r.ok(CardService.reply(c.argument("data")!!))
            "nfcReader" -> r.ok(nfc.reader(c.argument("on")!!))
            "nfcSend" -> r.later { nfc.send(c.argument("data")!!) }
            "usbHost" -> r.later { usb.host() }
            "usbWrite" -> r.later { usb.write(c.argument("data")!!) }
            "usbAck" -> r.ok(usb.ack(c.argument("n")!!))
            "usbClose" -> r.ok(usb.close())
            "export" -> withPermissions(Files.exportPermissions()) { _ ->
                r.later { files.export(c.argument("path")!!, c.argument("name")!!) }
            }
            "pickFolder" -> pickFolder(r)
            "openContent" -> r.later { files.open(c.argument("uri")!!, c.argument<Number>("start")!!.toLong()) }
            "readContent" -> r.later { files.read(c.argument("id")!!, c.argument("n")!!) }
            "closeContent" -> r.later { files.close(c.argument("id")!!) }
            "contentFd" -> r.later { files.number(c.argument("uri")!!) }
            "closeFd" -> r.later { files.closeNumber(c.argument("fd")!!) }
            "clipboard" -> r.later { files.clipboard() }
            "copySecret" -> r.ok(copySecret(c.argument("text")!!))
            "pickContact" -> withPermissions(listOf(Manifest.permission.READ_CONTACTS)) { ok ->
                r.guard { if (ok) pickContact(r) else throw Shown("Allow access to contacts, or type the contact in") }
            }
            "takeShared" -> {
                r.ok(shared)
                shared = emptyList()
            }
            "keepAwake" -> keepAwake(c.argument("on")!!, c.argument("text") ?: "", r)
            "multicast" -> r.ok(multicast(c.argument("on")!!))
            "listApps" -> r.later { files.apps() }
            "ownApp" -> r.ok(files.own())
            "packApp" -> r.later { files.pack(c.argument("package")!!) }
            "installApp" -> r.later { files.install(c.argument("uri")!!) }
            "openDownloads" -> r.ok(start(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS)))
            "shareFile" -> r.ok(shareFile(Uri.parse(c.argument("uri")!!)))
            "tetherSettings" -> r.ok(tetherSettings())
            "openMap" -> r.ok(start(Intent(Intent.ACTION_VIEW, Uri.parse(c.argument("url")!!))))
            "openLink" -> r.ok(open(c.argument("url")!!))
            else -> r.fail(Shown("Not available on this phone"))
        }
    }

    private fun caps(): Map<String, Any> {
        val p = packageManager
        val nfcOn = NfcAdapter.getDefaultAdapter(this) != null
        return mapOf(
            "hotspot" to (Build.VERSION.SDK_INT >= 26 && p.hasSystemFeature(PackageManager.FEATURE_WIFI)),
            "joinWifi" to p.hasSystemFeature(PackageManager.FEATURE_WIFI),
            "nfcRead" to nfcOn,
            "nfcCard" to (nfcOn && p.hasSystemFeature(PackageManager.FEATURE_NFC_HOST_CARD_EMULATION)),
            "usb" to (p.hasSystemFeature(PackageManager.FEATURE_USB_ACCESSORY) || p.hasSystemFeature(PackageManager.FEATURE_USB_HOST)),
            "apps" to true,
            "contacts" to true,
            "model" to Build.MODEL,
        )
    }

    // ---- questions to the person ----

    private var nextCode = 7100
    private val waiting = mutableMapOf<Int, (Boolean) -> Unit>()
    private val results = mutableMapOf<Int, (Int, Intent?) -> Unit>()

    fun withPermissions(l: List<String>, then: (Boolean) -> Unit) {
        val missing = l.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) return then(true)
        val code = nextCode++
        waiting[code] = then
        requestPermissions(missing.toTypedArray(), code)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grants: IntArray) {
        val w = waiting.remove(code) ?: return super.onRequestPermissionsResult(code, permissions, grants)
        w(grants.isNotEmpty() && grants.all { it == PackageManager.PERMISSION_GRANTED })
    }

    fun forResult(i: Intent, then: (Int, Intent?) -> Unit) {
        val code = nextCode++
        results[code] = then
        try {
            startActivityForResult(i, code)
        } catch (e: ActivityNotFoundException) {
            results.remove(code)
            throw Shown("This phone has no app for that")
        }
    }

    /**
     * Opens a page of the system where the person switches something on, and
     * closes it again as soon as [done]. [then] is called once this app is in
     * front again, because Android lets only such an app join a network.
     */
    fun settle(pages: List<Intent>, done: () -> Boolean, then: (Boolean) -> Unit) {
        val code = nextCode++
        val opened = pages.any {
            try {
                startActivityForResult(it, code)
                true
            } catch (_: Exception) {
                false // Not every phone has every page.
            }
        }
        if (!opened) return then(false)
        val start = SystemClock.elapsedRealtime()
        var left = false
        var closed = false
        var back = 0L
        main.post(object : Runnable {
            override fun run() {
                val now = SystemClock.elapsedRealtime()
                val here = hasWindowFocus()
                // The page takes a moment to appear.
                if (!here || now - start > 2_000) left = true
                if (!here) back = 0 else if (back == 0L) back = now
                if (isDestroyed) return
                if (done()) {
                    if (here && left) return then(true)
                    if (!closed) finishActivity(code)
                    closed = true
                } else if (here && left && now - back > 3_000) {
                    // Some switches need a moment before they count.
                    return then(false)
                }
                if (now - start > 120_000) return then(done())
                main.postDelayed(this, 250)
            }
        })
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        val f = results.remove(code) ?: return super.onActivityResult(code, result, data)
        f(result, data)
    }

    /** Whether Bluetooth is on. With [ask], first asks for what is missing: the permissions, then Bluetooth itself. */
    private fun bluetoothOn(ask: Boolean, r: Reply) {
        val a = (getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager?)?.adapter
            ?: throw Shown("This phone has no Bluetooth")
        val needed = if (Build.VERSION.SDK_INT >= 31) {
            listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_ADVERTISE)
        } else {
            listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        }
        val then = { ok: Boolean ->
            r.guard {
                if (!ok) throw Shown("Allow access to nearby devices to use Bluetooth")
                if (a.isEnabled || !ask) r.ok(a.isEnabled)
                // Since Android 13 no app can switch it on without this question.
                else forResult(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE)) { result, _ -> r.ok(result == RESULT_OK) }
            }
        }
        if (ask) withPermissions(needed, then)
        else then(needed.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED })
    }

    private fun pickFolder(r: Reply) = forResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)) { _, data ->
        val tree = data?.data
        if (tree == null) r.ok(emptyList<Any>()) else r.later { files.tree(tree) }
    }

    private fun pickContact(r: Reply) = forResult(Intent(Intent.ACTION_PICK, ContactsContract.Contacts.CONTENT_URI)) { _, data ->
        val u = data?.data
        if (u == null) r.ok() else r.later { files.contact(u) }
    }

    /** Kept out of keyboard suggestions and previews, and gone after a while. */
    private fun copySecret(text: String) {
        val m = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        m.setPrimaryClip(ClipData.newPlainText("", text).apply {
            description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
        })
    }

    /** Where the cable can be made to act as a network, for computers that know no other way. */
    private fun tetherSettings() = try {
        startActivity(Intent().setClassName("com.android.settings", "com.android.settings.TetherSettings"))
    } catch (_: Exception) {
        start(Intent(Settings.ACTION_WIRELESS_SETTINGS))
    }

    /** Offers a file from Downloads to other apps. */
    private fun shareFile(u: Uri) {
        if (u.scheme != "content") throw Shown("This file cannot be shared from here")
        val i = Intent(Intent.ACTION_SEND).setType(contentResolver.getType(u) ?: "*/*")
            .putExtra(Intent.EXTRA_STREAM, u).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        i.clipData = ClipData.newRawUri(null, u)
        start(Intent.createChooser(i, null))
    }

    // ---- things shared from other apps ----

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        take(intent, announce = true)
        usb.checkAccessory()
    }

    private fun take(i: Intent?, announce: Boolean) {
        if (i == null || i.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        if (i.action != Intent.ACTION_SEND && i.action != Intent.ACTION_SEND_MULTIPLE) return
        io.execute {
            val l = files.shared(i)
            if (l.isEmpty()) {
                main.post { Toast.makeText(this, "The other app did not allow this to be opened", Toast.LENGTH_LONG).show() }
                return@execute
            }
            main.post {
                if (announce) Events.send("shared", "items" to l) else shared = shared + l
                // Dart may have asked before a slow file was measured.
                if (!announce && Events.sink != null) {
                    Events.send("shared", "items" to shared)
                    shared = emptyList()
                }
            }
        }
    }

    // ---- staying alive ----

    private var awake = 0

    private fun keepAwake(on: Boolean, text: String, r: Reply) {
        awake = maxOf(0, awake + if (on) 1 else -1)
        if (!on) {
            if (awake == 0) stopService(Intent(this, TransferService::class.java))
            return r.ok()
        }
        val ask = if (Build.VERSION.SDK_INT >= 33) listOf(Manifest.permission.POST_NOTIFICATIONS) else emptyList()
        // Without the permission the transfer still runs, only its notice is hidden.
        withPermissions(ask) { _ ->
            if (awake > 0) {
                try {
                    startForegroundService(this, Intent(this, TransferService::class.java).putExtra("text", text))
                } catch (_: Exception) {
                    // Android refuses this while the app is in the background.
                }
            }
        }
        r.ok()
    }

    private fun startForegroundService(c: Context, i: Intent) {
        if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(i) else c.startService(i)
    }

    private fun multicast(on: Boolean) {
        if (on && multicast == null) {
            val m = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            multicast = m.createMulticastLock("universal_transfer").apply {
                setReferenceCounted(false)
                acquire()
            }
        } else if (!on) {
            multicast?.release()
            multicast = null
        }
    }

    /** Web links, and files this app has put in Downloads. */
    private fun open(url: String) {
        val u = Uri.parse(url)
        val i = Intent(Intent.ACTION_VIEW)
        when (u.scheme) {
            "http", "https" -> i.data = u
            "content" -> i.setDataAndType(u, contentResolver.getType(u) ?: "*/*")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            else -> throw Shown("This is not a web link")
        }
        start(i)
    }

    private fun start(i: Intent) {
        try {
            startActivity(i)
        } catch (e: ActivityNotFoundException) {
            throw Shown("No app here can open this")
        }
    }

    override fun onDestroy() {
        if (isFinishing) {
            wifi.stop()
            usb.stop()
            multicast(false)
            stopService(Intent(this, TransferService::class.java))
        }
        super.onDestroy()
    }
}
