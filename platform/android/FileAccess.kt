// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.graphics.Point
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract as Docs
import android.provider.DocumentsContract.Document as Doc
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

// The file bridge belongs to the retained engine, not to an individual activity.
internal object FileAccess {
    private val worker = Executors.newSingleThreadExecutor()
    // Thumbnail I/O must not delay listing, editing or staging a file to send.
    private val thumbnails = ThreadPoolExecutor(1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue(32))
    private const val thumbnailSize = 96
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

    // Store only local history for the browser, and resolve each entry under a current grant.
    private val history get() = app.getSharedPreferences("browser", Context.MODE_PRIVATE)
    private data class Recent(val id: String, val picked: Long)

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

    private fun recents(tree: Uri): MutableList<Recent> {
        val ids = try {
            JSONArray(history.getString("recent:$tree", "[]") ?: "[]")
        } catch (_: org.json.JSONException) { JSONArray() }
        return (0 until minOf(ids.length(), 20)).mapNotNull { index ->
            when (val value = ids.opt(index)) {
                is String -> Recent(value, 0) // Previously stored in per-location order.
                is JSONObject -> value.optString("id").takeIf { it.isNotEmpty() }
                    ?.let { Recent(it, value.optLong("picked")) }
                else -> null
            }
        }.toMutableList()
    }

    private fun encodeRecents(entries: List<Recent>) = JSONArray(entries.take(20).map {
        JSONObject().put("id", it.id).put("picked", it.picked)
    }).toString()

    private fun remember(tree: Uri, id: String, picked: Long = System.currentTimeMillis()) {
        val ids = recents(tree)
        ids.removeAll { it.id == id }
        ids.add(0, Recent(id, picked))
        history.edit().putString("recent:$tree", encodeRecents(ids.sortedByDescending { it.picked })).apply()
    }

    private fun writable(tree: Uri): Boolean = if (tree == SharedStorage.root) SharedStorage.allowed() == true
        else resolver.persistedUriPermissions.any { it.uri == tree && it.isWritePermission }

