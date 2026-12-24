package app.universaltransfer.universal_transfer

import android.Manifest
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.os.Parcelable
import android.provider.ContactsContract.Contacts
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.system.Os
import android.system.OsConstants
import android.webkit.MimeTypeMap
import java.io.File
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/** Files that Android hands out as content addresses, and the Downloads folder. */
class Files(private val c: Context) {
    private val resolver = c.contentResolver
    private val open = ConcurrentHashMap<Int, InputStream>()
    private val nextId = AtomicInteger()

    companion object {
        fun exportPermissions() =
            if (Build.VERSION.SDK_INT < 29) listOf(Manifest.permission.WRITE_EXTERNAL_STORAGE) else emptyList()
    }

    fun open(uri: String, start: Long): Int {
        val u = Uri.parse(uri)
        val s = if (u.scheme == "file" && File(u.path!!).canonicalPath.startsWith(cache.canonicalPath + "/")) {
            File(u.path!!).inputStream()
        } else {
            resolver.openInputStream(u) ?: throw Shown("A file could not be opened")
        }
        var left = start
        while (left > 0) {
            val n = s.skip(left)
            if (n > 0) {
                left -= n
            } else {
                if (s.read() < 0) break
                left--
            }
        }
        return nextId.incrementAndGet().also { open[it] = s }
    }

    /**
     * The number of an open file, from which several threads can read at once.
     * Null when the other app only offers a stream.
     */
    fun number(uri: String): Int? {
        val u = Uri.parse(uri)
        return try {
            val f = if (u.scheme == "file" && File(u.path!!).canonicalPath.startsWith(cache.canonicalPath + "/")) {
                ParcelFileDescriptor.open(File(u.path!!), ParcelFileDescriptor.MODE_READ_ONLY)
            } else {
                resolver.openFileDescriptor(u, "r") ?: return null
            }
            if (f.statSize < 0) {
                f.close()
                return null
            }
            Os.lseek(f.fileDescriptor, 0, OsConstants.SEEK_CUR)
            f.detachFd()
        } catch (_: Exception) {
            null
        }
    }

    fun closeNumber(fd: Int) = ParcelFileDescriptor.adoptFd(fd).close()

    fun read(id: Int, n: Int): ByteArray {
        val s = open[id] ?: return ByteArray(0)
        val b = ByteArray(n)
        var at = 0
        while (at < n) {
            val k = s.read(b, at, n - at)
            if (k < 0) break
            at += k
        }
        return if (at == n) b else b.copyOf(at)
    }

    fun close(id: Int) {
        open.remove(id)?.close()
    }

