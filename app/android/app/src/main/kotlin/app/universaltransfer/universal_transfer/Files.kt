package app.universaltransfer.universal_transfer

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Parcelable
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import java.io.File
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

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
        if (streams.isEmpty()) i.getStringExtra(Intent.EXTRA_TEXT)?.takeIf { it.isNotEmpty() }?.let { out += mapOf("text" to it) }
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

    /** Apps that are one APK. Apps split into parts cannot be installed from one file. */
    fun apps(): List<Map<String, Any?>> {
        val pm = c.packageManager
        return pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
            .map { it.activityInfo.applicationInfo }
            .distinctBy { it.packageName }
            .filter { it.splitSourceDirs.isNullOrEmpty() && it.sourceDir?.startsWith("/data/") == true }
            .map { mapOf("name" to pm.getApplicationLabel(it).toString(), "path" to it.sourceDir, "size" to File(it.sourceDir).length()) }
            .sortedBy { (it["name"] as String).lowercase() }
    }
}
