package dev.admindestekk.vidsave

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import androidx.core.view.WindowCompat
import androidx.core.app.NotificationManagerCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

class MainActivity : AudioServiceActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.enableEdgeToEdge(window)
    }

    companion object {
        private const val DOWNLOADS_CHANNEL = "vidsave/public_downloads"
        private const val RINGTONE_CHANNEL = "vidsave/ringtone"
        private const val STATUS_SAVER_CHANNEL = "vidsave/status_saver"
        private const val OVERLAY_CHANNEL = "vidsave/external_app_download_overlay"
        private const val LONG_VIDEO_CHANNEL = "vidsave/long_video_download"
        private const val WRITE_STORAGE_REQUEST = 4207
        private const val RINGTONE_STORAGE_REQUEST = 4208
        private const val RINGTONE_SETTINGS_REQUEST = 4209
        private const val RINGTONE_PICKER_REQUEST = 4210
        private const val STATUS_STORAGE_REQUEST = 4211
    }

    private var pendingLegacyExport: Triple<String, String, String?>? = null
    private var pendingLegacyResult: MethodChannel.Result? = null
    private var pendingRingtone: Pair<String, String>? = null
    private var pendingRingtoneResult: MethodChannel.Result? = null
    private var pendingStatusExport: Triple<String, String, String>? = null
    private var pendingStatusExportResult: MethodChannel.Result? = null
    private var pendingOverlayDownloadUrl: String? = null
    private var pendingOverlayOpenDownload: Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AdOperationCounter.register(applicationContext, flutterEngine)
        ReviewDownloadCounter.register(applicationContext, flutterEngine, foreground = true)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DownloadRequestRegistry.CHANNEL,
        ).setMethodCallHandler { call, result ->
            DownloadRequestRegistry.handle(applicationContext, call, result)
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DOWNLOADS_CHANNEL,
        ).setMethodCallHandler { call, result ->
            if (call.method != "saveToDownloads") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val sourcePath = call.argument<String>("sourcePath")
            val fileName = call.argument<String>("fileName")
            val mediaType = call.argument<String>("mediaType")
            if (sourcePath.isNullOrBlank() || fileName.isNullOrBlank()) {
                result.error("invalid_arguments", "Dosya yolu veya adı eksik.", null)
                return@setMethodCallHandler
            }

            if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P &&
                checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                if (pendingLegacyResult != null) {
                    result.error("export_in_progress", "Başka bir kayıt işlemi sürüyor.", null)
                    return@setMethodCallHandler
                }
                pendingLegacyExport = Triple(sourcePath, fileName, mediaType)
                pendingLegacyResult = result
                requestPermissions(
                    arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                    WRITE_STORAGE_REQUEST,
                )
                return@setMethodCallHandler
            }

            PublicMediaExporter.export(
                applicationContext,
                sourcePath,
                fileName,
                result,
                mediaType,
            )
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            LONG_VIDEO_CHANNEL,
        ).setMethodCallHandler { call, result ->
            if (call.method != "startDownload") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val url = call.argument<String>("url")?.trim()
            if (url.isNullOrEmpty()) {
                result.error("invalid_url", "Video bağlantısı eksik.", null)
                return@setMethodCallHandler
            }

            val headers = call.argument<Map<*, *>>("headers").orEmpty()
            val serializedHeaders = JSONObject().apply {
                headers.forEach { (key, value) ->
                    if (key is String && value != null) put(key, value.toString())
                }
            }.toString()
            val serviceIntent = Intent(
                this,
                ExternalShareDownloadService::class.java,
            ).apply {
                putExtra(ExternalShareDownloadService.EXTRA_SHARED_URL, url)
                putExtra(ExternalShareDownloadService.EXTRA_MEDIA_TYPE, "video")
                putExtra(
                    ExternalShareDownloadService.EXTRA_DOWNLOAD_HEADERS,
                    serializedHeaders,
                )
                putExtra(ExternalShareDownloadService.EXTRA_DEVICE_ONLY, true)
            }
            try {
                startForegroundService(serviceIntent)
                result.success(null)
            } catch (error: Exception) {
                result.error(
                    "service_start_failed",
                    error.localizedMessage ?: "Ön plan indirme servisi başlatılamadı.",
                    null,
                )
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            RINGTONE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            if (call.method != "setRingtone") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val sourcePath = call.argument<String>("sourcePath")
            val fileName = call.argument<String>("fileName")
            if (sourcePath.isNullOrBlank() || fileName.isNullOrBlank()) {
                result.error("invalid_arguments", "Dosya yolu veya adı eksik.", null)
                return@setMethodCallHandler
            }
            if (pendingRingtoneResult != null) {
                result.error("ringtone_in_progress", "Başka bir zil sesi işlemi sürüyor.", null)
                return@setMethodCallHandler
            }
            pendingRingtone = sourcePath to fileName
            pendingRingtoneResult = result
            requestRingtoneSettingsAccess()
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            STATUS_SAVER_CHANNEL,
        ).setMethodCallHandler { call, result ->
            if (call.method != "saveToGallery") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val sourceUri = call.argument<String>("sourceUri")
            val fileName = call.argument<String>("fileName")
            val mimeType = call.argument<String>("mimeType")
            if (sourceUri.isNullOrBlank() ||
                fileName.isNullOrBlank() ||
                mimeType.isNullOrBlank()
            ) {
                result.error("invalid_arguments", "Durum dosyası bilgileri eksik.", null)
                return@setMethodCallHandler
            }
            if (pendingStatusExportResult != null) {
                result.error("export_in_progress", "Başka bir kayıt işlemi sürüyor.", null)
                return@setMethodCallHandler
            }
            if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P &&
                checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                pendingStatusExport = Triple(sourceUri, fileName, mimeType)
                pendingStatusExportResult = result
                requestPermissions(
                    arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                    STATUS_STORAGE_REQUEST,
                )
                return@setMethodCallHandler
            }
            PublicMediaExporter.exportStatus(
                applicationContext,
                sourceUri,
                fileName,
                mimeType,
                result,
            )
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            OVERLAY_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getStatus" -> result.success(
                    mapOf(
                        "canDrawOverlays" to ExternalAppOverlayPermissions.canDrawOverlays(this),
                        "hasUsageAccess" to ExternalAppOverlayPermissions.hasUsageAccess(this),
                        "notificationsEnabled" to overlayNotificationsEnabled(),
                        "enabled" to getSharedPreferences(
                            ExternalAppDownloadOverlayService.PREFERENCES,
                            MODE_PRIVATE,
                        ).getBoolean(
                            ExternalAppDownloadOverlayService.ENABLED_KEY,
                            false,
                        ),
                    ),
                )
                "requestNextPermission" -> {
                    if (!ExternalAppOverlayPermissions.canDrawOverlays(this)) {
                        startActivity(
                            Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                    }
                    result.success(null)
                }
                "isIgnoringBatteryOptimizations" -> {
                    val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
                    result.success(powerManager.isIgnoringBatteryOptimizations(packageName))
                }
                "openBatteryOptimizationSettings" -> {
                    startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    result.success(null)
                }
                "openNotificationSettings" -> {
                    val notificationSettings = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                            putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            putExtra(
                                Settings.EXTRA_CHANNEL_ID,
                                ExternalAppDownloadOverlayService.NOTIFICATION_CHANNEL,
                            )
                        }
                    } else {
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.parse("package:$packageName")
                        }
                    }
                    startActivity(notificationSettings)
                    result.success(null)
                }
                "start" -> {
                    if (!ExternalAppOverlayPermissions.canDrawOverlays(this)) {
                        result.error(
                            "permissions_required",
                            "Ekran üstü görüntüleme izni gerekli.",
                            null,
                        )
                    } else {
                        getSharedPreferences(
                            ExternalAppDownloadOverlayService.PREFERENCES,
                            MODE_PRIVATE,
                        ).edit().putBoolean(
                            ExternalAppDownloadOverlayService.ENABLED_KEY,
                            true,
                        ).apply()
                        startOverlayService()
                        result.success(null)
                    }
                }
                "stop" -> {
                    getSharedPreferences(
                        ExternalAppDownloadOverlayService.PREFERENCES,
                        MODE_PRIVATE,
                    ).edit().putBoolean(
                        ExternalAppDownloadOverlayService.ENABLED_KEY,
                        false,
                    ).apply()
                    stopService(
                        Intent(this, ExternalAppDownloadOverlayService::class.java),
                    )
                    result.success(null)
                }
                "beginBackgroundDownload" -> {
                    val enabled = getSharedPreferences(
                        ExternalAppDownloadOverlayService.PREFERENCES,
                        MODE_PRIVATE,
                    ).getBoolean(
                        ExternalAppDownloadOverlayService.ENABLED_KEY,
                        false,
                    )
                    if (!enabled || !ExternalAppOverlayPermissions.canDrawOverlays(this)) {
                        result.error(
                            "overlay_unavailable",
                            "Dış uygulama indirme düğmesi etkin değil.",
                            null,
                        )
                    } else {
                        startOverlayService(
                            ExternalAppDownloadOverlayService.ACTION_DOWNLOAD_STARTED,
                        )
                        moveTaskToBack(true)
                        result.success(null)
                    }
                }
                "updateDownloadProgress" -> {
                    val enabled = getSharedPreferences(
                        ExternalAppDownloadOverlayService.PREFERENCES,
                        MODE_PRIVATE,
                    ).getBoolean(
                        ExternalAppDownloadOverlayService.ENABLED_KEY,
                        false,
                    )
                    val progress = call.argument<Double>("progress")
                    val speed = call.argument<String>("speed")
                    if (!enabled) {
                        result.success(null)
                    } else if (progress == null || !progress.isFinite() || speed == null) {
                        result.error(
                            "invalid_progress",
                            "İndirme ilerleme bilgisi geçersiz.",
                            null,
                        )
                    } else {
                        startService(
                            Intent(
                                this,
                                ExternalAppDownloadOverlayService::class.java,
                            ).apply {
                                action =
                                    ExternalAppDownloadOverlayService.ACTION_DOWNLOAD_PROGRESS
                                putExtra(
                                    ExternalAppDownloadOverlayService.EXTRA_PROGRESS,
                                    progress.toInt(),
                                )
                                putExtra(
                                    ExternalAppDownloadOverlayService.EXTRA_SPEED,
                                    speed,
                                )
                            },
                        )
                        result.success(null)
                    }
                }
                "finishBackgroundDownload" -> {
                    val enabled = getSharedPreferences(
                        ExternalAppDownloadOverlayService.PREFERENCES,
                        MODE_PRIVATE,
                    ).getBoolean(
                        ExternalAppDownloadOverlayService.ENABLED_KEY,
                        false,
                    )
                    val success = call.argument<Boolean>("success")
                    if (!enabled) {
                        result.success(null)
                    } else if (success == null) {
                        result.error(
                            "invalid_result",
                            "İndirme sonucu belirtilmedi.",
                            null,
                        )
                    } else {
                        startService(
                            Intent(
                                this,
                                ExternalAppDownloadOverlayService::class.java,
                            ).apply {
                                action =
                                    ExternalAppDownloadOverlayService.ACTION_DOWNLOAD_FINISHED
                                putExtra(
                                    ExternalAppDownloadOverlayService.EXTRA_SUCCESS,
                                    success,
                                )
                                putExtra(
                                    ExternalAppDownloadOverlayService.EXTRA_MESSAGE,
                                    call.argument<String>("message"),
                                )
                            },
                        )
                        result.success(null)
                    }
                }
                "getPendingDownloadUrl" -> {
                    val url = pendingOverlayDownloadUrl
                        ?: intent?.getStringExtra(ExternalAppDownloadOverlayService.EXTRA_PENDING_URL)
                    pendingOverlayDownloadUrl = null
                    intent?.removeExtra(ExternalAppDownloadOverlayService.EXTRA_PENDING_URL)
                    result.success(url)
                }
                "getPendingDownloadRequest" -> {
                    val url = pendingOverlayDownloadUrl
                        ?: intent?.getStringExtra(
                            ExternalAppDownloadOverlayService.EXTRA_PENDING_URL,
                        )
                    val shouldOpen = pendingOverlayOpenDownload
                        || (intent?.getBooleanExtra(
                            ExternalAppDownloadOverlayService.EXTRA_OPEN_DOWNLOAD,
                            false,
                        ) == true)
                    pendingOverlayDownloadUrl = null
                    pendingOverlayOpenDownload = false
                    intent?.removeExtra(
                        ExternalAppDownloadOverlayService.EXTRA_PENDING_URL,
                    )
                    intent?.removeExtra(
                        ExternalAppDownloadOverlayService.EXTRA_OPEN_DOWNLOAD,
                    )
                    val cleanIntent = Intent(this, MainActivity::class.java)
                    setIntent(cleanIntent)
                    result.success(
                        mapOf(
                            "openDownload" to (shouldOpen || url != null),
                            "url" to url,
                        ),
                    )
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val url = intent.getStringExtra(ExternalAppDownloadOverlayService.EXTRA_PENDING_URL)
        pendingOverlayDownloadUrl = url?.takeIf { it.isNotBlank() }
        if (intent.getBooleanExtra(ExternalAppDownloadOverlayService.EXTRA_OPEN_DOWNLOAD, false)) {
            pendingOverlayOpenDownload = true
        }
    }

    @Deprecated("Deprecated in Android")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            RINGTONE_SETTINGS_REQUEST -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
                    Settings.System.canWrite(this)
                ) {
                    continueRingtoneSetup()
                } else {
                    finishRingtoneWithError(
                        "Varsayılan zil sesini değiştirmek için VidSave ayar izni gerekli.",
                    )
                }
            }
            RINGTONE_PICKER_REQUEST -> {
                val result = pendingRingtoneResult ?: return
                if (resultCode != RESULT_OK) {
                    finishRingtone(false)
                    return
                }
                val pickedUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    data?.getParcelableExtra(
                        RingtoneManager.EXTRA_RINGTONE_PICKED_URI,
                        Uri::class.java,
                    )
                } else {
                    @Suppress("DEPRECATION")
                    data?.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
                }
                if (pickedUri == null) {
                    finishRingtoneWithError("Zil sesi seçilemedi.")
                    return
                }
                try {
                    RingtoneManager.setActualDefaultRingtoneUri(
                        this,
                        RingtoneManager.TYPE_RINGTONE,
                        pickedUri,
                    )
                    finishRingtone(true)
                } catch (error: Exception) {
                    finishRingtoneWithError(
                        error.localizedMessage ?: "Varsayılan zil sesi ayarlanamadı.",
                    )
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        ExternalAppDownloadOverlayService.isAppInForeground = true
        val enabled = getSharedPreferences(
            ExternalAppDownloadOverlayService.PREFERENCES,
            MODE_PRIVATE,
        ).getBoolean(ExternalAppDownloadOverlayService.ENABLED_KEY, false)
        val hasPermissions = ExternalAppOverlayPermissions.canDrawOverlays(this)
        if (enabled && hasPermissions) {
            startOverlayService()
        } else if (enabled) {
            getSharedPreferences(
                ExternalAppDownloadOverlayService.PREFERENCES,
                MODE_PRIVATE,
            ).edit().putBoolean(
                ExternalAppDownloadOverlayService.ENABLED_KEY,
                false,
            ).apply()
            stopService(Intent(this, ExternalAppDownloadOverlayService::class.java))
        }
    }

    override fun onPause() {
        ExternalAppDownloadOverlayService.isAppInForeground = false
        super.onPause()
    }

    private fun startOverlayService(action: String? = null) {
        val serviceIntent = Intent(
            this,
            ExternalAppDownloadOverlayService::class.java,
        ).apply {
            if (action != null) this.action = action
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(serviceIntent)
        } else {
            startService(serviceIntent)
        }
    }

    private fun overlayNotificationsEnabled(): Boolean {
        if (!NotificationManagerCompat.from(this).areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = getSystemService(NotificationManager::class.java)
                .getNotificationChannel(ExternalAppDownloadOverlayService.NOTIFICATION_CHANNEL)
            if (channel?.importance == NotificationManager.IMPORTANCE_NONE) return false
        }
        return true
    }

    @Deprecated("Deprecated in Android")
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == STATUS_STORAGE_REQUEST) {
            val result = pendingStatusExportResult ?: return
            val request = pendingStatusExport
            pendingStatusExportResult = null
            pendingStatusExport = null
            if (grantResults.firstOrNull() != PackageManager.PERMISSION_GRANTED) {
                result.error("permission_denied", "Galeriye kayıt izni verilmedi.", null)
                return
            }
            if (request == null) {
                result.error("invalid_request", "Durum kaydı bulunamadı.", null)
                return
            }
            PublicMediaExporter.exportStatus(
                applicationContext,
                request.first,
                request.second,
                request.third,
                result,
            )
            return
        }
        if (requestCode == RINGTONE_STORAGE_REQUEST) {
            if (grantResults.firstOrNull() != PackageManager.PERMISSION_GRANTED) {
                finishRingtoneWithError("Zil sesi dosyasına erişim izni verilmedi.")
            } else {
                continueRingtoneSetup()
            }
            return
        }
        if (requestCode != WRITE_STORAGE_REQUEST) return

        val result = pendingLegacyResult ?: return
        val request = pendingLegacyExport
        pendingLegacyResult = null
        pendingLegacyExport = null
        if (grantResults.firstOrNull() != PackageManager.PERMISSION_GRANTED) {
            result.error("permission_denied", "İndirilenler klasörüne kayıt izni verilmedi.", null)
            return
        }
        if (request == null) {
            result.error("invalid_request", "Kayıt isteği bulunamadı.", null)
            return
        }
        PublicMediaExporter.export(
            applicationContext,
            request.first,
            request.second,
            result,
            request.third,
        )
    }

    private fun requestRingtoneSettingsAccess() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.System.canWrite(this)) {
            try {
                startActivityForResult(
                    Intent(
                        Settings.ACTION_MANAGE_WRITE_SETTINGS,
                        Uri.parse("package:$packageName"),
                    ),
                    RINGTONE_SETTINGS_REQUEST,
                )
            } catch (error: Exception) {
                finishRingtoneWithError(
                    error.localizedMessage ?: "Zil sesi ayarı açılamadı.",
                )
            }
            return
        }
        continueRingtoneSetup()
    }

    private fun continueRingtoneSetup() {
        if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(
                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                RINGTONE_STORAGE_REQUEST,
            )
            return
        }

        val request = pendingRingtone ?: return
        PublicMediaExporter.prepareRingtone(
            applicationContext,
            request.first,
            request.second,
        ) { uri, error ->
            if (error != null || uri == null) {
                finishRingtoneWithError(error ?: "Zil sesi hazırlanamadı.")
                return@prepareRingtone
            }
            runOnUiThread {
                try {
                    startActivityForResult(
                        Intent(RingtoneManager.ACTION_RINGTONE_PICKER).apply {
                            putExtra(
                                RingtoneManager.EXTRA_RINGTONE_TYPE,
                                RingtoneManager.TYPE_RINGTONE,
                            )
                            putExtra(
                                RingtoneManager.EXTRA_RINGTONE_TITLE,
                                "Zil sesi seçin",
                            )
                            putExtra(RingtoneManager.EXTRA_RINGTONE_EXISTING_URI, uri)
                            putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, true)
                            putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
                        },
                        RINGTONE_PICKER_REQUEST,
                    )
                } catch (launchError: Exception) {
                    finishRingtoneWithError(
                        launchError.localizedMessage ?: "Zil sesi seçicisi açılamadı.",
                    )
                }
            }
        }
    }

    private fun finishRingtone(selected: Boolean) {
        val result = pendingRingtoneResult ?: return
        pendingRingtoneResult = null
        pendingRingtone = null
        result.success(selected)
    }

    private fun finishRingtoneWithError(message: String) {
        val result = pendingRingtoneResult ?: return
        pendingRingtoneResult = null
        pendingRingtone = null
        result.error("ringtone_failed", message, null)
    }
}
