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

    fun list(id: String?, rows: MutableList<Map<String, Any>>): Boolean {
        check(Build.VERSION.SDK_INT >= 30)
        val dir = file(id)
        val types = MimeTypeMap.getSingleton()
        Files.newDirectoryStream(dir.toPath()).use { children ->
            for (child in children) {
                val entry = child.toFile()
                if (Files.isSymbolicLink(child) || !entry.canRead()) continue
                if (rows.size == 1000) return true
                val folder = entry.isDirectory
                val mime = types.getMimeTypeFromExtension(entry.extension.lowercase())
                rows.add(mapOf("id" to (if (id == null) entry.name else "$id/${entry.name}"),
                    "name" to entry.name, "folder" to folder, "image" to (mime?.startsWith("image/") == true),
                    "size" to if (folder) -1L else entry.length(), "modified" to entry.lastModified()))
            }
        }
        return false
    }
}
