package app.universaltransfer.universal_transfer

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbConfiguration
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.hardware.usb.UsbRequest
import android.os.Build
import android.os.ParcelFileDescriptor
import androidx.annotation.RequiresApi
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/**
 * The cable. With another Android phone or a computer it uses Android's
 * accessory protocol, in which either side can be the host. An iPhone in this
 * phone's port gives a plain pipe, and Dart speaks the iPhone's protocol.
 */
class Usb(private val a: MainActivity) {
    private val um = a.getSystemService(Context.USB_SERVICE) as UsbManager
    private var pipe: Pipe? = null

    /** Bytes given to Dart that it has not dealt with yet. */
    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN")
    private val lock = Object()
    private var waiting = 0

    /** A conversation is going on. The first bytes after a quiet cable start one. */
    @Volatile private var talking = false

    @Volatile private var closedAt = 0L

    private interface Pipe {
        val host: Boolean

        /** Returns 0 when nothing came yet, and throws when unplugged. */
        fun read(b: ByteArray): Int
        fun write(b: ByteArray)
        fun close()
    }

    fun ack(n: Int) = synchronized(lock) {
        waiting -= n
        lock.notifyAll()
    }

    fun write(b: ByteArray) = (pipe ?: throw IOException("The cable was unplugged")).write(b)

    /** Ends the conversation but keeps the cable, so the next one can start. */
    fun close() {
        talking = false
        closedAt = System.currentTimeMillis()
        synchronized(lock) {
            waiting = 0
            lock.notifyAll()
        }
        pipe?.let { if (it.host) stop() }
    }

    fun stop() {
        pipe?.close()
        pipe = null
    }

    private fun start(p: Pipe) {
        pipe = p
        if (p.host) talking = true
        Thread({
            val b = ByteArray(16384)
            try {
                while (pipe === p) {
                    val n = p.read(b)
                    if (n <= 0) continue
                    if (!talking) {
                        // Leftovers of the conversation that just ended.
                        if (System.currentTimeMillis() - closedAt < 300) continue
                        talking = true
                        synchronized(lock) { waiting = 0 }
                        Events.send("usbOpen")
                    }
                    synchronized(lock) {
                        waiting += n
                        Events.send("usbData", "data" to b.copyOf(n))
                        while (waiting > MAX_WAITING && talking && pipe === p) lock.wait(1000)
                    }
                }
            } catch (_: Exception) {
            }
            if (pipe === p) {
                stop()
                talking = false
                Events.send("usbClosed")
            }
        }, "usb-read").start()
    }

    // ---- this phone as the accessory ----

    fun checkAccessory() {
        if (pipe != null) return
        val acc = um.accessoryList?.firstOrNull { it.manufacturer == NAME && it.model == NAME } ?: return
        Thread {
            if (allowed(acc)) openAccessory(acc)
        }.start()
    }

    @Synchronized
    private fun openAccessory(acc: UsbAccessory) {
        if (pipe != null) return
        val fd: ParcelFileDescriptor = um.openAccessory(acc) ?: return
        val i = FileInputStream(fd.fileDescriptor)
        val o = FileOutputStream(fd.fileDescriptor)
        start(object : Pipe {
            override val host = false
            override fun read(b: ByteArray): Int = i.read(b).also { if (it < 0) throw IOException("unplugged") }
            override fun write(b: ByteArray) = synchronized(o) {
                var at = 0
                while (at < b.size) {
                    val n = minOf(16384, b.size - at)
                    o.write(b, at, n)
                    at += n
                }
            }
            override fun close() = fd.close()
        })
    }

    // ---- this phone as the host ----

    /** Devices that turned out to be something else, until they are unplugged. */
    private val others = mutableSetOf<String>()