    /** Everything inside a folder the person picked, with paths relative to it. */
    fun tree(tree: Uri): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        val root = DocumentsContract.getTreeDocumentId(tree)
        val cols = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED)
        var name = "Folder"
        resolver.query(DocumentsContract.buildDocumentUriUsingTree(tree, root), cols, null, null, null)?.use {
            if (it.moveToFirst()) name = it.getString(1) ?: name
        }
        out += mapOf("name" to name, "dir" to true)
        val todo = ArrayDeque(listOf(root to name))
        while (todo.isNotEmpty()) {
            val (id, path) = todo.removeFirst()
            resolver.query(DocumentsContract.buildChildDocumentsUriUsingTree(tree, id), cols, null, null, null)?.use {
                while (it.moveToNext()) {
                    val child = it.getString(0)
                    val p = "$path/${it.getString(1)}"
                    if (it.getString(2) == Document.MIME_TYPE_DIR) {
                        out += mapOf("name" to p, "dir" to true)
                        todo += child to p
                    } else {
                        out += item(DocumentsContract.buildDocumentUriUsingTree(tree, child), p, if (it.isNull(3)) -1 else it.getLong(3), it.getLong(4))
                    }
                }
            }
        }
        return out
    }

    private val cache = File(c.cacheDir, "shared")

    private fun item(u: Uri, name: String, size: Long, modified: Long = 0): Map<String, Any?> {
        var uri = u
        var n = size
        if (n < 0) {
            // Some apps make the file on the fly and cannot say how long it is.
            cache.mkdirs()
            val f = File.createTempFile("in", null, cache)
            resolver.openInputStream(u)?.use { i -> f.outputStream().use { i.copyTo(it) } }
            uri = Uri.fromFile(f)
            n = f.length()
        }
        return mapOf("name" to name, "uri" to uri.toString(), "size" to n, "dir" to false, "modified" to modified.takeIf { it > 0 })
    }

    /** What another app sent through the share menu. */
    fun shared(i: Intent): List<Map<String, Any?>> {
        cache.listFiles()?.forEach { if (System.currentTimeMillis() - it.lastModified() > 86_400_000) it.delete() }
        val streams: List<Uri> = if (i.action == Intent.ACTION_SEND_MULTIPLE) list(i) else listOfNotNull(one(i))
        val out = items(streams)
        if (streams.isEmpty()) i.getStringExtra(Intent.EXTRA_TEXT)?.takeIf { it.isNotEmpty() }?.let { return listOf(mapOf("text" to it)) }
        return out
    }

    /** Files and pictures copied in another app. */
    fun clipboard(): List<Map<String, Any?>> {
        val d = (c.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip ?: return emptyList()
        return items((0 until d.itemCount).mapNotNull { d.getItemAt(it).uri })
    }

    private fun items(streams: List<Uri>): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        for (u in streams) {
            // Only content addresses: a file path could point into our own private data.
            if (u.scheme != "content") continue
            var name = "file"
            var size = -1L
            try {
                resolver.query(u, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                    if (it.moveToFirst()) {
                        name = it.getString(0) ?: name
                        if (!it.isNull(1)) size = it.getLong(1)
                    }
                }
                if (!name.contains('.')) {
                    MimeTypeMap.getSingleton().getExtensionFromMimeType(resolver.getType(u))?.let { name = "$name.$it" }
                }
                out += item(u, name.replace('/', '_'), size)
            } catch (_: Exception) {
            }
        }
        return out
    }

    @Suppress("DEPRECATION")
    private fun one(i: Intent) = i.getParcelableExtra<Parcelable>(Intent.EXTRA_STREAM) as? Uri

    @Suppress("DEPRECATION")
    private fun list(i: Intent) = i.getParcelableArrayListExtra<Parcelable>(Intent.EXTRA_STREAM)?.filterIsInstance<Uri>() ?: emptyList()

    /** Copies a received file to Downloads/Universal Transfer. */
    fun export(path: String, name: String): String {
        val from = File(path)
        val sub = "Universal Transfer" + name.substringBeforeLast('/', "").let { if (it.isEmpty()) "" else "/$it" }
        val base = name.substringAfterLast('/')
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(base.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
        if (Build.VERSION.SDK_INT >= 29) {
            val v = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, base)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/$sub")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val u = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Shown("Downloads could not be written")
            try {
                resolver.openOutputStream(u)!!.use { o -> from.inputStream().use { it.copyTo(o, 1 shl 18) } }
            } catch (e: Exception) {
                resolver.delete(u, null, null)
                throw e
            }
            resolver.update(u, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
            return u.toString()
        }
        @Suppress("DEPRECATION")
        val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), sub)
        dir.mkdirs()
        var f = File(dir, base)
        var n = 1
        while (f.exists()) f = File(dir, "${base.substringBeforeLast('.')} (${n++})${if ('.' in base) "." + base.substringAfterLast('.') else ""}")
        from.copyTo(f)
        return f.path
    }

    /** Installed apps. Those from a store often consist of several parts. */
    fun apps(): List<Map<String, Any?>> {
        val pm = c.packageManager
        return pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
            .map { it.activityInfo.applicationInfo }
            .distinctBy { it.packageName }
            .filter { it.sourceDir?.startsWith("/data/") == true }
            .map {
                val parts = listOf(it.sourceDir) + (it.splitSourceDirs ?: emptyArray())
                mapOf("name" to pm.getApplicationLabel(it).toString(), "package" to it.packageName, "path" to it.sourceDir,
                    "parts" to parts.size, "size" to parts.sumOf { x -> File(x).length() })
            }
            .sortedBy { (it["name"] as String).lowercase() }
    }

    /** This app's own APK. Null if it was installed in parts, which only an app like this one can install. */
    fun own(): String? = c.applicationInfo.run { sourceDir.takeIf { splitSourceDirs.isNullOrEmpty() } }

    /** Puts the parts of an app in one file. They are packed already. */
    fun pack(name: String): String {
        val a = c.packageManager.getApplicationInfo(name, 0)
        cache.mkdirs()
        val f = File(cache, "$name.apks")
        ZipOutputStream(f.outputStream().buffered(1 shl 18)).use { z ->
            z.setLevel(0)
            for ((i, p) in (listOf(a.sourceDir) + (a.splitSourceDirs ?: emptyArray())).withIndex()) {
                z.putNextEntry(ZipEntry(if (i == 0) "base.apk" else File(p).name))
                File(p).inputStream().use { it.copyTo(z, 1 shl 18) }
                z.closeEntry()
            }
        }
        return f.path
    }

    /** Hands an app in parts to Android, which then asks the person. */
    fun install(uri: String) {
        val u = Uri.parse(uri)
        val stream = (if (u.scheme == "content") resolver.openInputStream(u) else File(uri).inputStream()) ?: throw Shown("The app could not be read")
        val pi = c.packageManager.packageInstaller
        val id = pi.createSession(PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL))
        pi.openSession(id).use { s ->
            try {
                var n = 0
                ZipInputStream(stream.buffered(1 shl 18)).use { z ->
                    while (true) {
                        val e = z.nextEntry ?: break
                        if (!e.name.endsWith(".apk")) continue
                        s.openWrite("part${n++}.apk", 0, -1).use { o ->
                            z.copyTo(o, 1 shl 18)
                            s.fsync(o)
                        }
                    }
                }
                if (n == 0) throw Shown("This file holds no app")
                val done = object : BroadcastReceiver() {
                    override fun onReceive(x: Context, i: Intent) {
                        if (i.getIntExtra(PackageInstaller.EXTRA_STATUS, 1) == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                            @Suppress("DEPRECATION")
                            i.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)?.let { c.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                        } else {
                            c.unregisterReceiver(this)
                        }
                    }
                }
                val action = "app.universaltransfer.INSTALL.$id"
                if (Build.VERSION.SDK_INT >= 33) {
                    c.registerReceiver(done, IntentFilter(action), Context.RECEIVER_NOT_EXPORTED)
                } else {
                    c.registerReceiver(done, IntentFilter(action))
                }
                // Android fills in its answer, so the intent has to be mutable.
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                s.commit(PendingIntent.getBroadcast(c, id, Intent(action).setPackage(c.packageName), flags).intentSender)
            } catch (e: Exception) {
                s.abandon()
                throw e
            }
        }
    }

    /** The contact the person picked, as a card any phone can read. */
    fun contact(picked: Uri): Map<String, String>? {
        resolver.query(picked, arrayOf(Contacts.LOOKUP_KEY, Contacts.DISPLAY_NAME), null, null, null)?.use {
            if (!it.moveToFirst()) return null
            val card = Uri.withAppendedPath(Contacts.CONTENT_VCARD_URI, it.getString(0))
            val text = resolver.openInputStream(card)?.use { i -> i.readBytes().decodeToString() } ?: return null
            return mapOf("name" to (it.getString(1) ?: "Contact"), "card" to text)
        }
        return null
    }
}
