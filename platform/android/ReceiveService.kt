// SPDX-License-Identifier: Apache-2.0
package org.fossdrop.app

import android.Manifest
import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

// All callbacks run on the main thread. Only the activity can request permission
// or start the foreground service. Notification replies never require a view.
object ReceiverHost {
    const val PERMISSION = 20244
    const val ONGOING = 1
    private const val STATUS = "receiver"
    private const val INCOMING = "offers"
    private const val RESULTS = "transfers"
    private var activity: MainActivity? = null
    private lateinit var app: Context
    private lateinit var channel: MethodChannel
    private lateinit var manager: NotificationManager
    var engine: FlutterEngine? = null
        private set
    private var starting: MethodChannel.Result? = null
    private var serviceRequested = false
    private val main = Handler(Looper.getMainLooper())
    private val startupTimeout = Runnable { startFailed() }
    private var running = false
    private val offers = mutableMapOf<String, String>()

    fun attach(host: MainActivity, flutter: FlutterEngine) {
        activity = host
        if (engine != null) return
        engine = flutter
        app = host.applicationContext
        manager = app.getSystemService(NotificationManager::class.java)!!
        // Pending offers from a terminated process are no longer valid.
        manager.activeNotifications.filter { it.tag?.startsWith("offer:") == true }
            .forEach { manager.cancel(it.tag, it.id) }
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannels(listOf(
                NotificationChannel(STATUS, "Background receiving", NotificationManager.IMPORTANCE_LOW),
                NotificationChannel(INCOMING, "Incoming files", NotificationManager.IMPORTANCE_HIGH),
                NotificationChannel(RESULTS, "Transfer results", NotificationManager.IMPORTANCE_DEFAULT)
            ))
        }
        channel = MethodChannel(flutter.dartExecutor.binaryMessenger, "org.fossdrop/background")
        channel.setMethodCallHandler(::handle)
    }

    fun detach(host: MainActivity): Boolean {
        if (activity !== host) return false
        activity = null
        // A permission request belongs to this activity. Once Android has
        // been asked to start the service, its reply belongs to the engine.
        if (!serviceRequested && starting != null) startFailed()
        return true
    }

    private fun allowed(): Boolean = manager.areNotificationsEnabled() &&
        (Build.VERSION.SDK_INT < 26 ||
            manager.getNotificationChannel(INCOMING)?.importance != NotificationManager.IMPORTANCE_NONE)

    private fun handle(call: MethodCall, reply: MethodChannel.Result) {
        val job = call.argument<String>("job") ?: ""
        try {
            when (call.method) {
                "receiverSettings" -> {
                    val host = activity ?: return reply.error("settings", "No attached activity", null)
                    val battery = call.argument<Boolean>("battery") == true
                    val packageUri = Uri.parse("package:${app.packageName}")
                    val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, packageUri)
                    val exempt = app.getSystemService(android.os.PowerManager::class.java)
                        ?.isIgnoringBatteryOptimizations(app.packageName) == true
                    val intent = when {
                        battery && !exempt -> Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, packageUri)
                        battery || Build.VERSION.SDK_INT < 26 -> details
                        else -> Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, app.packageName)
                            .putExtra(Settings.EXTRA_CHANNEL_ID, STATUS)
                    }
                    try {
                        host.startActivity(intent)
                    } catch (_: ActivityNotFoundException) {
                        host.startActivity(details)
                    }
                }
                "enable" -> {
                    val host = activity ?: return reply.error("start", "No attached activity", null)
                    if (running) return reply.success(true)
                    if (starting != null) return reply.success(false)
                    starting = reply
                    if (Build.VERSION.SDK_INT >= 33 && call.argument<Boolean>("restore") != true &&
                        host.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        host.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), PERMISSION)
                    } else permissionResult(host)
                    return
                }
                "disable" -> {
                    main.removeCallbacks(startupTimeout)
                    starting?.success(false)
                    starting = null
                    serviceRequested = false
                    running = false
                    clearOffers()
                    app.stopService(Intent(app, ReceiveService::class.java))
                    return reply.success(true)
                }
                "dismiss" -> dismiss(job)
                "offer", "result" -> {
                    if (!running) return reply.success(null)
                    val offer = call.method == "offer"
                    val builder = notification(if (offer) INCOMING else RESULTS)
                        .setContentTitle(call.argument<String>("title"))
                        .setContentText(call.argument<String>("body"))
                        .setAutoCancel(!offer)
                    if (offer) {
                        val token = UUID.randomUUID().toString()
                        offers[job] = token
                        builder.setOngoing(true).setOnlyAlertOnce(true)
                            .addAction(action(job, token, false)).addAction(action(job, token, true))
                        if (Build.VERSION.SDK_INT >= 26) builder.setTimeoutAfter(120000L)
                        manager.notify("offer:$job", 2, builder.build())
                    } else {
                        manager.notify(3, builder.build())
                    }
                }
                else -> return reply.notImplemented()
            }
            reply.success(null)
        } catch (_: Exception) {
            if (starting === reply) starting = null
            reply.error("background", "Notification service unavailable", null)
        }
    }

    fun permissionResult(host: MainActivity) {
        if (host !== activity || starting == null || serviceRequested) return
        try {
            if (!allowed()) {
                starting?.success(false)
                starting = null
                return
            }
            val intent = Intent(host, ReceiveService::class.java)
            checkNotNull(if (Build.VERSION.SDK_INT >= 26) host.startForegroundService(intent)
                else host.startService(intent))
            serviceRequested = true
            // Some devices defer or suppress service delivery under battery
            // restrictions. Don't leave the retained session waiting forever.
            main.postDelayed(startupTimeout, 15000L)
        } catch (_: Exception) {
            startFailed()
        }
    }

    fun startFailed() {
        main.removeCallbacks(startupTimeout)
        serviceRequested = false
        val reply = starting ?: return
        starting = null
        val restricted = Build.VERSION.SDK_INT >= 28 &&
            app.getSystemService(ActivityManager::class.java)?.isBackgroundRestricted == true
        reply.error(if (restricted) "restricted" else "start", "Could not start background receiving", null)
    }

    fun started() {
        main.removeCallbacks(startupTimeout)
        serviceRequested = false
        running = true
        starting?.success(true)
        starting = null
    }

    fun stopped() {
        if (!running) return
        running = false
        clearOffers()
        channel.invokeMethod("stopped", null)
    }

    fun status(): Notification? {
        if (engine == null || !serviceRequested || !allowed()) return null
        val builder = notification(STATUS)
            .setContentTitle(app.applicationInfo.loadLabel(app.packageManager))
            .setContentText("Listening for files on the local network")
            .setOngoing(true).setShowWhen(false).setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    @Suppress("DEPRECATION")
    private fun notification(id: String): Notification.Builder {
        val open = Intent(app, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(app, id)
            else Notification.Builder(app).setPriority(if (id == STATUS) Notification.PRIORITY_LOW else Notification.PRIORITY_HIGH)
        return builder.setSmallIcon(R.drawable.notification)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(PendingIntent.getActivity(app, 0, open, PendingIntent.FLAG_IMMUTABLE))
    }

    private fun action(job: String, token: String, yes: Boolean): Notification.Action {
        val intent = Intent(app, OfferAction::class.java).setAction("$token:$yes")
            .putExtra("job", job).putExtra("token", token).putExtra("yes", yes)
        val pending = PendingIntent.getBroadcast(app, 0, intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT)
        val builder = Notification.Action.Builder(null, if (yes) "Accept" else "Decline", pending)
        if (Build.VERSION.SDK_INT >= 31) builder.setAuthenticationRequired(true)
        return builder.build()
    }

    private fun dismiss(job: String) {
        offers.remove(job)
        manager.cancel("offer:$job", 2)
    }

    private fun clearOffers() = offers.keys.toList().forEach(::dismiss)

    fun respond(intent: Intent) {
        val job = intent.getStringExtra("job") ?: return
        val token = offers[job] ?: return
        if (!running || intent.getStringExtra("token") != token) return
        if (app.getSystemService(KeyguardManager::class.java)?.isDeviceLocked == true) return
        dismiss(job)
        channel.invokeMethod("respond", mapOf("job" to job, "yes" to intent.getBooleanExtra("yes", false)))
    }
}

class OfferAction : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = ReceiverHost.respond(intent)
}

class ReceiveService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            startForeground(ReceiverHost.ONGOING, requireNotNull(ReceiverHost.status()))
            ReceiverHost.started()
        } catch (_: Exception) {
            ReceiverHost.startFailed()
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        ReceiverHost.stopped()
        super.onDestroy()
    }
}