    /**
     * Opens the phone in this phone's own port. Says which kind it is, or
     * "none" while there is no phone or the other end drives the cable.
     */
    fun host(): String {
        checkAccessory()
        if (pipe != null || um.accessoryList?.isNotEmpty() == true) return "none"
        val all = um.deviceList.values
        others.retainAll(all.map { it.deviceName }.toSet())
        all.firstOrNull(::isAccessory)?.let { return openAndroid(it) }
        all.firstOrNull { it.vendorId == APPLE && mux(it) != null }?.let { return openApple(it) }
        val d = all.firstOrNull { it.deviceName !in others && it.vendorId != APPLE && mayBePhone(it) } ?: return "none"
        try {
            switchToAccessory(d)
        } catch (e: Shown) {
            others += d.deviceName
            throw e
        }
        val until = System.currentTimeMillis() + 15_000
        while (System.currentTimeMillis() < until) {
            um.deviceList.values.firstOrNull(::isAccessory)?.let { return openAndroid(it) }
            Thread.sleep(250)
        }
        throw Shown("The other phone did not answer. Open the app there and unlock it.")
    }

    private fun isAccessory(d: UsbDevice) = d.vendorId == 0x18D1 && d.productId in 0x2D00..0x2D05

    /** Hubs, keyboards, drives and the like say what they are. Phones do not. */
    private fun mayBePhone(d: UsbDevice): Boolean {
        if (d.deviceClass == UsbConstants.USB_CLASS_HUB) return false
        val known = setOf(
            UsbConstants.USB_CLASS_HID, UsbConstants.USB_CLASS_MASS_STORAGE, UsbConstants.USB_CLASS_AUDIO,
            UsbConstants.USB_CLASS_VIDEO, UsbConstants.USB_CLASS_PRINTER, UsbConstants.USB_CLASS_HUB,
        )
        return (0 until d.interfaceCount).any { d.getInterface(it).interfaceClass !in known }
    }

    private fun switchToAccessory(d: UsbDevice) {
        if (!allowed(d)) throw Shown("Allow access to the cable to continue. Unplug it and plug it in to be asked again.")
        val c = um.openDevice(d) ?: throw Shown("The cable could not be opened")
        try {
            val v = ByteArray(2)
            val n = c.controlTransfer(0xC0, 51, 0, 0, v, 2, 2000)
            if (n < 2 || v[0].toInt() == 0 && v[1].toInt() == 0) throw Shown("The device on the cable is not a phone that this app knows")
            for ((k, s) in listOf(NAME, NAME, NAME, "1.0", "", "1").withIndex()) {
                val b = s.toByteArray() + 0
                if (k == 4) continue // No web page to offer when the app is missing.
                c.controlTransfer(0x40, 52, 0, k, b, b.size, 2000)
            }
            c.controlTransfer(0x40, 53, 0, 0, null, 0, 2000)
        } finally {
            c.close()
        }
        Thread.sleep(700)
    }

    private fun openAndroid(d: UsbDevice): String {
        if (!allowed(d)) throw Shown("Allow access to the cable to continue")
        val c = um.openDevice(d) ?: throw Shown("The cable could not be opened")
        begin(c, d.getInterface(0), d)
        return "android"
    }

    /** The set-up of an iPhone in which it accepts connections to its apps. */
    private fun mux(d: UsbDevice): Pair<UsbConfiguration, UsbInterface>? {
        for (k in d.configurationCount - 1 downTo 0) {
            val g = d.getConfiguration(k)
            for (i in 0 until g.interfaceCount) {
                val f = g.getInterface(i)
                if (f.interfaceClass == 255 && f.interfaceSubclass == 254 && f.interfaceProtocol == 2) return g to f
            }
        }
        return null
    }

    private fun openApple(d: UsbDevice): String {
        if (!allowed(d)) throw Shown("Allow access to the cable to continue")
        val (g, f) = mux(d)!!
        val c = um.openDevice(d) ?: throw Shown("The cable could not be opened")
        // The iPhone starts out as a camera, and Android's own photo import may
        // hold on to it. It has to let go before the set-up can change.
        for (i in 0 until d.interfaceCount) {
            val x = d.getInterface(i)
            if (c.claimInterface(x, true)) c.releaseInterface(x)
        }
        if (!c.setConfiguration(g)) {
            c.close()
            throw Shown("Another app is using the iPhone. Close it, or unplug the cable and plug it in again.")
        }
        begin(c, f, d)
        return "iphone"
    }

