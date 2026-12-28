// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract as Docs
import android.provider.DocumentsContract.Document as Doc
import android.webkit.MimeTypeMap
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.security.MessageDigest

internal class FileActionError(message: String) : Exception(message)

// A directory in primary shared storage or in a persisted Android document tree.
// IDs are local to their tree. Never interpret a provider ID as a file path.
internal class FileLocation(private val resolver: ContentResolver, private val tree: Uri,
                            private val parent: String?) {
    private val direct = tree == SharedStorage.root
    private fun doc(id: String) = Docs.buildDocumentUriUsingTree(tree, id)
    private fun parentId() = parent ?: Docs.getTreeDocumentId(tree)
    private fun child(name: String) = if (parent == null) name else "$parent/$name"

    private fun checkName(name: String) {
        if (name.isBlank() || name == "." || name == ".." || name != name.trim() ||
            name.any { it == '/' || it == '\\' || it.isISOControl() })
            throw FileActionError("Choose a valid file name without slashes.")
        val used = if (direct) SharedStorage.file(child(name)).exists() else {
            val children = Docs.buildChildDocumentsUriUsingTree(tree, parentId())
            requireNotNull(resolver.query(children, arrayOf(Doc.COLUMN_DISPLAY_NAME), null, null, null)).use { cursor ->
                var found = false
                while (!found && cursor.moveToNext()) found = name.equals(cursor.getString(0), ignoreCase = true)
                found
            }
        }
        if (used) throw FileActionError("That name already exists. Choose another name or folder.")
    }

    fun checkFile(id: String, expected: String) {
        val matches = if (direct) {
            val source = SharedStorage.file(id)
            source.isFile && source.name == expected && source.parentFile == SharedStorage.file(parent)
        } else {
            requireNotNull(resolver.query(doc(id), arrayOf(Doc.COLUMN_DISPLAY_NAME, Doc.COLUMN_MIME_TYPE),
                null, null, null)).use { cursor ->
                cursor.moveToFirst() && cursor.getString(0) == expected && cursor.getString(1) != Doc.MIME_TYPE_DIR
            }
        }
        if (!matches) throw FileActionError("This file changed. Refresh the folder and try again.")
    }

    fun rename(id: String, name: String): String {
        checkName(name)
        if (!direct) return Docs.getDocumentId(requireNotNull(Docs.renameDocument(resolver, doc(id), name)))
        val next = child(name)
        Files.move(SharedStorage.file(id).toPath(), SharedStorage.file(next).toPath())
        return next
    }

    fun delete(id: String) {
        if (direct) {
            val file = SharedStorage.file(id)
            check(file.isFile && file.delete())
        } else check(Docs.deleteDocument(resolver, doc(id)))
    }

    private fun create(name: String, mime: String): String {
        checkName(name)
        if (!direct) return Docs.getDocumentId(requireNotNull(Docs.createDocument(resolver, doc(parentId()), mime, name)))
        val id = child(name)
        check(SharedStorage.file(id).createNewFile())
        return id
    }

    private fun read(id: String): InputStream = if (direct) SharedStorage.file(id).inputStream()
        else requireNotNull(resolver.openInputStream(doc(id)))

    private fun write(id: String): OutputStream = if (direct) SharedStorage.file(id).outputStream()
        else requireNotNull(resolver.openOutputStream(doc(id), "wt"))

    private fun digest(id: String, buffer: ByteArray, output: OutputStream? = null): ByteArray {
        val hash = MessageDigest.getInstance("SHA-256")
        read(id).use { input ->
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                hash.update(buffer, 0, count)
                output?.write(buffer, 0, count)
            }
        }
        return hash.digest()
    }

    fun transfer(id: String, name: String, target: FileLocation, move: Boolean): String {
        if (move && direct && target.direct) {
            target.checkName(name)
            val next = target.child(name)
            Files.move(SharedStorage.file(id).toPath(), SharedStorage.file(next).toPath())
            return next
        }
        val mime = (if (direct) MimeTypeMap.getSingleton().getMimeTypeFromExtension(File(name).extension.lowercase())
            else resolver.getType(doc(id))) ?: "application/octet-stream"
        val next = target.create(name, mime)
        check(tree.authority != target.tree.authority || next != id)
        val buffer = ByteArray(256 * 1024)
        val copied = try {
            val hash = target.write(next).use { digest(id, buffer, it) }
            check(hash.contentEquals(target.digest(next, buffer)))
            hash
        } catch (error: Exception) {
            try { target.delete(next) } catch (_: Exception) {
                throw FileActionError("Copy failed. Check the destination for a partial file.")
            }
            throw error
        }
        if (move) {
            try {
                checkFile(id, name)
                check(copied.contentEquals(digest(id, buffer)))
                delete(id)
            } catch (_: Exception) {
                throw FileActionError("Copy verified, but the original could not be removed. Check both locations.")
            }
        }
        return next
    }
}
