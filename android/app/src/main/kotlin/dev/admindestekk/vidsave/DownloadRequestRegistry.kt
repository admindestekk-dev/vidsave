package dev.admindestekk.vidsave

import android.content.Context
import android.net.Uri
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.URI
import java.net.URISyntaxException
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID

object DownloadRequestRegistry {
    const val CHANNEL = "vidsave/download_deduplication"
    private const val PREFERENCES = "download_request_deduplication"
    private const val STARTED_PREFIX = "started:"
    private const val COOLDOWN_MILLIS = 10_000L
    private val activeKeys = mutableSetOf<String>()
    private val activeQueueTokens = mutableMapOf<String, String>()
    private val queuedTokens = mutableMapOf<String, String>()

    @Synchronized
    fun enqueue(context: Context, url: String, type: String): Pair<String, String>? {
        val key = requestKey(url, type)
        pruneExpiredStarts(context, System.currentTimeMillis())
        if (activeKeys.contains(key) || queuedTokens.containsKey(key) ||
            isWithinCooldown(context, key, System.currentTimeMillis())
        ) {
            return null
        }

        val token = UUID.randomUUID().toString()
        queuedTokens[key] = token
        return key to token
    }

    @Synchronized
    fun releaseQueued(key: String, token: String) {
        if (queuedTokens[key] == token) queuedTokens.remove(key)
        if (activeQueueTokens[key] == token) {
            activeQueueTokens.remove(key)
            activeKeys.remove(key)
        }
    }

    @Synchronized
    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        val key = call.argument<String>("key")
        if (key.isNullOrBlank() || !key.matches(Regex("[a-f0-9]{64}"))) {
            result.error("invalid_key", "İndirme isteği anahtarı geçersiz.", null)
            return
        }

        when (call.method) {
            "tryAcquire" -> {
                val token = call.argument<String>("queueToken")
                val now = System.currentTimeMillis()
                pruneExpiredStarts(context, now)
                val queuedToken = queuedTokens[key]
                if (activeKeys.contains(key) ||
                    (queuedToken != null && queuedToken != token) ||
                    (queuedToken == null && token != null) ||
                    (queuedToken == null && isWithinCooldown(context, key, now))
                ) {
                    result.success(false)
                    return
                }

                if (queuedToken != null) queuedTokens.remove(key)
                activeKeys.add(key)
                if (token != null) activeQueueTokens[key] = token
                context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
                    .edit()
                    .putLong(STARTED_PREFIX + key, now)
                    .apply()
                result.success(true)
            }
            "release" -> {
                activeKeys.remove(key)
                activeQueueTokens.remove(key)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun isWithinCooldown(context: Context, key: String, now: Long): Boolean {
        val lastStartedAt = context
            .getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            .getLong(STARTED_PREFIX + key, 0L)
        return now - lastStartedAt < COOLDOWN_MILLIS
    }

    private fun pruneExpiredStarts(context: Context, now: Long) {
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        val expiredKeys = preferences.all.mapNotNull { (key, value) ->
            val startedAt = value as? Long
            if (key.startsWith(STARTED_PREFIX) && startedAt != null &&
                now - startedAt >= COOLDOWN_MILLIS
            ) {
                key
            } else {
                null
            }
        }
        if (expiredKeys.isNotEmpty()) {
            preferences.edit().apply {
                expiredKeys.forEach { remove(it) }
            }.apply()
        }
    }

    private fun requestKey(url: String, type: String): String {
        val trimmedUrl = url.trim()
        val uri = Uri.parse(trimmedUrl)
        val javaUri = try {
            URI(trimmedUrl)
        } catch (_: URISyntaxException) {
            null
        }
        val host = javaUri?.host
        val canonicalUrl = if (!host.isNullOrEmpty()) {
            val authority = buildString {
                javaUri.rawUserInfo?.let { append(it).append('@') }
                append(host.lowercase(Locale.ROOT))
                if (javaUri.port != -1) append(':').append(javaUri.port)
            }
            uri.buildUpon()
                .scheme(javaUri.scheme?.lowercase(Locale.ROOT))
                .encodedAuthority(authority)
                .fragment(null)
                .build()
                .toString()
        } else {
            trimmedUrl
        }
        val normalizedType = when (type.trim().lowercase(Locale.ROOT)) {
            "mp3", "audio" -> "audio"
            "photo", "image", "picture" -> "photo"
            else -> "video"
        }
        val digest = MessageDigest.getInstance("SHA-256")
            .digest("$canonicalUrl\u0000$normalizedType".toByteArray(StandardCharsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }
}