    private fun begin(c: UsbDeviceConnection, f: UsbInterface, d: UsbDevice) {
        var rx: UsbEndpoint? = null
        var tx: UsbEndpoint? = null
        for (k in 0 until f.endpointCount) {
            val e = f.getEndpoint(k)
            if (e.type != UsbConstants.USB_ENDPOINT_XFER_BULK) continue
            if (e.direction == UsbConstants.USB_DIR_IN) rx = e else tx = e
        }
        if (rx == null || tx == null || !c.claimInterface(f, true)) {
            c.close()
            throw Shown("The cable could not be opened")
        }
        fun gone() = um.deviceList.values.none { it.deviceName == d.deviceName }
        val reader = if (Build.VERSION.SDK_INT >= 26) Ahead(c, rx, ::gone) else null
        start(object : Pipe {
            override val host = true
            override fun read(b: ByteArray): Int {
                if (reader != null && Build.VERSION.SDK_INT >= 26) return reader.read(b)
                val n = c.bulkTransfer(rx, b, b.size, 2000)
                // -1 means a timeout as well as an unplugged cable.
                if (n < 0 && gone()) throw IOException("unplugged")
                return maxOf(n, 0)
            }
            override fun write(b: ByteArray) = synchronized(tx) {
                var at = 0
                while (at < b.size) {
                    val n = c.bulkTransfer(tx, b, at, minOf(16384, b.size - at), 10_000)
                    if (n <= 0) throw IOException("The cable was unplugged")
                    at += n
                }
            }
            override fun close() {
                c.releaseInterface(f)
                c.close()
            }
        })
    }

    /** Keeps several reads waiting, so that the other end never has to pause. */
    @RequiresApi(26)
    private class Ahead(private val c: UsbDeviceConnection, rx: UsbEndpoint, private val gone: () -> Boolean) {
        init {
            repeat(4) {
                val r = UsbRequest()
                val b = ByteBuffer.allocateDirect(16384)
                if (r.initialize(c, rx)) {
                    r.clientData = b
                    r.queue(b)
                }
            }
        }

        fun read(to: ByteArray): Int {
            val r = try {
                c.requestWait(500)
            } catch (_: TimeoutException) {
                if (gone()) throw IOException("unplugged")
                return 0
            } ?: throw IOException("unplugged")
            val b = r.clientData as ByteBuffer
            b.flip()
            val n = b.remaining()
            b.get(to, 0, n)
            b.clear()
            if (!r.queue(b)) throw IOException("unplugged")
            return n
        }
    }

    // ---- permission ----

    private fun allowed(x: Any): Boolean {
        fun has() = if (x is UsbDevice) um.hasPermission(x) else um.hasPermission(x as UsbAccessory)
        if (has()) return true
        val done = CountDownLatch(1)
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) = done.countDown()
        }
        val filter = IntentFilter(ASK)
        if (Build.VERSION.SDK_INT >= 33) a.registerReceiver(r, filter, Context.RECEIVER_NOT_EXPORTED) else a.registerReceiver(r, filter)
        try {
            // Android fills in the answer, so the intent has to be mutable.
            val flags = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            val p = PendingIntent.getBroadcast(a, 0, Intent(ASK).setPackage(a.packageName), flags)
            if (x is UsbDevice) um.requestPermission(x, p) else um.requestPermission(x as UsbAccessory, p)
            done.await(60, TimeUnit.SECONDS)
        } finally {
            a.unregisterReceiver(r)
        }
        return has()
    }

    private companion object {
        const val NAME = "Universal Transfer"
        const val ASK = "app.universaltransfer.USB_PERMISSION"
        const val APPLE = 0x05AC
        const val MAX_WAITING = 4 shl 20
    }
}
