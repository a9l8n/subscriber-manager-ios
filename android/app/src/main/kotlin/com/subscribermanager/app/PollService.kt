package com.subscribermanager.app

import android.app.AlarmManager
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
import android.os.SystemClock

/// خدمة بالمقدمة: تفحص كل 5 دقائق (إشعار ثابت صغير مطلوب من أندرويد).
class PollService : Service() {
    @Volatile private var running = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= 26) {
                nm.createNotificationChannel(
                    NotificationChannel("wakeel_poll", "المتابعة في الخلفية",
                        NotificationManager.IMPORTANCE_MIN)
                )
            }
            val b = if (Build.VERSION.SDK_INT >= 26)
                Notification.Builder(this, "wakeel_poll")
            else Notification.Builder(this)
            val n = b.setContentTitle("إدارة المشتركين")
                .setContentText("المتابعة في الخلفية مفعّلة")
                .setSmallIcon(R.mipmap.ic_launcher)
                .setOngoing(true)
                .build()
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(7001, n, 0x40000000) // SPECIAL_USE
            } else {
                startForeground(7001, n)
            }
        } catch (_: Throwable) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (!running) {
            running = true
            Thread {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                val wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "wakeel:poll")
                try {
                    wl.acquire(60_000L)
                    BgRunner.run(applicationContext)
                } catch (_: Throwable) {
                } finally {
                    try { if (wl.isHeld) wl.release() } catch (_: Throwable) {}
                    running = false
                    scheduleNext()
                }
            }.start()
        }
        return START_STICKY
    }

    private fun scheduleNext() {
        try {
            val am = getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pi = PendingIntent.getService(
                this, 1, Intent(this, PollService::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            am.setAndAllowWhileIdle(
                AlarmManager.ELAPSED_REALTIME_WAKEUP,
                SystemClock.elapsedRealtime() + 5 * 60 * 1000L, pi
            )
        } catch (_: Throwable) {}
    }
}
