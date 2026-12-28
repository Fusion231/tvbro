package com.gchofficial.iptvs

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder
import android.os.PowerManager
import io.flutter.plugin.common.MethodChannel

/** Protects the Flutter queue only while it owns a running transfer. */
class VodDownloadService : Service() {
    companion object {
        private const val CHANNEL_ID = "tvbro_vod_downloads"
        private const val NOTIFICATION_ID = 8403
        internal const val OPEN_DOWNLOADS = "com.gchofficial.iptvs.OPEN_DOWNLOADS"
        private const val PAUSE_PREFIX = "com.gchofficial.iptvs.PAUSE_DOWNLOAD."
        internal var running: VodDownloadService? = null
            private set
        internal var onPauseDownload: ((String) -> Unit)? = null
        private var pendingStart: MethodChannel.Result? = null
        internal var onBackgroundTimeout: (() -> Unit)? = null

        fun start(context: Context, polish: Boolean, result: MethodChannel.Result) {
            if (pendingStart != null) {
                result.error("start_pending", "Download service is starting.", null)
                return
            }
            pendingStart = result
            val intent = Intent(context, VodDownloadService::class.java).putExtra("polish", polish)
            try {
                checkNotNull(context.startForegroundService(intent))
            } catch (_: RuntimeException) {
                pendingStart = null
                result.error("start_failed", "Download service unavailable.", null)
            }
        }

        fun stop(context: Context) {
            pendingStart?.error("cancelled", "Download cancelled.", null)
            pendingStart = null
            context.stopService(Intent(context, VodDownloadService::class.java))
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var polish = false

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        if (action != null && action.startsWith(PAUSE_PREFIX)) {
            if (running == this) {
                onPauseDownload?.invoke(action.removePrefix(PAUSE_PREFIX))
            } else {
                stopSelf(startId)
            }
            return START_NOT_STICKY
        }
        val result = pendingStart
        pendingStart = null
        try {
            polish = intent?.getBooleanExtra("polish", false) == true
            startForeground(NOTIFICATION_ID, notification())
            if (result == null) {
                stopSelf(startId)
                return START_NOT_STICKY
            }
            if (wakeLock == null) {
                val power = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "TVBro:VodDownload")
                wakeLock?.acquire()
            }
            running = this
            result.success(null)
        } catch (_: RuntimeException) {
            stopSelf(startId)
            result?.error("start_failed", "Download service unavailable.", null)
        }
        return START_NOT_STICKY
    }

    internal fun update(progress: Map<*, *>) {
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(progress))
    }

    private fun notification(progress: Map<*, *>? = null): Notification {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (progress == null) manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                if (polish) "Pobrane" else "Downloads",
                NotificationManager.IMPORTANCE_LOW,
            ),
        )
        val open = PendingIntent.getActivity(
            this, NOTIFICATION_ID,
            Intent(this, MainActivity::class.java).setAction(OPEN_DOWNLOADS)
                .addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val percent = progress?.get("percent") as? Int
        val amount = progress?.get("amount") as? String
        val status = if (polish) "Pobieranie" else "Downloading"
        val builder = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(progress?.get("title") as? String ?: getString(R.string.app_name))
            .setContentText(listOfNotNull(status, amount, percent?.let { "$it%" }).joinToString("  ·  "))
            .setSubText(progress?.get("estimate") as? String)
            .setProgress(100, percent ?: 0, percent == null)
            .setContentIntent(open)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setShowWhen(false)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
        val id = progress?.get("id") as? String
        if (id != null) {
            // Distinct intents keep a delayed tap from pausing the next file.
            val pause = PendingIntent.getService(
                this, NOTIFICATION_ID,
                Intent(this, VodDownloadService::class.java).setAction(PAUSE_PREFIX + id),
                PendingIntent.FLAG_IMMUTABLE,
            )
            builder.addAction(Notification.Action.Builder(null, if (polish) "Wstrzymaj" else "Pause", pause).build())
            builder.addAction(Notification.Action.Builder(null, if (polish) "Pokaż pobrane" else "Show downloads", open).build())
        }
        return builder.build()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
        onBackgroundTimeout?.invoke()
    }

    override fun onDestroy() {
        if (running == this) running = null
        wakeLock?.takeIf { it.isHeld }?.release()
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
