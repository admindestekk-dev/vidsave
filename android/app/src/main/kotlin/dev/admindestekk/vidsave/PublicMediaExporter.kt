package dev.admindestekk.vidsave

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

object PublicMediaExporter {
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun export(context: Context, sourcePath: String?, requestedName: String?, result: MethodChannel.Result) {
        val appContext = context.applicationContext
        if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P &&
            appContext.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED
        ) {
            result.error("permission_denied", "Ortak depolamaya kayıt izni verilmedi.", null)
            return
        }
        executor.execute {
            try {
                require(!sourcePath.isNullOrBlank()) { "Dosya yolu eksik." }
                val source = File(sourcePath)
                require(source.isFile) { "İndirilen medya dosyası bulunamadı." }
                val name = requestedName?.substringAfterLast('/')?.substringAfterLast('\\')
                    ?.takeIf { it.isNotBlank() } ?: source.name
                val mimeType = mimeTypeFor(name)
                val location = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    exportWithMediaStore(appContext, source, name, mimeType)
                } else {
                    exportLegacy(appContext, source, name, mimeType)
                }
                mainHandler.post { result.success(location) }
            } catch (error: Exception) {
                Log.e("VidSaveMediaExport", "Dosya ortak depolamaya kaydedilemedi", error)
                mainHandler.post {
                    result.error("export_failed", error.localizedMessage ?: "Dosya kaydedilemedi.", null)
                }
            }
        }
    }

    private fun directoryFor(mimeType: String): String = when {
        mimeType.startsWith("video/") -> "${Environment.DIRECTORY_DOWNLOADS}/VidSave/Video"
        mimeType.startsWith("audio/") -> "${Environment.DIRECTORY_DOWNLOADS}/VidSave/Mp3"
        mimeType.startsWith("image/") -> "${Environment.DIRECTORY_DOWNLOADS}/VidSave/Photo"
        else -> "${Environment.DIRECTORY_DOWNLOADS}/VidSave"
    }

    private fun exportWithMediaStore(context: Context, source: File, name: String, mimeType: String): String {
        val resolver = context.contentResolver
        val collection = when {
            mimeType.startsWith("video/") -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            mimeType.startsWith("audio/") -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            else -> MediaStore.Downloads.EXTERNAL_CONTENT_URI
        }
        val relativePath = "${directoryFor(mimeType)}/"
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, uniqueMediaStoreName(context, collection, name, relativePath))
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(collection, values)
            ?: throw IllegalStateException("Android medya deposu dosya kaydı oluşturamadı.")
        try {
            val output = resolver.openOutputStream(uri)
                ?: throw IllegalStateException("Android medya deposu dosyası açılamadı.")
            output.use { stream -> source.inputStream().use { it.copyTo(stream) } }
            val published = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            check(resolver.update(uri, published, null, null) == 1) {
                "Android medya deposu dosyayı yayınlayamadı."
            }
            return uri.toString()
        } catch (error: Exception) {
            try {
                resolver.delete(uri, null, null)
            } catch (cleanupError: Exception) {
                Log.e("VidSaveMediaExport", "Tamamlanmamış medya kaydı temizlenemedi", cleanupError)
            }
            throw error
        }
    }

    @Suppress("DEPRECATION")
    private fun exportLegacy(context: Context, source: File, name: String, mimeType: String): String {
        val relativePath = directoryFor(mimeType)
        val directory = File(
            Environment.getExternalStoragePublicDirectory(relativePath.substringBefore('/')),
            relativePath.substringAfter('/'),
        )
        check(directory.isDirectory || directory.mkdirs()) { "Ortak medya klasörü oluşturulamadı." }
        var destination = File(directory, name)
        var index = 1
        while (destination.exists()) destination = File(directory, numberedName(name, index++))
        try {
            source.inputStream().use { input -> destination.outputStream().use { input.copyTo(it) } }
        } catch (error: Exception) {
            if (destination.exists() && !destination.delete()) {
                Log.e("VidSaveMediaExport", "Tamamlanmamış dosya silinemedi: $destination")
            }
            throw error
        }
        MediaScannerConnection.scanFile(context, arrayOf(destination.absolutePath), arrayOf(mimeType), null)
        return destination.absolutePath
    }

    private fun uniqueMediaStoreName(context: Context, collection: Uri, name: String, path: String): String {
        var candidate = name
        var index = 1
        while (context.contentResolver.query(
                collection,
                arrayOf(MediaStore.MediaColumns._ID),
                "${MediaStore.MediaColumns.DISPLAY_NAME}=? AND ${MediaStore.MediaColumns.RELATIVE_PATH}=?",
                arrayOf(candidate, path),
                null,
            )?.use { it.moveToFirst() } == true
        ) {
            candidate = numberedName(name, index++)
        }
        return candidate
    }

    private fun numberedName(name: String, index: Int): String {
        val dot = name.lastIndexOf('.')
        return if (dot > 0) "${name.substring(0, dot)}_$index${name.substring(dot)}" else "${name}_$index"
    }

    private fun mimeTypeFor(name: String): String =
        when (name.substringAfterLast('.', "").lowercase(Locale.ROOT)) {
            "mp3" -> "audio/mpeg"
            "m4a" -> "audio/mp4"
            "wav" -> "audio/wav"
            "aac" -> "audio/aac"
            "ogg" -> "audio/ogg"
            "flac" -> "audio/flac"
            "opus" -> "audio/opus"
            "mp4" -> "video/mp4"
            "mkv" -> "video/x-matroska"
            "mov" -> "video/quicktime"
            "webm" -> "video/webm"
            "avi" -> "video/x-msvideo"
            "3gp" -> "video/3gpp"
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            else -> "application/octet-stream"
        }
}
