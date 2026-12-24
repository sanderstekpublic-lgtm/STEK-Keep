package com.sanderstek.keep_reconstruction

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

// Android manages the wakeup/network window. This service never runs a
// persistent foreground notification or changes battery optimization settings.
// When Keep has an Activity, reuse its vault owner. A cold job has its own
// temporary engine. Activity startup asks it to yield and waits for its vault
// to close.
class KeepSyncJob : JobService() {
    companion object {
        private const val ID = 0x4b5359
        private const val CHANNEL = "keep/background-sync"
        private var ui: MethodChannel? = null
        private var ready = false
        private var headless = false
        private var cold: MethodChannel? = null
        // The job whose sync runs in the Activity's engine.
        private var hosted: KeepSyncJob? = null
        private val waiting = mutableListOf<MethodChannel.Result>()

        fun attach(context: Context, engine: FlutterEngine): MethodChannel {
            val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            ui = channel
            ready = false
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    // The owner opening Keep outranks a cold job. Ask it to
                    // yield: Dart interrupts its sync, keeping the witness and
                    // pending edits, closes its vault and sends complete. The
                    // job stays ours, so finish() asks Android to retry it.
                    "awaitIdle" -> if (headless) {
                        waiting.add(result)
                        cold?.invokeMethod("stop", null)
                    } else {
                        result.success(null)
                    }
                    "ready" -> { if (ui === channel) ready = true; result.success(null) }
                    "notReady" -> { if (ui === channel) ready = false; result.success(null) }
                    "schedule" -> result.success(schedule(context, call.arguments == true))
                    else -> result.notImplemented()
                }
            }
            return channel
        }

        fun detach(channel: MethodChannel?) {
            if (ui === channel) {
                ui = null
                ready = false
                // An engine that is destroyed never answers "run". Without this
                // the job would hold its wakeup until Android's time limit.
                hosted?.finish(false)
            }
            channel?.setMethodCallHandler(null)
        }

        private fun schedule(context: Context, enabled: Boolean): Boolean {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            if (!enabled) {
                scheduler.cancel(ID)
                return true
            }
            if (scheduler.getPendingJob(ID) != null) return true
            return scheduler.schedule(
                JobInfo.Builder(ID, ComponentName(context, KeepSyncJob::class.java))
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .apply { if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) setRequiresBatteryNotLow(true) }
                    .setPeriodic(JobInfo.getMinPeriodMillis(), JobInfo.getMinFlexMillis())
                    .setPersisted(true)
                    .build()
            ) == JobScheduler.RESULT_SUCCESS
        }
    }

    private var parameters: JobParameters? = null
    private var engine: FlutterEngine? = null
    private var stopped = false
    private var runningChannel: MethodChannel? = null

    override fun onStartJob(params: JobParameters): Boolean {
        // A stopped job's cold engine can still be closing the vault.
        if (parameters != null || headless) return false
        val activity = ui
        if (activity != null && !ready) return false // Opening the app will pull immediately.
        parameters = params
        stopped = false
        if (activity != null) {
            runningChannel = activity
            hosted = this
            activity.invokeMethod("run", null, object : MethodChannel.Result {
                override fun success(result: Any?) {
                    val data = result as? Map<*, *>
                    finish(data?.get("success") == true, (data?.get("changes") as? Number)?.toInt() ?: 0)
                }
                override fun error(code: String, message: String?, details: Any?) = finish(false)
                override fun notImplemented() = finish(false)
            })
        } else {
            headless = true
            try {
                val worker = FlutterEngine(applicationContext)
                engine = worker
                val channel = MethodChannel(worker.dartExecutor.binaryMessenger, CHANNEL)
                runningChannel = channel
                cold = channel
                channel.setMethodCallHandler { call, result ->
                        if (call.method != "complete") {
                            result.notImplemented()
                        } else {
                            val paired = call.argument<Boolean>("paired") != false
                            val success = call.argument<Boolean>("success") == true
                            val changes = call.argument<Int>("changes") ?: 0
                            result.success(null)
                            if (!paired) schedule(applicationContext, false)
                            // Let the channel respond before destroying its engine.
                            android.os.Handler(mainLooper).post { finish(success, changes) }
                        }
                    }
                val loader = FlutterInjector.instance().flutterLoader()
                worker.dartExecutor.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "keepBackgroundSync")
                )
            } catch (_: Exception) {
                android.os.Handler(mainLooper).post { finish(false) }
            }
        }
        return true
    }

    private fun finish(success: Boolean, changes: Int = 0) {
        val params = parameters ?: return
        parameters = null
        if (hosted === this) hosted = null
        Log.i("KeepSync", "Scheduled sync ${if (success) "completed" else "deferred"}; applied=${changes}; cold=${engine != null}")
        engine?.destroy()
        engine = null
        runningChannel = null
        if (headless) {
            headless = false
            cold = null
            val callbacks = waiting.toList()
            waiting.clear()
            callbacks.forEach { it.success(null) }
        }
        // onStopJob already returned the scheduler's retry decision. Dart can
        // still finish releasing its vault afterward, so only a job that
        // retained its scheduler ownership sends jobFinished.
        if (!stopped) jobFinished(params, !success)
    }

    override fun onStopJob(params: JobParameters): Boolean {
        // Stop network work when Android withdraws the job. A cold engine
        // still releases its vault normally before Activity startup proceeds.
        stopped = true
        runningChannel?.invokeMethod("stop", null)
        return true
    }
}
