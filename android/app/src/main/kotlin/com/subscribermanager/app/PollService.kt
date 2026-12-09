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

    /// العقد: بعد startForegroundService يجب استدعاء startForeground بسرعة وقبل أي عمل آخر، وإلا يقتل النظام
    /// العملية بـ ForegroundServiceDidNotStartInTimeException. لذلك نبني إشعاراً خفيفاً ونستدعيه أولاً،
    /// وكل العمل الثقيل في خيط منفصل. إن رفض النظام الدخول للمقدمة (مثلاً بدء من الخلفية على API 31+)
    /// لا نترك الخدمة معلّقة ولا نخفي الفشل: ننفذ الفحص كعمل خلفي قصير بقفل تنبيه ثم نوقف الخدمة.
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val inForeground = enterForeground()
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
                    if (!inForeground) {
                        try { stopSelf(startId) } catch (_: Throwable) {}
                    }
                }
            }.start()
        }
        return if (inForeground) START_STICKY else START_NOT_STICKY
    }

    /// يبني الإشعار ويستدعي startForeground؛ يعيد true عند النجاح.
    /// يحاول أولاً بنوع SPECIAL_USE (API 34+) ثم بدون نوع؛ لا يرمي استثناءً أبداً.
    private fun enterForeground(): Boolean {
        val n: Notification = try {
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
            b.setContentTitle("إدارة المشتركين")
                .setContentText("المتابعة في الخلفية مفعّلة")
                .setSmallIcon(R.mipmap.ic_launcher)
                .setOngoing(true)
                .build()
        } catch (_: Throwable) {
            // أبسط إشعار ممكن حتى لا نفوّت مهلة startForeground
            @Suppress("DEPRECATION")
            Notification.Builder(this).setSmallIcon(R.mipmap.ic_launcher).build()
        }
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(7001, n, 0x40000000) // SPECIAL_USE
            } else {
                startForeground(7001, n)
            }
            return true
        } catch (_: Throwable) {
        }
        try {
            startForeground(7001, n)
            return true
        } catch (_: Throwable) {
            return false
        }
    }

    private fun scheduleNext() {
        try {
            val am = getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val svc = Intent(this, PollService::class.java)
            val pi = if (Build.VERSION.SDK_INT >= 26)
                PendingIntent.getForegroundService(this, 1, svc, flags)
            else PendingIntent.getService(this, 1, svc, flags)
            am.setAndAllowWhileIdle(
                AlarmManager.ELAPSED_REALTIME_WAKEUP,
                SystemClock.elapsedRealtime() + 5 * 60 * 1000L, pi
            )
        } catch (_: Throwable) {}
    }
}
