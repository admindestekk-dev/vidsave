package dev.admindestekk.vidsave

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import org.json.JSONObject
import java.util.ArrayDeque
import java.util.Locale

class ExternalShareDownloadService : Service() {
    companion object {
        const val EXTRA_SHARED_URL = "shared_media_url"
        const val EXTRA_MEDIA_TYPE = "shared_media_type"
        const val EXTRA_DOWNLOAD_HEADERS = "download_headers_json"
        const val EXTRA_DEVICE_ONLY = "device_only"
        const val PREFERENCES = "external_share_download"
        private const val CHANNEL_ID = "vidsave_share_download"
        private const val COMPLETE_CHANNEL_ID = "vidsave_share_complete"
        private const val FOREGROUND_NOTIFICATION_ID = 8432
        private const val COMPLETE_NOTIFICATION_ID = 8433
        private const val METHOD_CHANNEL = "vidsave/external_share_download"
        private const val PUBLIC_DOWNLOADS_CHANNEL = "vidsave/public_downloads"
    }

    private data class QueuedDownload(
        val url: String,
        val type: String,
        val key: String,
        val token: String,
        val headers: Map<String, String>,
        val deviceOnly: Boolean,
    )
    private val pendingUrls = ArrayDeque<QueuedDownload>()
    private var activeQueuedDownload: QueuedDownload? = null
    private var engine: FlutterEngine? = null
    private var methodChannel: MethodChannel? = null
    private var completedDownloads = 0
    private var failedDownloads = 0
    private var lastFileName: String? = null
    private var lastError: String? = null
    private lateinit var notificationManager: NotificationManager
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onCreate() {
        super.onCreate()
        notificationManager = getSystemService(NotificationManager::class.java)
        createNotificationChannels()
        startForegroundCompat(buildProgressNotification(null, "Hazırlanıyor…"))
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.getBooleanExtra(EXTRA_DEVICE_ONLY, false) == true) {
            acquireWakeLock()
        }
        val sharedUrl = intent?.getStringExtra(EXTRA_SHARED_URL)
        val mediaType = normalizeMediaType(intent?.getStringExtra(EXTRA_MEDIA_TYPE))
        var rejectedDuplicate = false
        if (!sharedUrl.isNullOrBlank()) {
            val url = sharedUrl.trim()
            val headers = try {
                parseDownloadHeaders(intent.getStringExtra(EXTRA_DOWNLOAD_HEADERS))
            } catch (error: Exception) {
                Log.e("VidSaveShare", "Download headers could not be decoded", error)
                lastError = "İndirme başlıkları okunamadı."
                finishDownloads(success = false)
                return START_NOT_STICKY
            }
            val reservation = DownloadRequestRegistry.enqueue(
                applicationContext,
                url,
                mediaType,
            )
            if (reservation != null) {
                pendingUrls.addLast(
                    QueuedDownload(
                        url,
                        mediaType,
                        reservation.first,
                        reservation.second,
                        headers,
                        intent.getBooleanExtra(EXTRA_DEVICE_ONLY, false),
                    ),
                )
            } else {
                rejectedDuplicate = true
                Log.d("VidSaveShare", "Ignoring a duplicate queued download request")
            }
        } else if (pendingUrls.isEmpty() && engine == null) {
            lastError = "Paylaşılan metinde geçerli bir video bağlantısı bulunamadı."
        }

