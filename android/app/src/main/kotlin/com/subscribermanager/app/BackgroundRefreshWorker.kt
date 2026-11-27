package com.subscribermanager.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.work.Worker
import androidx.work.WorkerParameters
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.FlutterInjector
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/// تحديث خلفي: يشغّل Dart (backgroundMain) بمحرك Flutter بدون واجهة،
/// يفحص عطل الفاتات ويرسل الإشعارات، ثم ينتهي (بحد أقصى 40 ثانية).
class BackgroundRefreshWorker(
    private val context: Context,
    params: WorkerParameters
) : Worker(context, params) {

    override fun doWork(): Result {
        val latch = CountDownLatch(1)
        var engine: FlutterEngine? = null
        val main = Handler(Looper.getMainLooper())
        main.post {
            try {
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(context)
                loader.ensureInitializationComplete(context, null)
                val e = FlutterEngine(context)
                engine = e
                MethodChannel(e.dartExecutor.binaryMessenger, "com.subscribermanager.app/bg")
                    .setMethodCallHandler { call, result ->
                        if (call.method == "done") latch.countDown()
                        result.success(null)
                    }
                e.dartExecutor.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint(
                        loader.findAppBundlePath(),
                        "package:wakeel_app/main.dart",
                        "backgroundMain"
                    )
                )
            } catch (t: Throwable) {
                latch.countDown()
            }
        }
        latch.await(40, TimeUnit.SECONDS)
        main.post { engine?.destroy() }
        return Result.success()
    }
}
