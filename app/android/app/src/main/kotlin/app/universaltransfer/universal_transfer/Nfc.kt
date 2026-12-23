package app.universaltransfer.universal_transfer

import android.content.ComponentName
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.cardemulation.CardEmulation
import android.nfc.cardemulation.HostApduService
import android.nfc.tech.IsoDep
import android.os.Bundle
import java.io.IOException

/** Phone-to-phone NFC: one phone reads, the other answers as a card. */
class Nfc(private val a: MainActivity) {
    private val adapter: NfcAdapter? = NfcAdapter.getDefaultAdapter(a)
    private var tag: IsoDep? = null

    fun card(on: Boolean) {
        CardService.enabled = on
        val n = adapter ?: return
        val e = try {
            CardEmulation.getInstance(n)
        } catch (_: UnsupportedOperationException) {
            return
        }
        if (on) {
            if (!n.isEnabled) throw Shown("Turn on NFC in the phone's settings")
            e.setPreferredService(a, ComponentName(a, CardService::class.java))
        } else {
            e.unsetPreferredService(a)
        }
    }

    fun reader(on: Boolean) {
        val n = adapter ?: return
        if (!on) {
            n.disableReaderMode(a)
            val t = tag
            tag = null
            Thread { runCatching { t?.close() } }.start()
            return
        }
        if (!n.isEnabled) throw Shown("Turn on NFC in the phone's settings")
        val flags = NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
        n.enableReaderMode(a, ::found, flags, Bundle().apply {
            // The default check interrupts long exchanges.
            putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 1000)
        })
    }

    private fun found(t: Tag) {
        val d = IsoDep.get(t) ?: return
        try {
            d.connect()
            d.timeout = 5000
        } catch (_: IOException) {
            return
        }
        tag = d
        // Twelve bytes go to the command's own header.
        val max = if (d.isExtendedLengthApduSupported) minOf(d.maxTransceiveLength - 12, 4000) else 240
        Events.send("nfcTag", "max" to max)
    }

    fun send(b: ByteArray): ByteArray = (tag ?: throw Shown("The phones moved apart")).transceive(b)
}

/** Android starts this when a reader asks for the app's identifier. */
class CardService : HostApduService() {
    override fun processCommandApdu(apdu: ByteArray, extras: Bundle?): ByteArray? {
        if (!enabled || Events.sink == null) return byteArrayOf(0x6A, 0x82.toByte())
        current = this
        Events.send("apdu", "data" to apdu)
        return null // Dart answers through reply().
    }

    override fun onDeactivated(reason: Int) {
        if (current === this) current = null
        Events.send("nfcCardLost")
    }

    companion object {
        @Volatile var enabled = false

        @Volatile private var current: CardService? = null

        fun reply(b: ByteArray) {
            current?.sendResponseApdu(b)
        }
    }
}
