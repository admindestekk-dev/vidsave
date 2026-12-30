package dev.admindestekk.vidsave

import android.Manifest
import android.content.ContentUris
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

    fun prepareRingtone(
        context: Context,
        sourcePath: String,
        requestedName: String,
        onComplete: (Uri?, String?) -> Unit,
    ) {
        val appContext = context.applicationContext
        executor.execute {
            try {
                val source = File(sourcePath)
                require(source.isFile) { "İndirilen MP3 dosyası bulunamadı." }
                val name = requestedName.substringAfterLast('/').substringAfterLast('\\')
                    .takeIf { it.isNotBlank() } ?: source.name
                require(name.substringAfterLast('.', "").equals("mp3", ignoreCase = true)) {
                    "Zil sesi olarak yalnızca MP3 dosyaları kullanılabilir."
                }

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val uri = prepareRingtoneWithMediaStore(appContext, source, name)
                    mainHandler.post { onComplete(uri, null) }
                } else {
                    prepareLegacyRingtone(appContext, source, name, onComplete)
                }
            } catch (error: Exception) {
                Log.e("VidSaveMediaExport", "Zil sesi hazırlanamadı", error)
                mainHandler.post {
                    onComplete(null, error.localizedMessage ?: "Zil sesi hazırlanamadı.")
                }
            }
        }
    }

    fun export(
        context: Context,
        sourcePath: String?,
        requestedName: String?,
        result: MethodChannel.Result,
        mediaType: String? = null,
    ) {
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
                require(source.length() > 0) { "İndirilen medya dosyası boş (0 bayt)." }

                // URL parametrelerini (? ve #) temizle, dosya adını ayıkla
                val rawRequested = requestedName?.substringBefore('?')?.substringBefore('#')?.trim()
                var name = rawRequested?.substringAfterLast('/')?.substringAfterLast('\\')
                    ?.takeIf { it.isNotBlank() } ?: source.name

                // Dosya adında uzantı yoksa kaynak dosyadan veya türetilen formattan tamamla
                if (!name.contains('.')) {
                    val sourceExt = source.name.substringAfterLast('.', "").takeIf { it.isNotBlank() }
                    name = if (sourceExt != null) "$name.$sourceExt" else "$name.mp4"
                }

                val mimeType = mimeTypeFor(name, mediaType)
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

    fun exportStatus(
        context: Context,
        sourceUri: String,
        requestedName: String,
        mimeType: String,
        result: MethodChannel.Result,
    ) {
        val appContext = context.applicationContext
        executor.execute {
            try {
                val uri = Uri.parse(sourceUri)
                require(uri.scheme == "content") { "Durum dosyası URI biçimi geçersiz." }
                val name = requestedName.substringAfterLast('/').substringAfterLast('\\')
                    .takeIf { it.isNotBlank() } ?: "status"
                val resolvedMimeType = if (name.endsWith(".mp4", ignoreCase = true)) {
                    "video/mp4"
                } else {
                    mimeType
                }
                require(resolvedMimeType.startsWith("image/") || resolvedMimeType.startsWith("video/")) {
                    "Yalnızca resim ve video dosyaları galeriye kaydedilebilir."
                }
                val location = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    exportStatusWithMediaStore(appContext, uri, name, resolvedMimeType)
                } else {
                    exportStatusLegacy(appContext, uri, name, resolvedMimeType)
                }
                mainHandler.post { result.success(location) }
            } catch (error: Exception) {
                Log.e("VidSaveMediaExport", "Durum galeriye kaydedilemedi", error)
                mainHandler.post {
                    result.error(
                        "status_export_failed",
                        error.localizedMessage ?: "Durum galeriye kaydedilemedi.",
                        null,
                    )
                }
            }
        }
    }

    private fun prepareRingtoneWithMediaStore(
        context: Context,
        source: File,
        name: String,
    ): Uri {
        val resolver = context.contentResolver
        val collection = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val relativePath = "${Environment.DIRECTORY_RINGTONES}/VidSave/"
        val existing = resolver.query(
            collection,
            arrayOf(MediaStore.MediaColumns._ID),
            "${MediaStore.MediaColumns.DISPLAY_NAME}=? AND ${MediaStore.MediaColumns.RELATIVE_PATH}=?",
            arrayOf(name, relativePath),
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                ContentUris.withAppendedId(collection, cursor.getLong(0))
            } else {
                null
            }
        }
        if (existing != null) {
            val ringtoneFlag = ContentValues().apply {
                put(MediaStore.Audio.Media.IS_RINGTONE, 1)
            }
            check(resolver.update(existing, ringtoneFlag, null, null) == 1) {
                "MP3 zil sesi olarak işaretlenemedi."
            }
            return existing
        }

        val values = ContentValues().apply {
            put(
                MediaStore.MediaColumns.DISPLAY_NAME,
                uniqueMediaStoreName(context, collection, name, relativePath),
            )
            put(MediaStore.MediaColumns.MIME_TYPE, "audio/mpeg")
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
            put(MediaStore.Audio.Media.IS_RINGTONE, 1)
        }
        val uri = resolver.insert(collection, values)
            ?: throw IllegalStateException("Android zil sesi kaydı oluşturulamadı.")
        try {
            val output = resolver.openOutputStream(uri)
                ?: throw IllegalStateException("Android zil sesi dosyası açılamadı.")
            val copiedBytes = output.use { stream ->
                source.inputStream().use { it.copyTo(stream) }
            }
            check(copiedBytes > 0 && copiedBytes == source.length()) {
                "Galeriye yazılan medya dosyası boş veya eksik (0 bayt)."
            }
            val published = ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
                put(MediaStore.Audio.Media.IS_RINGTONE, 1)
            }
            check(resolver.update(uri, published, null, null) == 1) {
                "Android zil sesi kaydı yayınlanamadı."
            }
            return uri
        } catch (error: Exception) {
            try {
                resolver.delete(uri, null, null)
            } catch (cleanupError: Exception) {
                Log.e("VidSaveMediaExport", "Zil sesi kaydı temizlenemedi", cleanupError)
            }
            throw error
        }
    }

    @Suppress("DEPRECATION")
    private fun prepareLegacyRingtone(
        context: Context,
        source: File,
        name: String,
        onComplete: (Uri?, String?) -> Unit,
    ) {
        val directory = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_RINGTONES),
            "VidSave",
        )
        check(directory.isDirectory || directory.mkdirs()) {
            "Zil sesi klasörü oluşturulamadı."
        }
        var destination = File(directory, name)
        var index = 1
        while (destination.exists()) {
            destination = File(directory, numberedName(name, index++))
        }
        source.inputStream().use { input ->
            destination.outputStream().use { output -> input.copyTo(output) }
        }
        MediaScannerConnection.scanFile(
            context,
            arrayOf(destination.absolutePath),
            arrayOf("audio/mpeg"),
        ) { _, uri ->
            if (uri == null) {
                destination.delete()
                onComplete(null, "MP3 dosyası zil sesi listesine eklenemedi.")
                return@scanFile
            }
            try {
                val ringtoneFlag = ContentValues().apply {
                    put(MediaStore.Audio.Media.IS_RINGTONE, 1)
                }
                if (context.contentResolver.update(uri, ringtoneFlag, null, null) != 1) {
                    destination.delete()
                    onComplete(null, "MP3 dosyası zil sesi olarak işaretlenemedi.")
                } else {
                    onComplete(uri, null)
                }
            } catch (error: Exception) {
                destination.delete()
                onComplete(
                    null,
                    error.localizedMessage ?: "MP3 dosyası zil sesi olarak işaretlenemedi.",
                )
            }
        }
    }

    private fun isVideo(name: String, mimeType: String): Boolean {
        val ext = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
        return ext in listOf("mp4", "mkv", "mov", "webm", "avi", "3gp", "flv", "m4v", "ts") ||
                mimeType.startsWith("video/")
    }

    private fun isMusicAudio(name: String, mimeType: String): Boolean {
        val ext = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
        return ext in listOf("mp3", "m4a", "aac", "ogg", "wav", "flac", "opus", "weba", "wma") ||
                mimeType.startsWith("audio/")
    }

    private fun isImage(name: String, mimeType: String): Boolean {
        val ext = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
        return ext in listOf("jpg", "jpeg", "png", "webp", "gif", "bmp") ||
                mimeType.startsWith("image/")
    }

    private fun directoryFor(name: String, mimeType: String): String = when {
        isVideo(name, mimeType) -> "${Environment.DIRECTORY_MOVIES}/VidSave"
        isMusicAudio(name, mimeType) -> "${Environment.DIRECTORY_MUSIC}/VidSave"
        isImage(name, mimeType) -> "${Environment.DIRECTORY_PICTURES}/VidSave"
        else -> "${Environment.DIRECTORY_MOVIES}/VidSave"
    }

    private fun exportWithMediaStore(context: Context, source: File, name: String, mimeType: String): String {
        val resolver = context.contentResolver
        val collection = when {
            isVideo(name, mimeType) -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            isMusicAudio(name, mimeType) -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            isImage(name, mimeType) -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            else -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        }
        val relativePath = "${directoryFor(name, mimeType)}/"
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

    private fun exportStatusWithMediaStore(
        context: Context,
        sourceUri: Uri,
        name: String,
        mimeType: String,
    ): String {
        val resolver = context.contentResolver
        val isImage = mimeType.startsWith("image/")
        val collection = if (isImage) {
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        } else {
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        }
        val relativePath = if (isImage) {
            "${Environment.DIRECTORY_PICTURES}/VidSave/"
        } else {
            "${Environment.DIRECTORY_MOVIES}/VidSave/"
        }
        val values = ContentValues().apply {
            put(
                MediaStore.MediaColumns.DISPLAY_NAME,
                uniqueMediaStoreName(context, collection, name, relativePath),
            )
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val destination = resolver.insert(collection, values)
            ?: throw IllegalStateException("Android galeri kaydı oluşturulamadı.")
        try {
            val input = resolver.openInputStream(sourceUri)
                ?: throw IllegalStateException("Kaynak durum dosyası açılamadı.")
            val output = resolver.openOutputStream(destination)
                ?: throw IllegalStateException("Galeri hedef dosyası açılamadı.")
            input.use { source -> output.use { source.copyTo(it) } }
            val published = ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
            }
            check(resolver.update(destination, published, null, null) == 1) {
                "Galeri kaydı yayınlanamadı."
            }
            return destination.toString()
        } catch (error: Exception) {
            try {
                resolver.delete(destination, null, null)
            } catch (cleanupError: Exception) {
                Log.e("VidSaveMediaExport", "Tamamlanmamış galeri kaydı temizlenemedi", cleanupError)
            }
            throw error
        }
    }

    @Suppress("DEPRECATION")
    private fun exportStatusLegacy(
        context: Context,
        sourceUri: Uri,
        name: String,
        mimeType: String,
    ): String {
        val directoryType = if (mimeType.startsWith("image/")) {
            Environment.DIRECTORY_PICTURES
        } else {
            Environment.DIRECTORY_MOVIES
        }
        val directory = File(
            Environment.getExternalStoragePublicDirectory(directoryType),
            "VidSave",
        )
        check(directory.isDirectory || directory.mkdirs()) {
            "Galeri klasörü oluşturulamadı."
        }
        var destination = File(directory, name)
        var index = 1
        while (destination.exists()) {
            destination = File(directory, numberedName(name, index++))
        }
        try {
            val input = context.contentResolver.openInputStream(sourceUri)
                ?: throw IllegalStateException("Kaynak durum dosyası açılamadı.")
            input.use { source -> destination.outputStream().use { source.copyTo(it) } }
        } catch (error: Exception) {
            if (destination.exists() && !destination.delete()) {
                Log.e("VidSaveMediaExport", "Tamamlanmamış galeri dosyası silinemedi: $destination")
            }
            throw error
        }
        MediaScannerConnection.scanFile(
            context,
            arrayOf(destination.absolutePath),
            arrayOf(mimeType),
            null,
        )
        return destination.absolutePath
    }

    @Suppress("DEPRECATION")
    private fun exportLegacy(context: Context, source: File, name: String, mimeType: String): String {
        val relativePath = directoryFor(name, mimeType)
        val directory = File(
            Environment.getExternalStoragePublicDirectory(relativePath.substringBefore('/')),
            relativePath.substringAfter('/'),
        )
        check(directory.isDirectory || directory.mkdirs()) { "Ortak medya klasörü oluşturulamadı." }
        var destination = File(directory, name)
        var index = 1
        while (destination.exists()) destination = File(directory, numberedName(name, index++))
        try {
            val copiedBytes = source.inputStream().use { input ->
                destination.outputStream().use { input.copyTo(it) }
            }
            check(copiedBytes > 0 && destination.length() == copiedBytes) {
                "Galeriye yazılan medya dosyası boş veya eksik (0 bayt)."
            }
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

    private fun isMp4(name: String): Boolean =
        name.substringAfterLast('.', "").equals("mp4", ignoreCase = true)

    private fun isMusicAudio(name: String): Boolean =
        when (name.substringAfterLast('.', "").lowercase(Locale.ROOT)) {
            "mp3", "m4a", "aac", "ogg" -> true
            else -> false
        }

    private fun mimeTypeFor(name: String, mediaType: String?): String {
        val extension = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
        val isAudioExtension = extension in setOf("mp3", "m4a", "aac", "ogg")
        val inferredMimeType = when (extension) {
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
            else -> null
        }
        val isVideoExport = mediaType.equals("video", ignoreCase = true)
        if (isVideoExport &&
            !isAudioExtension &&
            (inferredMimeType == null || inferredMimeType == "application/octet-stream")
        ) {
            return "video/mp4"
        }
        return inferredMimeType ?: "video/mp4"
    }
}
