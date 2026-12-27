// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private lateinit var channel: MethodChannel
    private var response: MethodChannel.Result? = null
    private var export: File? = null
    private var ready = false
    private var pending: Map<String, String>? = null
    private lateinit var radios: NearbyRadios

    // Let Flutter create the first engine (including test entry points). The
    // service and any later activity then use that same isolate and listener.
    override fun provideFlutterEngine(context: Context): FlutterEngine? = ReceiverHost.engine
    override fun shouldDestroyEngineWithHost() = false
    override fun shouldRestoreAndSaveState() = false
    override fun getCachedEngineId(): String? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        ready = ReceiverHost.engine === engine
        ReceiverHost.attach(this, engine)
        radios = NearbyRadios(this, engine.dartExecutor.binaryMessenger)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "org.fossdrop/files")
        channel.setMethodCallHandler { call, result ->
            if (call.method == "ready") {
                ready = true
                result.success(pending)
                pending = null
                return@setMethodCallHandler
            }
            if (response != null) {
                result.error("busy", "Finish the current selection first", null)
                return@setMethodCallHandler
            }
            response = result
            try {
                when (call.method) {
                    "pick" -> launch(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        type = if (call.argument<Boolean>("images") == true) "image/*" else "*/*"
                        addCategory(Intent.CATEGORY_OPENABLE)
                        putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                    }, PICK)
                    "save" -> {
                        val file = File(requireNotNull(call.argument<String>("path"))).canonicalFile
                        val inbox = File(filesDir, "FossDropData/Inbox").canonicalFile
                        require(file.isFile && file.parentFile?.parentFile == inbox)
                        export = file
                        launch(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            type = "application/octet-stream"
                            addCategory(Intent.CATEGORY_OPENABLE)
                            putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                            putExtra(Intent.EXTRA_TITLE, file.name)
                        }, SAVE)
                    }
                    "scan" -> {
                        val options = ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                            .setPrompt("Scan the pairing QR").setBeepEnabled(false)
                            .setOrientationLocked(false)
                        launch(ScanContract().createIntent(this, options), SCAN)
                    }
                    else -> { response = null; result.notImplemented() }
                }
            } catch (_: Exception) {
                response = null
                result.error("activity", "Cannot open the selected action", null)
            }
        }
        handleShare(intent)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        if (code == ReceiverHost.PERMISSION) ReceiverHost.permissionResult(this)
        else if (code == NearbyRadios.PERMISSION) radios.permissionResult()
        else super.onRequestPermissionsResult(code, permissions, results)
    }

    override fun cleanUpFlutterEngine(engine: FlutterEngine) {
        val current = ReceiverHost.detach(this)
        radios.close(current)
        if (current) channel.setMethodCallHandler(null)
        response?.success(null)
        response = null
        super.cleanUpFlutterEngine(engine)
    }

    @Suppress("DEPRECATION")
    private fun launch(intent: Intent, request: Int) = startActivityForResult(intent, request)

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleShare(intent)
    }

    @Suppress("DEPRECATION")
    private fun handleShare(intent: Intent) {
        if (intent.action != Intent.ACTION_SEND) return
        val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        intent.removeExtra(Intent.EXTRA_STREAM)
        intent.removeExtra(Intent.EXTRA_TEXT)
        if (uri != null) import(uri, null)
        else if (text != null) {
            val value = mapOf("text" to text)
            if (ready) channel.invokeMethod("share", value) else pending = value
        }
    }

    // Content URIs need not be seekable and their grant may be temporary.
    // Stage in a private, random cache file for checksumming and retries.
    private fun import(uri: Uri, result: MethodChannel.Result?) {
        io.execute {
            var temp: File? = null
            try {
                require(uri.scheme == "content")
                val label = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                    ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "Shared file"
                val dir = File(cacheDir, "outgoing").also { it.mkdirs() }
                dir.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 86400000L }
                    ?.forEach { it.delete() }
                val local = File.createTempFile("send-", ".tmp", dir)
                temp = local
                requireNotNull(contentResolver.openInputStream(uri)).use { input ->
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
                val file = mapOf("name" to label, "path" to local.path)
                main.post {
                    if (result != null) result.success(file)
                    else if (ready) channel.invokeMethod("share", file)
                    else pending = file
                }
            } catch (_: Exception) {
                temp?.delete()
                main.post {
                    if (result != null) result.error("read", "Check file access and free space", null)
                    else channel.invokeMethod("error", null)
                }
            }
        }
    }

    @Deprecated("Uses the FlutterActivity result bridge")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode !in PICK..SCAN) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val reply = response ?: return
        response = null
        if (resultCode != Activity.RESULT_OK) {
            reply.success(null)
            return
        }
        if (requestCode == SCAN) {
            reply.success(ScanContract().parseResult(resultCode, data).contents)
            return
        }
        val uri = data?.data ?: return reply.success(null)
        if (requestCode == PICK) {
            import(uri, reply)
            return
        }
        val source = export ?: return reply.success(false)
        export = null
        io.execute {
            try {
                require(uri.scheme == "content")
                requireNotNull(contentResolver.openOutputStream(uri, "wt")).use { output ->
                    source.inputStream().use { it.copyTo(output, 256 * 1024) }
                }
                main.post { reply.success(true) }
            } catch (_: Exception) {
                main.post { reply.error("write", "Could not save a copy", null) }
            }
        }
    }

    override fun onStop() {
        if (::radios.isInitialized) radios.stopBle()
        super.onStop()
    }

    override fun onDestroy() {
        io.shutdown()
        super.onDestroy()
    }

    companion object {
        private const val PICK = 20241
        private const val SAVE = 20242
        private const val SCAN = 20243
    }
}
