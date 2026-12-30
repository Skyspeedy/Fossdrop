// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.content.BroadcastReceiver
import android.content.Context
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

class UpdateFinished : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        val pending = goAsync()
        AppUpdates.replaced(context) { pending.finish() }
    }
}

internal object AppUpdates {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val sha256 = Regex("[0-9a-f]{64}")
    private const val INSTALL = 20247
    private const val PERMISSION = 20248
    private var attached = false
    private var installing = false

    fun attach(host: MainActivity) {
        if (attached) return // Activity recreation must not delete an active download.
        attached = true
        worker.execute { clear(File(host.applicationContext.cacheDir, "updates")) }
    }

    private fun clear(directory: File): Boolean =
        directory.listFiles()?.map { it.deleteRecursively() }?.all { it } ?: true

    fun replaced(context: Context, finish: () -> Unit) {
        worker.execute {
            try { clear(File(context.cacheDir, "updates")) } finally { finish() }
        }
    }

    fun activityResult(host: MainActivity, code: Int): Boolean {
        if (code != INSTALL && code != PERMISSION) return false
        installing = false
        // Keep the APK only when the user enabled "Allow from this source";
        // the existing Open installer step still needs it after Settings.
        if (code == INSTALL || (Build.VERSION.SDK_INT >= 26 &&
                !host.packageManager.canRequestPackageInstalls())) {
            worker.execute { clear(File(host.applicationContext.cacheDir, "updates")) }
        }
        return true
    }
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
        if (method !in setOf("info", "path", "install", "cleanup", "exists")) return reply.notImplemented()
        val pm = host.packageManager
        val installed = pm.getPackageInfo(host.packageName, signatureFlag)
        val directory = File(host.cacheDir, "updates")
        val currentVersion = version(installed)
        if (method == "cleanup") {
            // Never revoke the installer's URI while it may still be reading.
            if (installing) return reply.success(false)
            worker.execute {
                val removed = clear(directory)
                main.post {
                    if (removed) reply.success(true)
                    else reply.error("cleanup", "Android could not remove the update cache. Restart FossDrop to retry.", null)
                }
            }
            return
        }
        if (method == "info") {
            val abis = Build.SUPPORTED_ABIS.filter {
                if (android.os.Process.is64Bit()) it in setOf("arm64-v8a", "x86_64") else it == "armeabi-v7a"
            }
            return reply.success(mapOf("version" to currentVersion,
                "abis" to abis, "sourcePath" to host.applicationInfo.sourceDir))
        }
        val next = expected?.toLong()
        if (next == null || next <= currentVersion || next > 2100000000 || sha == null || !sha256.matches(sha)) {
            return reply.error("identity", "Invalid FossDrop update metadata.", null)
        }
        val apk = File(directory, "$next-$sha.apk")
        if (method == "path" || method == "exists") {
            worker.execute {
                val value = if (method == "path") apk.path else apk.isFile
                main.post { reply.success(value) }
            }
            return
        }
        if (installing) return reply.error("busy", "Finish or cancel the Android installer first.", null)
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
                        apk.delete()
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

    @Suppress("DEPRECATION")
    private fun install(host: MainActivity, apk: File, reply: MethodChannel.Result) {
        try {
            check(!host.isDestroyed && !host.isFinishing)
            if (Build.VERSION.SDK_INT >= 26 && !host.packageManager.canRequestPackageInstalls()) {
                host.startActivityForResult(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${host.packageName}")), PERMISSION)
                reply.success(false)
            } else {
                val uri = FileProvider.getUriForFile(host, "${host.packageName}.updates", apk)
                installing = true
                host.startActivityForResult(Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .putExtra(Intent.EXTRA_RETURN_RESULT, true)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), INSTALL)
                reply.success(true)
            }
        } catch (_: Exception) {
            installing = false
            apk.delete()
            reply.error("install", "Could not open Android’s package installer. Return to FossDrop and try again.", null)
        }
    }
}
