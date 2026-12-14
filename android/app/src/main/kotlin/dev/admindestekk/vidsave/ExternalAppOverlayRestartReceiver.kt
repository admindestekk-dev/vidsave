package dev.admindestekk.vidsave

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log

class ExternalAppOverlayRestartReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_RESTART =
            "dev.admindestekk.vidsave.action.RESTART_EXTERNAL_APP_OVERLAY"
        private const val TAG = "VidSaveOverlay"
    }

    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != ACTION_RESTART &&
            intent?.action != Intent.ACTION_BOOT_COMPLETED
        ) {
            return
        }

        val preferences = context.getSharedPreferences(
            ClipboardMonitorService.PREFERENCES,
            Context.MODE_PRIVATE,
        )
        val enabled = preferences.getBoolean(ClipboardMonitorService.ENABLED_KEY, false)
        if (!enabled || !ExternalAppOverlayPermissions.canDrawOverlays(context)) return

        val serviceIntent = Intent(context, ClipboardMonitorService::class.java)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(serviceIntent)
            } else {
                context.startService(serviceIntent)
            }
        } catch (error: Exception) {
            Log.w(TAG, "User-enabled overlay service could not be restored", error)
        }
    }
}
