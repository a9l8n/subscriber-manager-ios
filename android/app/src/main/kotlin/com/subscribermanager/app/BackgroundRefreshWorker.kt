package com.subscribermanager.app

import android.content.Context
import androidx.work.Worker
import androidx.work.WorkerParameters

/// تحديث خلفي دوري (كل 15 دقيقة) عبر WorkManager — احتياطي إذا توقفت الخدمة.
class BackgroundRefreshWorker(
    private val context: Context,
    params: WorkerParameters
) : Worker(context, params) {
    override fun doWork(): Result {
        BgRunner.run(context)
        return Result.success()
    }
}
