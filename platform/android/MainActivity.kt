// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ext.SdkExtensions
import android.provider.MediaStore
import android.provider.Settings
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
    private lateinit var updates: MethodChannel
    private var response: MethodChannel.Result? = null
    private var export: File? = null
    private lateinit var radios: NearbyRadios

    // Let Flutter create the first engine (including test entry points). The
    // service and any later activity then use that same isolate and listener.
    override fun provideFlutterEngine(context: Context): FlutterEngine? = ReceiverHost.engine
    override fun shouldDestroyEngineWithHost() = false
    override fun shouldRestoreAndSaveState() = false
    override fun getCachedEngineId(): String? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        ReceiverHost.attach(this, engine)
        AppUpdates.attach(this)
        updates = MethodChannel(engine.dartExecutor.binaryMessenger, "org.fossdrop/updates")
        updates.setMethodCallHandler { call, result ->
            AppUpdates.handle(this, call.method, call.argument<Number>("version"), call.argument<String>("sha"), result)
        }
        radios = NearbyRadios(this, engine.dartExecutor.binaryMessenger)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "org.fossdrop/files")
        FileAccess.attach(this, channel)
        channel.setMethodCallHandler { call, result ->
            if (call.method == "ready") {
                FileAccess.ready(result)
                return@setMethodCallHandler
            }
            if (call.method == "recentEntries") {
                FileAccess.recent(call.argument<Boolean>("images") == true, result)
                return@setMethodCallHandler
            }
            if (call.method in setOf("folders", "folderEntries", "folderPick", "forgetFolder", "openEntry", "toggleFavorite", "folderPreview")) {
                FileAccess.browse(call.method, call.argument("tree"), call.argument("id"), result)
                return@setMethodCallHandler
            }
            if (call.method == "folderThumbnail") {
                FileAccess.thumbnail(call.argument("tree"), call.argument("id"), result)
                return@setMethodCallHandler
            }
            if (call.method == "storageAccess") {
                result.success(SharedStorage.allowed())
                return@setMethodCallHandler
            }
            if (call.method == "browserSort" || call.method == "saveBrowserSort") {
                FileAccess.sortOrder(call.argument("order"), result)
                return@setMethodCallHandler
            }
            if (call.method == "editFile") {
                FileAccess.edit(call, result)
                return@setMethodCallHandler
            }
            if (response != null || FileAccess.pick != null || FileAccess.folder != null || FileAccess.settings != null) {
                result.error("busy", "Finish the current selection first", null)
                return@setMethodCallHandler
            }
            response = result
            try {
                when (call.method) {
                    "storageSettings" -> {
                        response = null
                        FileAccess.settings = result
                        launch(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                            Uri.parse("package:$packageName")), STORAGE)
                    }
                    "pick" -> {
                        response = null
                        FileAccess.pick = result
                        val photoPicker = call.argument<Boolean>("photoPicker") == true
                        openPicker(call.argument<Boolean>("images") == true || photoPicker, photoPicker)
                    }
                    "openFolder" -> {
                        response = null
                        FileAccess.folder = result
                        launch(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                            putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                        }, FOLDER)
                    }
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
                if (FileAccess.pick === result) FileAccess.pick = null
                if (FileAccess.folder === result) FileAccess.folder = null
                if (FileAccess.settings === result) FileAccess.settings = null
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
        if (current) {
            channel.setMethodCallHandler(null)
            updates.setMethodCallHandler(null)
        }
        response?.success(null)
        response = null
        super.cleanUpFlutterEngine(engine)
    }

    @Suppress("DEPRECATION")
    private fun launch(intent: Intent, request: Int) = startActivityForResult(intent, request)

    private fun openPicker(images: Boolean, photoPicker: Boolean) {
        if (photoPicker && (Build.VERSION.SDK_INT >= 33 ||
                (Build.VERSION.SDK_INT >= 30 && SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >= 2))) {
            try {
                launch(Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                    type = "image/*"
                    putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                }, PICK)
                return
            } catch (_: ActivityNotFoundException) {
                // The Android image document picker is available on older devices.
            }
        }
        launch(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            type = if (images) "image/*" else "*/*"
            addCategory(Intent.CATEGORY_OPENABLE)
            putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }, PICK)
    }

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
        if (uri != null && uri.authority != "$packageName.shared") FileAccess.stage(uri, null)
        else if (text != null) FileAccess.share(mapOf("text" to text))
    }

    @Deprecated("Uses the FlutterActivity result bridge")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (AppUpdates.activityResult(this, requestCode)) return
        if (requestCode == STORAGE) {
            FileAccess.settings?.success(SharedStorage.allowed())
            FileAccess.settings = null
            return
        }
        if (requestCode == PICK) {
            FileAccess.picked(data.takeIf { resultCode == Activity.RESULT_OK })
            return
        }
        if (requestCode == FOLDER) {
            FileAccess.openedFolder(data.takeIf { resultCode == Activity.RESULT_OK })
            return
        }
        if (requestCode != SAVE && requestCode != SCAN) {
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
        private const val FOLDER = 20245
        private const val STORAGE = 20246
    }
}