        if (engine == null) {
            if (rejectedDuplicate) {
                stopSelfResult(startId)
                return START_NOT_STICKY
            }
            startBackgroundFlutterEngine()
        }
        return START_REDELIVER_INTENT
    }

    private fun startBackgroundFlutterEngine() {
        try {
            val backgroundEngine = FlutterEngine(this)
            GeneratedPluginRegistrant.registerWith(backgroundEngine)
            engine = backgroundEngine
            installMethodChannels(backgroundEngine)
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(applicationContext)
            loader.ensureInitializationComplete(applicationContext, null)
            backgroundEngine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(
                    loader.findAppBundlePath(),
                    "externalShareDownloadEntrypoint",
                ),
            )
        } catch (error: Exception) {
            Log.e("VidSaveShare", "Background Flutter engine failed to start", error)
            lastError = error.localizedMessage ?: "Arka plan indirmesi başlatılamadı."
            finishDownloads(success = false)
        }
    }

    private fun installMethodChannels(backgroundEngine: FlutterEngine) {
        AdOperationCounter.register(applicationContext, backgroundEngine)
        ReviewDownloadCounter.register(applicationContext, backgroundEngine)
        MethodChannel(
            backgroundEngine.dartExecutor.binaryMessenger,
            DownloadRequestRegistry.CHANNEL,
        ).setMethodCallHandler { call, result ->
            DownloadRequestRegistry.handle(applicationContext, call, result)
        }
        methodChannel = MethodChannel(
            backgroundEngine.dartExecutor.binaryMessenger,
            METHOD_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeNextUrl" -> {
                        val next = if (pendingUrls.isEmpty()) null else pendingUrls.removeFirst()
                        activeQueuedDownload = next
                        result.success(
                            if (next == null) null
                            else mapOf(
                                "url" to next.url,
                                "type" to next.type,
                                "deduplicationKey" to next.key,
                                "deduplicationToken" to next.token,
                                "headers" to next.headers,
                                "deviceOnly" to next.deviceOnly,
                            )
                        )
                    }
                    "completeCurrentUrl" -> {
                        activeQueuedDownload?.let {
                            DownloadRequestRegistry.releaseQueued(it.key, it.token)
                        }
                        activeQueuedDownload = null
                        result.success(null)
                    }
                    "updateProgress" -> {
                        val progress = call.argument<Int>("progress")
                        val speed = call.argument<String>("speed").orEmpty()
                        updateProgress(progress, speed)
                        result.success(null)
                    }
                    "finishIfIdle" -> {
                        if (pendingUrls.isNotEmpty()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val success = call.argument<Boolean>("success") == true
                        completedDownloads = call.argument<Int>("succeeded") ?: 0
                        failedDownloads = call.argument<Int>("failed") ?: 0
                        lastFileName = call.argument<String>("fileName")
                        lastError = call.argument<String>("error") ?: lastError
                        finishDownloads(success)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(
            backgroundEngine.dartExecutor.binaryMessenger,
            PUBLIC_DOWNLOADS_CHANNEL,
        ).setMethodCallHandler { call, result ->
            if (call.method != "saveToDownloads") {
                result.notImplemented()
            } else {
                PublicMediaExporter.export(
                    applicationContext,
                    call.argument<String>("sourcePath"),
                    call.argument<String>("fileName"),
                    result,
                )
            }
        }
    }

    private fun normalizeMediaType(type: String?): String =
        when (type?.trim()?.lowercase(Locale.ROOT)) {
            "mp3", "audio" -> "mp3"
            "photo", "image", "picture" -> "photo"
            else -> "video"
        }

    private fun parseDownloadHeaders(json: String?): Map<String, String> {
        if (json.isNullOrBlank()) return emptyMap()
        val objectValue = JSONObject(json)
        return buildMap {
            val keys = objectValue.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                put(key, objectValue.optString(key))
            }
        }
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        wakeLock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$packageName:media-download")
            .apply {
                setReferenceCounted(false)
                acquire()
            }
    }

    private fun updateProgress(progress: Int?, speed: String) {
        val percent = progress?.coerceIn(0, 100)
        val message = if (percent == null) {
            "İndiriliyor…"
        } else {
            "%$percent indiriliyor${if (speed.isBlank()) "" else " • $speed"}"
        }

        notificationManager.notify(
            FOREGROUND_NOTIFICATION_ID,
            buildProgressNotification(percent, message),
        )

        // Eğer harici overlay butonu servisi aktifse ona da canlı ilerlemeyi yansıt
        try {
            val overlayIntent = Intent(this, ExternalAppDownloadOverlayService::class.java).apply {
                action = ExternalAppDownloadOverlayService.ACTION_DOWNLOAD_PROGRESS
                putExtra(ExternalAppDownloadOverlayService.EXTRA_PROGRESS, percent ?: 0)
                putExtra(ExternalAppDownloadOverlayService.EXTRA_SPEED, speed)
            }
            startService(overlayIntent)
        } catch (_: Exception) {}
    }

    private fun finishDownloads(success: Boolean) {
        releaseQueueReservations()
        if (success) {
            vibrateCompletion()
        }

        val title = if (success) "İndirme tamamlandı" else "İndirme başarısız"
        val detail = when {
            success && !lastFileName.isNullOrBlank() -> lastFileName!!
            success -> "$completedDownloads medya indirildi"
            !lastError.isNullOrBlank() -> lastError!!
            failedDownloads > 0 -> "$failedDownloads bağlantı indirilemedi"
            else -> "Bağlantıyı kontrol edip tekrar deneyin."
        }
        notificationManager.notify(
            COMPLETE_NOTIFICATION_ID,
            buildCompletionNotification(title, detail),
        )

        // Harici overlay butonuna indirme sonucunu bildir
        try {
            val overlayIntent = Intent(this, ExternalAppDownloadOverlayService::class.java).apply {
                action = ExternalAppDownloadOverlayService.ACTION_DOWNLOAD_FINISHED
                putExtra(ExternalAppDownloadOverlayService.EXTRA_SUCCESS, success)
                putExtra(ExternalAppDownloadOverlayService.EXTRA_MESSAGE, if (success) "İndirildi: ${lastFileName ?: "Tamamlandı"}" else (lastError ?: "İndirme başarısız"))
            }
            startService(overlayIntent)
        } catch (_: Exception) {}

        @Suppress("DEPRECATION")
        stopForeground(true)
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        stopSelf()
    }

    private fun buildProgressNotification(progress: Int?, message: String): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(R.drawable.ic_notification_download)
            .setContentTitle("VidSave • Arka plan indirmesi")
            .setContentText(message)
            .setProgress(100, progress ?: 0, progress == null)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .build()
    }

    private fun buildCompletionNotification(title: String, message: String): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
            ?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val pendingIntent = launchIntent?.let {
            PendingIntent.getActivity(
                this,
                COMPLETE_NOTIFICATION_ID,
                it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, COMPLETE_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(R.drawable.ic_notification_download)
            .setContentTitle(title)
            .setContentText(message)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .setCategory(Notification.CATEGORY_STATUS)
            .build()
    }

    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        notificationManager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                "Arka plan indirmeleri",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Paylaşılan videoların indirme ilerlemesi"
                setSound(null, null)
                enableVibration(false)
            },
        )
        notificationManager.createNotificationChannel(
            NotificationChannel(
                COMPLETE_CHANNEL_ID,
                "İndirme tamamlandı",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = "Arka plan indirmeleri tamamlandığında bildirim"
                enableVibration(false)
            },
        )
    }

    private fun vibrateCompletion() {
        val vibrator = getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            ?: return
        if (!vibrator.hasVibrator()) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            vibrator.vibrate(
                VibrationEffect.createOneShot(180, VibrationEffect.DEFAULT_AMPLITUDE),
            )
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(180)
        }
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                FOREGROUND_NOTIFICATION_ID,
                notification,
                android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(FOREGROUND_NOTIFICATION_ID, notification)
        }

    }

    private fun releaseQueueReservations() {
        activeQueuedDownload?.let {
            DownloadRequestRegistry.releaseQueued(it.key, it.token)
        }
        activeQueuedDownload = null
        while (pendingUrls.isNotEmpty()) {
            val queued = pendingUrls.removeFirst()
            DownloadRequestRegistry.releaseQueued(queued.key, queued.token)
        }
    }

    override fun onDestroy() {
        releaseQueueReservations()
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        methodChannel?.setMethodCallHandler(null)
        engine?.destroy()
        engine = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
