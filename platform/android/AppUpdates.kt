// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

class UpdateFiles : FileProvider()

internal object AppUpdates {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val sha256 = Regex("[0-9a-f]{64}")
    @Suppress("DEPRECATION")
    private val signatureFlag = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES
        else PackageManager.GET_SIGNATURES

    @Suppress("DEPRECATION")
    private fun version(info: PackageInfo) = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode
        else info.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun signers(info: PackageInfo) = (if (Build.VERSION.SDK_INT >= 28)
        info.signingInfo?.apkContentsSigners else info.signatures).orEmpty().toSet()

    @Suppress("DEPRECATION")
    fun handle(host: MainActivity, method: String, expected: Number?, sha: String?, reply: MethodChannel.Result) {
        if (method !in setOf("info", "path", "install")) return reply.notImplemented()
        val pm = host.packageManager
        val installed = pm.getPackageInfo(host.packageName, signatureFlag)
        val directory = File(host.cacheDir, "updates")
        val currentVersion = version(installed)
        if (method == "info") {
            worker.execute {
                directory.listFiles()?.forEach { file ->
                    val cachedVersion = file.name.substringBefore('-').toLongOrNull()
                    if (cachedVersion != null && cachedVersion <= currentVersion) file.delete()
                }
            }
            return reply.success(mapOf("version" to currentVersion))
        }
        val next = expected?.toLong()
        if (next == null || next <= currentVersion || next > 2100000000 || sha == null || !sha256.matches(sha)) {
            return reply.error("identity", "Invalid FossDrop update metadata.", null)
        }
        val apk = File(directory, "$next-$sha.apk")
        if (method == "path") return reply.success(apk.path)
        worker.execute {
                val valid = try {
                    require(apk.isFile && apk.length() in 1L..(256L * 1024 * 1024))
                    require(digest(apk) == sha)
                    val update = requireNotNull(pm.getPackageArchiveInfo(apk.path, signatureFlag))
                    val currentSigners = signers(installed)
                    update.packageName == host.packageName && version(update) == next &&
                        currentSigners.isNotEmpty() && signers(update) == currentSigners
                } catch (_: Exception) { false }
                main.post {
                    if (!valid) {
                        reply.error("identity", "This APK is not a newer FossDrop build signed with the installed key.", null)
                    } else install(host, apk, reply)
                }
        }
    }

    private fun digest(apk: File): String {
        val hash = MessageDigest.getInstance("SHA-256")
        apk.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                hash.update(buffer, 0, count)
            }
        }
        return hash.digest().joinToString("") { "%02x".format(it) }
    }

    private fun install(host: MainActivity, apk: File, reply: MethodChannel.Result) {
        try {
            check(!host.isDestroyed && !host.isFinishing)
            if (Build.VERSION.SDK_INT >= 26 && !host.packageManager.canRequestPackageInstalls()) {
                host.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${host.packageName}")))
                reply.success(false)
            } else {
                val uri = FileProvider.getUriForFile(host, "${host.packageName}.updates", apk)
                host.startActivity(Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                reply.success(true)
            }
        } catch (_: Exception) {
            reply.error("install", "Could not open Android’s package installer. Return to FossDrop and try again.", null)
        }
    }
}
