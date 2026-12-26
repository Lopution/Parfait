package io.github.lopution.parfait

import android.content.Context
import android.os.Build
import android.os.PerformanceHintManager
import android.os.Process
import android.util.Log
import androidx.annotation.RequiresApi
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToLong

/** Thin wrapper over [PerformanceHintManager.Session]; faked in JVM tests. */
internal interface PerformanceHintSession {
    fun reportActualWorkDuration(actualDurationNanos: Long)

    fun updateTargetWorkDuration(targetDurationNanos: Long)

    fun close()
}

/** Platform access behind [PerformanceHintChannel]; faked in JVM tests. */
internal interface PerformanceHintBackend {
    val sdkInt: Int
    val uiTid: Int

    fun findRasterTid(): Int?

    fun createSession(tids: IntArray, targetDurationNanos: Long): PerformanceHintSession?

    fun runAsync(task: () -> Unit)
}

internal class PerformanceHintController(
    private val backend: PerformanceHintBackend,
    private val log: (String) -> Unit = ::logInfo,
) {
    private val discoveryInFlight = AtomicBoolean(false)
    private val loggedSessionEvents = mutableSetOf<String>()
    private var discoveryAttempts = 0
    private var resumed = false
    private var targetDurationNanos = DEFAULT_TARGET_DURATION_NS
    private var session: PerformanceHintSession? = null
    private var sessionHasRasterTid = false
    private var attemptedTids: IntArray? = null

    @Volatile
    private var rasterTid: Int? = null

    fun startInitialDiscovery() {
        if (backend.sdkInt < Build.VERSION_CODES.S) return
        scheduleDiscoveryIfNeeded(maxAttempts = 1)
    }

    fun onResume() {
        resumed = true
    }

    fun onPause() {
        resumed = false
        closeSession()
        attemptedTids = null
    }

    fun onDestroy() {
        resumed = false
        closeSession()
        attemptedTids = null
    }

    fun updateTargetRefreshRate(rateHz: Float) {
        updateTargetWorkDuration(targetDurationNanosForRate(rateHz))
    }

    fun updateTargetWorkDuration(targetNs: Long) {
        if (backend.sdkInt < Build.VERSION_CODES.S || targetNs <= 0L) return
        val clamped = targetNs.coerceAtMost(MAX_WORK_DURATION_NS)
        if (clamped == targetDurationNanos) return
        targetDurationNanos = clamped
        val active = session ?: return
        try {
            active.updateTargetWorkDuration(clamped)
        } catch (_: Throwable) {
            closeSession()
            attemptedTids = null
        }
    }

    fun reportActualWorkDuration(durationNs: Long) {
        if (backend.sdkInt < Build.VERSION_CODES.S || !resumed || durationNs <= 0L) return
        if (rasterTid == null) {
            scheduleDiscoveryIfNeeded(maxAttempts = MAX_DISCOVERY_ATTEMPTS)
        }
        val active = ensureSession() ?: return
        val clamped = durationNs.coerceAtMost(MAX_WORK_DURATION_NS)
        try {
            active.reportActualWorkDuration(clamped)
        } catch (_: Throwable) {
            closeSession()
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "reportActualWorkDuration" -> {
                val durationNs = (call.arguments as? Number)?.toLong()
                if (durationNs == null || durationNs <= 0L) {
                    result.error(
                        "${PREFIX}invalid_argument",
                        "durationNs must be a positive number",
                        null,
                    )
                    return
                }
                reportActualWorkDuration(durationNs)
                result.success(null)
            }
            "updateTargetWorkDuration" -> {
                val targetNs = (call.arguments as? Number)?.toLong()
                if (targetNs == null || targetNs <= 0L) {
                    result.error(
                        "${PREFIX}invalid_argument",
                        "targetNs must be a positive number",
                        null,
                    )
                    return
                }
                updateTargetWorkDuration(targetNs)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun ensureSession(): PerformanceHintSession? {
        val raster = rasterTid
        val current = session
        if (current != null && (sessionHasRasterTid || raster == null)) {
            return current
        }
        val tids =
            if (raster != null) intArrayOf(backend.uiTid, raster) else intArrayOf(backend.uiTid)
        if (attemptedTids?.contentEquals(tids) == true) {
            return current
        }
        if (current != null) {
            closeSession()
        }
        attemptedTids = tids
        val tidsLabel = tids.contentToString()
        val (created, outcomeKey, detail) =
            try {
                val hintSession = backend.createSession(tids, targetDurationNanos)
                if (hintSession != null) {
                    Triple(hintSession, "ok:$tidsLabel", "createSession ok")
                } else {
                    Triple(null, "null:$tidsLabel", "createSession returned null")
                }
            } catch (t: Throwable) {
                Triple(
                    null,
                    "err:$tidsLabel:${t.javaClass.simpleName}",
                    "createSession threw ${t.javaClass.simpleName}: ${t.message}",
                )
            }
        if (loggedSessionEvents.add(outcomeKey)) {
            log("$detail tids=$tidsLabel targetNs=$targetDurationNanos")
        }
        session = created
        sessionHasRasterTid = created != null && raster != null
        return created
    }

    private fun closeSession() {
        val active = session ?: return
        session = null
        sessionHasRasterTid = false
        try {
            active.close()
        } catch (_: Throwable) {
            // Advisory hint only; OEM close errors must never crash lifecycle hooks.
        }
    }

    private fun scheduleDiscoveryIfNeeded(maxAttempts: Int) {
        if (rasterTid != null || discoveryAttempts >= maxAttempts) return
        if (!discoveryInFlight.compareAndSet(false, true)) return
        discoveryAttempts++
        backend.runAsync {
            try {
                val found = backend.findRasterTid()
                if (found != null) {
                    rasterTid = found
                }
            } catch (_: Throwable) {
                // Keep UI-only fallback when /proc inspection fails.
            } finally {
                discoveryInFlight.set(false)
            }
        }
    }

    companion object {
        const val PREFIX = "perf_hint_"
        const val DEFAULT_TARGET_DURATION_NS = 16_666_667L
        const val MAX_WORK_DURATION_NS = 100_000_000L
        private const val LOG_TAG = "ParfaitADPF"
        private const val MAX_DISCOVERY_ATTEMPTS = 2

        private fun logInfo(message: String) {
            try {
                Log.i(LOG_TAG, message)
            } catch (_: Throwable) {
                // android.util.Log is unmocked in pure JVM unit tests.
            }
        }

        internal fun targetDurationNanosForRate(rateHz: Float): Long =
            if (rateHz.isFinite() && rateHz > 0f) {
                (1_000_000_000.0 / rateHz).roundToLong().coerceIn(1L, MAX_WORK_DURATION_NS)
            } else {
                DEFAULT_TARGET_DURATION_NS
            }

        internal fun findRasterTidIn(taskDir: File = File("/proc/self/task")): Int? {
            val entries =
                try {
                    taskDir.listFiles() ?: return null
                } catch (_: Throwable) {
                    return null
                }
            var minTid: Int? = null
            for (entry in entries) {
                val tid = entry.name.toIntOrNull() ?: continue
                val comm =
                    try {
                        File(entry, "comm").readText().trim()
                    } catch (_: Throwable) {
                        continue
                    }
                if (comm == "1.raster" && (minTid == null || tid < minTid)) {
                    minTid = tid
                }
            }
            return minTid
        }
    }
}

/**
 * Advisory Android ADPF ([PerformanceHintManager]) bridge driven solely by
 * active-motion frame timings from Dart. Creates sessions lazily while resumed
 * and tears them down on pause/destroy so idle and background states hold no
 * scheduler hint.
 */
class PerformanceHintChannel private constructor(
    private val controller: PerformanceHintController,
) {
    fun onResume() = controller.onResume()

    fun onPause() = controller.onPause()

    fun onDestroy() = controller.onDestroy()

    fun updateTargetRefreshRate(rateHz: Float) = controller.updateTargetRefreshRate(rateHz)

    companion object {
        private const val METHOD_CHANNEL = "parfait/performance_hint"

        fun configure(context: Context, engine: FlutterEngine): PerformanceHintChannel {
            val controller = PerformanceHintController(AndroidPerformanceHintBackend(context.applicationContext))
            controller.startInitialDiscovery()
            MethodChannel(engine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
                .setMethodCallHandler { call, result -> controller.handle(call, result) }
            return PerformanceHintChannel(controller)
        }
    }
}

private class AndroidPerformanceHintBackend(
    private val appContext: Context,
) : PerformanceHintBackend {
    override val sdkInt: Int = Build.VERSION.SDK_INT
    override val uiTid: Int = Process.myPid()

    override fun findRasterTid(): Int? = PerformanceHintController.findRasterTidIn()

    override fun createSession(
        tids: IntArray,
        targetDurationNanos: Long,
    ): PerformanceHintSession? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            createSessionApi31(tids, targetDurationNanos)
        } else {
            null
        }

    @RequiresApi(Build.VERSION_CODES.S)
    private fun createSessionApi31(
        tids: IntArray,
        targetDurationNanos: Long,
    ): PerformanceHintSession? {
        val manager = appContext.getSystemService(PerformanceHintManager::class.java) ?: return null
        val session = manager.createHintSession(tids, targetDurationNanos) ?: return null
        return object : PerformanceHintSession {
            override fun reportActualWorkDuration(actualDurationNanos: Long) =
                session.reportActualWorkDuration(actualDurationNanos)

            override fun updateTargetWorkDuration(targetDurationNanos: Long) =
                session.updateTargetWorkDuration(targetDurationNanos)

            override fun close() = session.close()
        }
    }

    override fun runAsync(task: () -> Unit) {
        Thread(task, "parfait-adpf-raster-probe").apply {
            isDaemon = true
            start()
        }
    }
}
