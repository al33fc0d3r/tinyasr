package dev.measure.measure_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat

class ProcessingForegroundService : Service() {
    companion object {
        const val CHANNEL_RUNNING = "measure_app_running"
        const val CHANNEL_DONE = "measure_app_done"
        const val NOTIF_ID_RUNNING = 1001
        const val NOTIF_ID_DONE = 1002

        const val ACTION_START = "dev.measure.app.action.START"
        const val ACTION_UPDATE = "dev.measure.app.action.UPDATE"
        const val ACTION_STOP = "dev.measure.app.action.STOP"

        const val EXTRA_MODE = "mode" // "record" or "process"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"

        fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                if (nm.getNotificationChannel(CHANNEL_RUNNING) == null) {
                    val running = NotificationChannel(
                        CHANNEL_RUNNING,
                        "Active Recording & Processing",
                        NotificationManager.IMPORTANCE_LOW
                    ).apply {
                        description = "Keeps recording and transcription alive while the screen is off."
                    }
                    nm.createNotificationChannel(running)
                }
                if (nm.getNotificationChannel(CHANNEL_DONE) == null) {
                    val done = NotificationChannel(
                        CHANNEL_DONE,
                        "Run Complete",
                        NotificationManager.IMPORTANCE_DEFAULT
                    ).apply {
                        description = "Alerts when meeting processing finishes."
                    }
                    nm.createNotificationChannel(done)
                }
            }
        }

        fun postCompleteNotification(context: Context, title: String, text: String) {
            ensureChannels(context)
            val intent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            val pi = PendingIntent.getActivity(context, 0, intent, pendingFlags)
            val notification = NotificationCompat.Builder(context, CHANNEL_DONE)
                .setSmallIcon(android.R.drawable.ic_btn_speak_now)
                .setContentTitle(title)
                .setContentText(text)
                .setAutoCancel(true)
                .setContentIntent(pi)
                .build()
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIF_ID_DONE, notification)
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannels(this)
        when (intent?.action) {
            ACTION_STOP -> {
                releaseWakeLock()
                ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_UPDATE -> {
                val title = intent.getStringExtra(EXTRA_TITLE) ?: "ASR Measure"
                val text = intent.getStringExtra(EXTRA_TEXT) ?: "Processing..."
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.notify(NOTIF_ID_RUNNING, buildNotification(title, text))
                return START_STICKY
            }
            else -> {
                val mode = intent?.getStringExtra(EXTRA_MODE) ?: "process"
                val title = intent?.getStringExtra(EXTRA_TITLE) ?: "ASR Measure"
                val text = intent?.getStringExtra(EXTRA_TEXT) ?: "Working..."
                acquireWakeLock()
                val notif = buildNotification(title, text)
                val fgsType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    if (mode == "record" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                    } else {
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                    }
                } else {
                    0
                }
                ServiceCompat.startForeground(this, NOTIF_ID_RUNNING, notif, fgsType)
                return START_STICKY
            }
        }
    }

    private fun buildNotification(title: String, text: String): Notification {
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        val pi = PendingIntent.getActivity(this, 0, intent, pendingFlags)
        return NotificationCompat.Builder(this, CHANNEL_RUNNING)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(pi)
            .build()
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "measure_app:pipeline_lock").apply {
            setReferenceCounted(false)
            // 4-hour safety cap so a stuck job cannot hold a wakelock forever.
            acquire(4L * 60L * 60L * 1000L)
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Throwable) {
        }
        wakeLock = null
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }
}
