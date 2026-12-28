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
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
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
    var settings: MethodChannel.Result? = null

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
            val flags = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            require(flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
            resolver.takePersistableUriPermission(uri, flags)
            reply?.success(uri.toString())
        } catch (_: Exception) {
            reply?.error("access", "Cannot retain access to this folder", null)
        }
    }

    private fun root(uri: String): Uri = Uri.parse(uri).also { tree ->
        if (tree == SharedStorage.root) check(SharedStorage.allowed() == true)
        else require(Docs.isTreeUri(tree) && resolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission })
    }

    // Only document IDs or relative paths are stored. Resolve them against a fresh directory
    // listing so revoked, moved or deleted documents cannot be reopened here.
    private val history get() = app.getSharedPreferences("browser", Context.MODE_PRIVATE)

    fun sortOrder(order: String?, result: MethodChannel.Result) {
        worker.execute {
            try {
                if (order != null) check(history.edit().putString("sortOrder", order).commit())
                val saved = history.getString("sortOrder", null)
                main.post { result.success(saved) }
            } catch (_: Exception) {
                main.post { result.error("sort", "Could not load or save sort order", null) }
            }
        }
    }

    private fun recents(tree: Uri): MutableList<String> {
        val ids = try {
            JSONArray(history.getString("recent:$tree", "[]") ?: "[]")
        } catch (_: org.json.JSONException) { JSONArray() }
        return MutableList(minOf(ids.length(), 20)) { ids.optString(it) }
    }

    private fun remember(tree: Uri, id: String) {
        val ids = recents(tree)
        ids.remove(id)
        ids.add(0, id)
        history.edit().putString("recent:$tree", JSONArray(ids.take(20)).toString()).apply()
    }

    private fun writable(tree: Uri): Boolean = if (tree == SharedStorage.root) SharedStorage.allowed() == true
        else resolver.persistedUriPermissions.any { it.uri == tree && it.isWritePermission }

    private fun updateHistory(tree: Uri, oldId: String, destination: Uri, newId: String?) {
        val stars = history.getStringSet("stars:$tree", emptySet()).orEmpty().toMutableSet()
        val ids = recents(tree)
        val index = ids.indexOf(oldId)
        val starred = stars.remove(oldId)
        val editor = history.edit()
        if (index >= 0) ids.removeAt(index)
        if (newId != null) {
            if (destination == tree) {
                if (starred) stars.add(newId)
                if (index >= 0) ids.add(index, newId)
            } else {
                if (index >= 0) remember(destination, newId)
                if (starred) {
                    val key = "stars:$destination"
                    editor.putStringSet(key, history.getStringSet(key, emptySet()).orEmpty() + newId)
                }
            }
        }
        editor.putStringSet("stars:$tree", stars).putString("recent:$tree", JSONArray(ids).toString()).apply()
    }

    fun edit(call: MethodCall, result: MethodChannel.Result) {
        worker.execute {
            try {
                val action = requireNotNull(call.argument<String>("action"))
                val tree = root(requireNotNull(call.argument<String>("tree")))
                val id = requireNotNull(call.argument<String>("id"))
                val name = requireNotNull(call.argument<String>("name"))
                val from = FileLocation(resolver, tree, call.argument("parent"))
                val destination = if (action == "copy" || action == "move")
                    root(requireNotNull(call.argument<String>("destination"))) else tree
                if (!writable(destination) || (action != "copy" && !writable(tree)))
                    throw FileActionError("Read-only location. Add the folder again with write access.")
                from.checkFile(id, name)
                val newId = when (action) {
                    "rename" -> from.rename(id, requireNotNull(call.argument<String>("newName")))
                    "delete" -> {
                        require(call.argument<Boolean>("confirmed") == true)
                        from.delete(id)
                        null
                    }
                    "copy", "move" -> {
                        val target = FileLocation(resolver, destination, call.argument("directory"))
                        val outputName = if (action == "copy") call.argument<String>("newName") ?: name else name
                        from.transfer(id, outputName, target, action == "move")
                    }
                    else -> error("Unknown action")
                }
                if (action != "copy") updateHistory(tree, id, destination, newId)
                main.post { result.success(newId) }
            } catch (error: FileActionError) {
                main.post { result.error("edit", error.message, null) }
            } catch (_: Exception) {
                main.post { result.error("edit", "Could not finish. Check folder permissions, file name and free space.", null) }
            }
        }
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
                        val rows = mutableListOf<Map<String, Any>>()
                        val limited = if (root == SharedStorage.root) SharedStorage.list(id, rows)
                            else listDocuments(root, id, rows)
                        val stars = history.getStringSet("stars:$root", emptySet()).orEmpty()
                        mapOf("entries" to rows, "limited" to limited, "writable" to writable(root),
                            "favorites" to rows.mapNotNull { it["id"] as? String }.filter { it in stars },
                            "recents" to recents(root))
                    }
                    "toggleFavorite" -> {
                        val root = root(requireNotNull(tree))
                        val key = "stars:$root"
                        val stars = history.getStringSet(key, emptySet()).orEmpty().toMutableSet()
                        val docId = requireNotNull(id)
                        val added = stars.add(docId)
                        if (!added) stars.remove(docId)
                        check(history.edit().putStringSet(key, stars).commit())
                        added
                    }
                    "forgetFolder" -> {
                        val root = root(requireNotNull(tree))
                        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            (if (writable(root)) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0)
                        resolver.releasePersistableUriPermission(root, flags)
                        history.edit().remove("stars:$root").remove("recent:$root").apply()
                        null
                    }
                    "folderPick", "folderPreview" -> {
                        val root = root(requireNotNull(tree))
                        val docId = requireNotNull(id)
                        val preview = method == "folderPreview"
                        if (root == SharedStorage.root) {
                            val file = SharedStorage.file(docId)
                            check(file.isFile && file.canRead())
                            if (!preview) remember(root, docId)
                            main.post { result.success(mapOf("name" to file.name, "path" to file.path)) }
                            return@execute
                        }
                        val doc = Docs.buildDocumentUriUsingTree(root, docId)
                        stage(doc, result, preview = preview, selected = if (preview) null else ({ remember(root, docId) }))
                        return@execute
                    }
                    "openEntry" -> {
                        val root = root(requireNotNull(tree))
                        val doc = if (root == SharedStorage.root) SharedStorage.content(app, requireNotNull(id))
                            else Docs.buildDocumentUriUsingTree(root, requireNotNull(id))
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

    private fun listDocuments(root: Uri, id: String?, rows: MutableList<Map<String, Any>>): Boolean {
        val children = Docs.buildChildDocumentsUriUsingTree(root, id ?: Docs.getTreeDocumentId(root))
        requireNotNull(resolver.query(children, arrayOf(Doc.COLUMN_DOCUMENT_ID,
            Doc.COLUMN_DISPLAY_NAME, Doc.COLUMN_MIME_TYPE, Doc.COLUMN_SIZE, Doc.COLUMN_FLAGS,
            Doc.COLUMN_LAST_MODIFIED),
            null, null, null)).use { cursor ->
            val modified = cursor.getColumnIndex(Doc.COLUMN_LAST_MODIFIED)
            while (cursor.moveToNext()) {
                if (rows.size == 1000) return true
                if (cursor.getInt(4) and Doc.FLAG_VIRTUAL_DOCUMENT != 0) continue
                val mime = cursor.getString(2) ?: ""
                rows.add(mapOf("id" to cursor.getString(0),
                    "name" to (cursor.getString(1) ?: "File"),
                    "folder" to (mime == Doc.MIME_TYPE_DIR), "image" to mime.startsWith("image/"),
                    "size" to if (cursor.isNull(3)) -1L else cursor.getLong(3),
                    "modified" to if (modified < 0 || cursor.isNull(modified)) 0L else cursor.getLong(modified)))
            }
        }
        return false
    }

    private fun name(uri: Uri): String? = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
        ?.use { if (it.moveToFirst()) it.getString(0) else null }

    fun stage(uri: Uri, result: MethodChannel.Result?, recover: Boolean = false,
              preview: Boolean = false, selected: (() -> Unit)? = null) {
        worker.execute {
            var temp: File? = null
            try {
                require(uri.scheme == "content")
                val label = name(uri) ?: "Shared file"
                val limit = when {
                    !preview -> Long.MAX_VALUE
                    label.endsWith(".txt", ignoreCase = true) -> 64L * 1024
                    else -> 16L * 1024 * 1024
                }
                val dir = File(app.cacheDir, "outgoing").also { it.mkdirs() }
                dir.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 86400000L }
                    ?.forEach { it.delete() }
                val local = File.createTempFile("send-", ".tmp", dir)
                temp = local
                requireNotNull(resolver.openInputStream(uri)).use { input ->
                    local.outputStream().use { output ->
                        val buffer = ByteArray(256 * 1024)
                        var blocks = 0
                        var copied = 0L
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            if (blocks++ % 16 == 0) require(dir.usableSpace > 72L * 1024 * 1024)
                            copied += count
                            require(copied <= limit)
                            output.write(buffer, 0, count)
                        }
                    }
                }
                selected?.invoke()
                main.post {
                    val file = mapOf("name" to label, "path" to local.path)
                    if (result == null) share(file)
                    else if (preview) result.success(file + ("temporary" to true))
                    else result.success(file)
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
