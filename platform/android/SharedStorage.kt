// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import java.io.File
import java.nio.file.Files

// Primary shared storage only. Folder grants use DocumentsContract instead.
internal object SharedStorage {
    val root: Uri = Uri.parse("shared:primary")

    fun allowed(): Boolean? = if (Build.VERSION.SDK_INT >= 30)
        Environment.isExternalStorageManager() else null

    @Suppress("DEPRECATION")
    fun file(id: String?): File {
        check(allowed() == true)
        val base = Environment.getExternalStorageDirectory().canonicalFile
        if (id == null) return base
        val path = File(base, id)
        require(path.canonicalFile == path && path.path.startsWith(base.path + File.separator))
        return path
    }

    fun content(app: Context, id: String): Uri =
        FileProvider.getUriForFile(app, app.packageName + ".shared", file(id))

    fun entry(file: File, id: String): Map<String, Any> {
        val folder = file.isDirectory
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase())
        return mapOf("id" to id, "name" to file.name, "folder" to folder,
            "image" to (mime?.startsWith("image/") == true),
            "size" to if (folder) -1L else file.length(), "modified" to file.lastModified())
    }

    fun list(id: String?, rows: MutableList<Map<String, Any>>): Boolean {
        check(Build.VERSION.SDK_INT >= 30)
        val dir = file(id)
        Files.newDirectoryStream(dir.toPath()).use { children ->
            for (child in children) {
                val file = child.toFile()
                if (Files.isSymbolicLink(child) || !file.canRead()) continue
                if (rows.size == 1000) return true
                rows.add(entry(file, if (id == null) file.name else "$id/${file.name}"))
            }
        }
        return false
    }
}
