package app.universaltransfer.universal_transfer

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.ParcelFileDescriptor
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The cable, with Android's accessory protocol. A computer or another Android
 * phone is the host and this phone the accessory, or the other way round.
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
        if (p.host) {
            talking = true
            Events.send("usbOpen", "host" to true)
        }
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
                        Events.send("usbOpen", "host" to false)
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

    fun host() {
        checkAccessory()
        if (pipe != null || um.accessoryList?.isNotEmpty() == true) return // The other end drives.
        val d = um.deviceList.values.firstOrNull { isAccessory(it) || it.interfaceCount > 0 && it.deviceClass != UsbConstants.USB_CLASS_HUB }
            ?: throw Shown("Nothing found on the cable. If the phones just charge, unplug and turn the cable around.")
        if (!isAccessory(d)) switchToAccessory(d)
        val until = System.currentTimeMillis() + 15_000
        while (System.currentTimeMillis() < until) {
            val x = um.deviceList.values.firstOrNull(::isAccessory)
            if (x != null) return openHost(x)
            Thread.sleep(250)
        }
        throw Shown("The other phone did not answer. Open the app there and unlock it.")
    }

    private fun isAccessory(d: UsbDevice) = d.vendorId == 0x18D1 && d.productId in 0x2D00..0x2D05

    private fun switchToAccessory(d: UsbDevice) {
        if (!allowed(d)) throw Shown("Allow access to the cable to continue")
        val c = um.openDevice(d) ?: throw Shown("The cable could not be opened")
        try {
            val v = ByteArray(2)
            val n = c.controlTransfer(0xC0, 51, 0, 0, v, 2, 2000)
            if (n < 2 || v[0].toInt() == 0 && v[1].toInt() == 0) {
                throw Shown("The device on the cable is not an Android phone. For an iPhone, use a tap, a code or Bluetooth.")
            }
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

    private fun openHost(d: UsbDevice) {
        if (!allowed(d)) throw Shown("Allow access to the cable to continue")
        val c: UsbDeviceConnection = um.openDevice(d) ?: throw Shown("The cable could not be opened")
        val f = d.getInterface(0)
        c.claimInterface(f, true)
        var rx: UsbEndpoint? = null
        var tx: UsbEndpoint? = null
        for (k in 0 until f.endpointCount) {
            val e = f.getEndpoint(k)
            if (e.type != UsbConstants.USB_ENDPOINT_XFER_BULK) continue
            if (e.direction == UsbConstants.USB_DIR_IN) rx = e else tx = e
        }
        if (rx == null || tx == null) throw Shown("The cable could not be opened")
        start(object : Pipe {
            override val host = true
            override fun read(b: ByteArray): Int {
                val n = c.bulkTransfer(rx, b, b.size, 500)
                // -1 means a timeout as well as an unplugged cable.
                if (n < 0 && um.deviceList.values.none(::isAccessory)) throw IOException("unplugged")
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
        const val MAX_WAITING = 4 shl 20
    }
}
