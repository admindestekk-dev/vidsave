package dev.admindestekk.vidsave

import android.content.Context
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

object ReviewDownloadCounter {
    private const val CHANNEL = "vidsave/review_download_counter"
    private const val PREFERENCES = "review_download_counter"
    private const val COUNT = "pending_downloads"
    private const val THRESHOLD = 3
    private var foregroundChannel: MethodChannel? = null

    fun register(context: Context, engine: FlutterEngine, foreground: Boolean = false) {
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        if (foreground) foregroundChannel = channel
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "recordSuccess" -> {
                        val count = updateCount(context) { it + 1 }
                        result.success(count)
                        if (count >= THRESHOLD) {
                            try {
                                foregroundChannel?.invokeMethod("reviewEligible", null)
                            } catch (error: Exception) {
                                Log.w("VidSaveReview", "Could not notify foreground engine", error)
                            }
                        }
                    }
                    "getCount" -> result.success(getCount(context))
                    "claim" -> result.success(claim(context))
                    "restore" -> {
                        val count = requireNotNull(call.argument<Int>("count"))
                        require(count >= THRESHOLD) { "Invalid review count" }
                        result.success(updateCount(context) { it + count })
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("review_counter_failed", error.message, null)
            }
        }
    }

    @Synchronized
    private fun getCount(context: Context): Int =
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getInt(COUNT, 0)

    @Synchronized
    private fun updateCount(context: Context, update: (Int) -> Int): Int {
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        val next = update(preferences.getInt(COUNT, 0))
        check(preferences.edit().putInt(COUNT, next).commit()) {
            "Could not persist review download count"
        }
        return next
    }

    @Synchronized
    private fun claim(context: Context): Int {
        val count = getCount(context)
        if (count < THRESHOLD) return 0
        updateCount(context) { 0 }
        return count
    }
}