    private fun updateHistory(tree: Uri, oldId: String, destination: Uri, newId: String?) {
        val stars = history.getStringSet("stars:$tree", emptySet()).orEmpty().toMutableSet()
        val ids = recents(tree)
        val index = ids.indexOfFirst { it.id == oldId }
        val starred = stars.remove(oldId)
        val editor = history.edit()
        val recent = if (index >= 0) ids.removeAt(index) else null
        if (newId != null) {
            if (destination == tree) {
                if (starred) stars.add(newId)
                if (recent != null) ids.add(index, recent.copy(id = newId))
            } else {
                if (recent != null) remember(destination, newId, recent.picked)
                if (starred) {
                    val key = "stars:$destination"
                    editor.putStringSet(key, history.getStringSet(key, emptySet()).orEmpty() + newId)
                }
            }
        }
        editor.putStringSet("stars:$tree", stars).putString("recent:$tree", encodeRecents(ids)).apply()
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
                    "folders" -> grantedTrees().map { mapOf("uri" to it.toString(), "name" to treeName(it)) }
                    "folderEntries" -> {
                        val root = root(requireNotNull(tree))
                        val rows = mutableListOf<Map<String, Any>>()
                        val limited = if (root == SharedStorage.root) SharedStorage.list(id, rows)
                            else listDocuments(root, id, rows)
                        val stars = history.getStringSet("stars:$root", emptySet()).orEmpty()
                        mapOf("entries" to rows, "limited" to limited, "writable" to writable(root),
                            "favorites" to rows.mapNotNull { it["id"] as? String }.filter { it in stars },
                            "recents" to recents(root).map { it.id })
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

    private fun grantedTrees() = resolver.persistedUriPermissions.filter {
        it.isReadPermission && Docs.isTreeUri(it.uri)
    }.map { it.uri }

    private fun treeName(tree: Uri): String {
        if (tree == SharedStorage.root) return "Internal storage"
        val id = Docs.getTreeDocumentId(tree)
        return try { name(Docs.buildDocumentUriUsingTree(tree, id)) ?: id }
        catch (_: Exception) { id }
    }

    fun recent(images: Boolean, result: MethodChannel.Result) {
        worker.execute {
            try {
                val entries = recentEntries(images)
                main.post { result.success(entries) }
            } catch (_: Exception) {
                main.post { result.error("access", "Check local folder access", null) }
            }
        }
    }

    private fun recentEntries(images: Boolean): List<Map<String, Any>> {
        val trees = grantedTrees() + listOfNotNull(SharedStorage.root.takeIf { SharedStorage.allowed() == true })
        val labels = mutableMapOf<Uri, String>()
        return trees.flatMap { tree -> recents(tree).map { tree to it } }
            .sortedByDescending { it.second.picked }.asSequence().mapNotNull { (tree, recent) ->
                try {
                    val row = if (tree == SharedStorage.root) {
                        val file = SharedStorage.file(recent.id)
                        if (!file.isFile || !file.canRead()) return@mapNotNull null
                        SharedStorage.entry(file, recent.id)
                    } else {
                        val doc = Docs.buildDocumentUriUsingTree(tree, recent.id)
                        resolver.query(doc, documentColumns, null, null, null)?.use { cursor ->
                            if (cursor.moveToFirst()) documentEntry(cursor) else null
                        }
                    }
                    if (row == null || row["folder"] == true) return@mapNotNull null
                    if (images && row["image"] != true && (row["name"] as String)
                            .substringAfterLast('.', "").lowercase() !in imageExtensions) return@mapNotNull null
                    row + mapOf("tree" to tree.toString(), "location" to labels.getOrPut(tree) { treeName(tree) })
                } catch (_: Exception) {
                    null // The file may have moved or the grant may have been revoked.
                }
            }.take(20).toList()
    }

    private val imageExtensions = setOf("jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "avif")

    fun thumbnail(tree: String?, id: String?, result: MethodChannel.Result) {
        try {
            thumbnails.execute {
                val data = try {
                    val root = root(requireNotNull(tree))
                    val docId = requireNotNull(id)
                    val bitmap = if (root == SharedStorage.root) {
                        if (Build.VERSION.SDK_INT >= 28) {
                            val file = SharedStorage.file(docId)
                            if (file.isFile) decodeThumbnail(ImageDecoder.createSource(file)) else null
                        } else null
                    } else {
                        val doc = Docs.buildDocumentUriUsingTree(root, docId)
                        val provided = try {
                            Docs.getDocumentThumbnail(resolver, doc, Point(thumbnailSize, thumbnailSize), null)
                        } catch (_: Exception) { null }
                        provided ?: if (Build.VERSION.SDK_INT >= 28)
                            decodeThumbnail(ImageDecoder.createSource(resolver, doc)) else null
                    }
                    bitmap?.let(::encodeThumbnail)
                } catch (_: Exception) { null }
                main.post { result.success(data) }
            }
        } catch (_: RejectedExecutionException) {
            result.success(null)
        }
    }

    @android.annotation.TargetApi(28)
    private fun decodeThumbnail(source: ImageDecoder.Source): Bitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
        val size = info.size
        val maxPixels = if (info.mimeType == "image/jpeg") 50_000_000L else 16_000_000L
        require(size.width > 0 && size.height > 0 && size.width.toLong() * size.height <= maxPixels)
        val scale = minOf(1.0, thumbnailSize.toDouble() / maxOf(size.width, size.height))
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        decoder.setTargetSize(maxOf(1, (size.width * scale).roundToInt()), maxOf(1, (size.height * scale).roundToInt()))
    }

    private fun encodeThumbnail(bitmap: Bitmap): ByteArray? {
        var scaled = bitmap
        try {
            val scale = minOf(1.0, thumbnailSize.toDouble() / maxOf(bitmap.width, bitmap.height))
            if (scale < 1.0) scaled = Bitmap.createScaledBitmap(bitmap,
                maxOf(1, (bitmap.width * scale).roundToInt()), maxOf(1, (bitmap.height * scale).roundToInt()), true)
            return ByteArrayOutputStream().use {
                if (scaled.compress(Bitmap.CompressFormat.PNG, 100, it)) it.toByteArray() else null
            }
        } finally {
            if (scaled !== bitmap) scaled.recycle()
            bitmap.recycle()
        }
    }

    private val documentColumns = arrayOf(Doc.COLUMN_DOCUMENT_ID, Doc.COLUMN_DISPLAY_NAME,
        Doc.COLUMN_MIME_TYPE, Doc.COLUMN_SIZE, Doc.COLUMN_FLAGS, Doc.COLUMN_LAST_MODIFIED)

    private fun documentEntry(cursor: android.database.Cursor): Map<String, Any>? {
        if (cursor.getInt(4) and Doc.FLAG_VIRTUAL_DOCUMENT != 0) return null
        val mime = cursor.getString(2) ?: ""
        val modified = cursor.getColumnIndex(Doc.COLUMN_LAST_MODIFIED)
        return mapOf("id" to cursor.getString(0), "name" to (cursor.getString(1) ?: "File"),
            "folder" to (mime == Doc.MIME_TYPE_DIR), "image" to mime.startsWith("image/"),
            "size" to if (cursor.isNull(3)) -1L else cursor.getLong(3),
            "modified" to if (modified < 0 || cursor.isNull(modified)) 0L else cursor.getLong(modified))
    }

    private fun listDocuments(root: Uri, id: String?, rows: MutableList<Map<String, Any>>): Boolean {
        val children = Docs.buildChildDocumentsUriUsingTree(root, id ?: Docs.getTreeDocumentId(root))
        requireNotNull(resolver.query(children, documentColumns, null, null, null)).use { cursor ->
            while (cursor.moveToNext()) {
                if (rows.size == 1000) return true
                documentEntry(cursor)?.let(rows::add)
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
