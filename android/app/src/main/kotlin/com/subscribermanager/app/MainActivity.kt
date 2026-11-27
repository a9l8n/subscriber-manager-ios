package com.subscribermanager.app

import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import io.flutter.embedding.android.FlutterFragmentActivity
import java.util.concurrent.TimeUnit

// FlutterFragmentActivity مطلوب لبصمة/Face ID (local_auth)
class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try { scheduleBackgroundRefresh() } catch (_: Throwable) {}
        try {
            val i = Intent(this, PollService::class.java)
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
        } catch (_: Throwable) {}
    }

    private fun scheduleBackgroundRefresh() {
        val request = PeriodicWorkRequestBuilder<BackgroundRefreshWorker>(15, TimeUnit.MINUTES)
            .setConstraints(
                Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
            )
            .build()
        WorkManager.getInstance(applicationContext).enqueueUniquePeriodicWork(
            "wakeel_background_refresh",
            ExistingPeriodicWorkPolicy.KEEP,
            request
        )
    }
}
