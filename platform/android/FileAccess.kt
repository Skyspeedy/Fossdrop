// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract as Docs
import android.provider.DocumentsContract.Document as Doc
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

// The file bridge belongs to the retained engine, not to an individual activity.
internal object FileAccess {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private lateinit var app: Context
    private lateinit var channel: MethodChannel
    private val resolver get() = app.contentResolver
    private val recovery get() = app.getSharedPreferences("file_picker", Context.MODE_PRIVATE)
    private var ready = false
    private var pending: Map<String, String>? = null
    private var pendingError = false
    var pick: MethodChannel.Result? = null
    var folder: MethodChannel.Result? = null

    fun attach(context: Context, files: MethodChannel) {
        if (::app.isInitialized) return
        app = context.applicationContext
        channel = files
        val interrupted = recovery.getString("uri", null)?.let(Uri::parse)
        if (interrupted != null) stage(interrupted, null, recover = true)
    }

    fun ready(result: MethodChannel.Result) {
        ready = true
        result.success(pending)
        pending = null
        if (pendingError) channel.invokeMethod("error", null)
        pendingError = false
    }

    fun share(value: Map<String, String>) {
        if (ready) channel.invokeMethod("share", value) else pending = value
    }

    fun picked(data: Intent?) {
        val reply = pick
        pick = null
        val uri = data?.data ?: return run { reply?.success(null) }
        var retained = false
        if (recovery.getString("uri", null) == null &&
            data.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0) {
            try {
                resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                // Keep the source grant if the process dies during the streamed copy.
                retained = recovery.edit().putString("uri", uri.toString()).commit()
                if (!retained) resolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: Exception) {
                // Some providers only allow a temporary grant.
            }
        }
        stage(uri, reply, recover = retained)
    }

    fun openedFolder(data: Intent?) {
        val reply = folder
        folder = null
        val uri = data?.data ?: return run { reply?.success(null) }
        try {
            require(Docs.isTreeUri(uri))
            resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            reply?.success(uri.toString())
        } catch (_: Exception) {
            reply?.error("access", "Cannot retain access to this folder", null)
        }
    }

    private fun root(uri: String): Uri = Uri.parse(uri).also { tree ->
        require(Docs.isTreeUri(tree) && resolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission })
    }

    fun browse(method: String, tree: String?, id: String?, result: MethodChannel.Result) {
        worker.execute {
            try {
                val value = when (method) {
                    "folders" -> resolver.persistedUriPermissions.mapNotNull { grant ->
                        val uri = grant.uri
                        if (!grant.isReadPermission || !Docs.isTreeUri(uri)) return@mapNotNull null
                        val doc = Docs.buildDocumentUriUsingTree(uri, Docs.getTreeDocumentId(uri))
                        val label = try { name(doc) } catch (_: Exception) { null }
                        mapOf("uri" to uri.toString(), "name" to (label ?: Docs.getTreeDocumentId(uri)))
                    }
                    "folderEntries" -> {
                        val root = root(requireNotNull(tree))
                        val children = Docs.buildChildDocumentsUriUsingTree(root, id ?: Docs.getTreeDocumentId(root))
                        val rows = mutableListOf<Map<String, Any>>()
                        var limited = false
                        requireNotNull(resolver.query(children, arrayOf(Doc.COLUMN_DOCUMENT_ID,
                            Doc.COLUMN_DISPLAY_NAME, Doc.COLUMN_MIME_TYPE, Doc.COLUMN_SIZE, Doc.COLUMN_FLAGS),
                            null, null, null)).use { cursor ->
                            while (cursor.moveToNext()) {
                                if (rows.size == 1000) { limited = true; break }
                                if (cursor.getInt(4) and Doc.FLAG_VIRTUAL_DOCUMENT != 0) continue
                                val mime = cursor.getString(2) ?: ""
                                rows.add(mapOf("id" to cursor.getString(0),
                                    "name" to (cursor.getString(1) ?: "File"),
                                    "folder" to (mime == Doc.MIME_TYPE_DIR), "image" to mime.startsWith("image/"),
                                    "size" to if (cursor.isNull(3)) -1L else cursor.getLong(3)))
                            }
                        }
                        mapOf("entries" to rows, "limited" to limited)
                    }
                    "forgetFolder" -> {
                        resolver.releasePersistableUriPermission(root(requireNotNull(tree)), Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        null
                    }
                    "folderPick" -> {
                        val doc = Docs.buildDocumentUriUsingTree(root(requireNotNull(tree)), requireNotNull(id))
                        stage(doc, result)
                        return@execute
                    }
                    "openEntry" -> {
                        val doc = Docs.buildDocumentUriUsingTree(root(requireNotNull(tree)), requireNotNull(id))
                        val mime = resolver.getType(doc) ?: "*/*"
                        val intent = Intent(Intent.ACTION_VIEW).setDataAndType(doc, mime)
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        app.startActivity(intent)
                        null
                    }
                    else -> error("Unknown file operation")
                }
                main.post { result.success(value) }
            } catch (_: Exception) {
                main.post { result.error("access", "Check local folder access", null) }
            }
        }
    }

    private fun name(uri: Uri): String? = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
        ?.use { if (it.moveToFirst()) it.getString(0) else null }

    fun stage(uri: Uri, result: MethodChannel.Result?, recover: Boolean = false) {
        worker.execute {
            var temp: File? = null
            try {
                require(uri.scheme == "content")
                val label = name(uri) ?: "Shared file"
                val dir = File(app.cacheDir, "outgoing").also { it.mkdirs() }
                dir.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 86400000L }
                    ?.forEach { it.delete() }
                val local = File.createTempFile("send-", ".tmp", dir)
                temp = local
                requireNotNull(resolver.openInputStream(uri)).use { input ->
                    local.outputStream().use { output ->
                        val buffer = ByteArray(256 * 1024)
                        var blocks = 0
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            if (blocks++ % 16 == 0) require(dir.usableSpace > 72L * 1024 * 1024)
                            output.write(buffer, 0, count)
                        }
                    }
                }
                main.post {
                    val file = mapOf("name" to label, "path" to local.path)
                    if (result != null) result.success(file) else share(file)
                    if (recover) finishRecovery(uri)
                }
            } catch (_: Exception) {
                temp?.delete()
                main.post {
                    if (result != null) result.error("read", "Check file access and free space", null)
                    else if (ready) channel.invokeMethod("error", null)
                    else pendingError = true
                    if (recover) finishRecovery(uri)
                }
            }
        }
    }

    private fun finishRecovery(uri: Uri) {
        if (recovery.getString("uri", null) != uri.toString()) return
        recovery.edit().remove("uri").commit()
        try {
            resolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: SecurityException) {
            // The grant may already have been revoked by the provider.
        }
    }
}
