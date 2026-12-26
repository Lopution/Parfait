package io.github.lopution.parfait

import io.flutter.plugin.common.MethodCall
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class FakeHintSession : PerformanceHintSession {
    val reports = mutableListOf<Long>()
    val targetUpdates = mutableListOf<Long>()
    var closed = 0
    var throwOnReport = false

    override fun reportActualWorkDuration(actualDurationNanos: Long) {
        if (throwOnReport) throw IllegalStateException("adpf error")
        reports += actualDurationNanos
    }

    override fun updateTargetWorkDuration(targetDurationNanos: Long) {
        targetUpdates += targetDurationNanos
    }

    override fun close() {
        closed++
    }
}

private class FakeHintBackend(
    override val sdkInt: Int = 34,
    override val uiTid: Int = 1001,
    var rasterToFind: Int? = null,
) : PerformanceHintBackend {
    val createdTids = mutableListOf<IntArray>()
    val createdTargets = mutableListOf<Long>()
    val sessions = mutableListOf<FakeHintSession>()
    var throwOnCreate = false
    var returnNullSession = false
    var asyncRuns = 0

    override fun findRasterTid(): Int? = rasterToFind

    override fun createSession(tids: IntArray, targetDurationNanos: Long): PerformanceHintSession? {
        createdTids += tids
        createdTargets += targetDurationNanos
        if (throwOnCreate) throw IllegalArgumentException("unsupported")
        if (returnNullSession) return null
        return FakeHintSession().also { sessions += it }
    }

    override fun runAsync(task: () -> Unit) {
        asyncRuns++
        task()
    }
}

class PerformanceHintChannelTest {
    @Test
    fun `maps refresh rates to target nanoseconds with safe fallback`() {
        assertEquals(8_333_333L, PerformanceHintController.targetDurationNanosForRate(120f))
        assertEquals(16_666_667L, PerformanceHintController.targetDurationNanosForRate(60f))
        assertEquals(16_666_667L, PerformanceHintController.targetDurationNanosForRate(0f))
        assertEquals(16_666_667L, PerformanceHintController.targetDurationNanosForRate(Float.NaN))
    }

    @Test
    fun `stays inert below API 31 and while paused`() {
        val oldBackend = FakeHintBackend(sdkInt = 30, rasterToFind = 1002)
        val old = PerformanceHintController(oldBackend)
        old.startInitialDiscovery()
        old.onResume()
        old.reportActualWorkDuration(4_000_000L)
        assertEquals(0, oldBackend.asyncRuns)
        assertEquals(0, oldBackend.sessions.size)

        val backend = FakeHintBackend(sdkInt = 34, rasterToFind = 1002)
        val controller = PerformanceHintController(backend)
        controller.startInitialDiscovery()
        // No session created before onResume or while idle.
        assertEquals(0, backend.sessions.size)
        controller.reportActualWorkDuration(4_000_000L)
        assertEquals(0, backend.sessions.size)
    }

    @Test
    fun `upgrades UI-only session once 1 raster is found and tears down on pause`() {
        val backend = FakeHintBackend(sdkInt = 34, uiTid = 200, rasterToFind = null)
        val controller = PerformanceHintController(backend)
        controller.startInitialDiscovery()
        controller.updateTargetRefreshRate(120f)
        controller.onResume()

        // First motion report retries discovery once; still missing -> UI-only session.
        controller.reportActualWorkDuration(150_000_000L)
        assertEquals(2, backend.asyncRuns)
        assertEquals(1, backend.sessions.size)
        assertArrayEquals(intArrayOf(200), backend.createdTids[0])
        assertEquals(8_333_333L, backend.createdTargets[0])
        assertEquals(listOf(100_000_000L), backend.sessions[0].reports)

        // Pause closes and nulls session; resume + next report recreates lazily.
        controller.onPause()
        assertEquals(1, backend.sessions[0].closed)
        controller.reportActualWorkDuration(5_000_000L)
        assertEquals(1, backend.sessions.size)

        // Simulate raster thread becoming available on retry (fresh controller).
        val retryBackend = FakeHintBackend(sdkInt = 34, uiTid = 300, rasterToFind = null)
        val retry = PerformanceHintController(retryBackend)
        retry.startInitialDiscovery()
        retry.onResume()
        retryBackend.rasterToFind = 301
        retry.reportActualWorkDuration(6_000_000L)
        assertEquals(2, retryBackend.asyncRuns)
        assertArrayEquals(intArrayOf(300, 301), retryBackend.createdTids[0])
        assertEquals(listOf(6_000_000L), retryBackend.sessions[0].reports)

        retry.onDestroy()
        assertEquals(1, retryBackend.sessions[0].closed)

        // Simulate UI-only session upgraded to UI+raster once retry finds 1.raster.
        val deferredBackend =
            object : PerformanceHintBackend {
                override val sdkInt = 34
                override val uiTid = 400
                var found: Int? = null
                val tids = mutableListOf<IntArray>()
                val sessions = mutableListOf<FakeHintSession>()
                var pendingTask: (() -> Unit)? = null

                override fun findRasterTid() = found

                override fun createSession(tids: IntArray, targetDurationNanos: Long): PerformanceHintSession {
                    this.tids += tids
                    return FakeHintSession().also { sessions += it }
                }

                override fun runAsync(task: () -> Unit) {
                    pendingTask = task
                }
            }
        val upgraded = PerformanceHintController(deferredBackend)
        upgraded.startInitialDiscovery()
        upgraded.onResume()
        upgraded.reportActualWorkDuration(3_000_000L)
        assertArrayEquals(intArrayOf(400), deferredBackend.tids[0])
        deferredBackend.found = 401
        deferredBackend.pendingTask?.invoke()
        upgraded.reportActualWorkDuration(4_000_000L)
        assertEquals(1, deferredBackend.sessions[0].closed)
        assertArrayEquals(intArrayOf(400, 401), deferredBackend.tids[1])
        assertEquals(listOf(4_000_000L), deferredBackend.sessions[1].reports)
    }

    @Test
    fun `swallows OEM failures without crashing or spamming createSession`() {
        val logs = mutableListOf<String>()
        val backend = FakeHintBackend(sdkInt = 34, rasterToFind = 401)
        backend.throwOnCreate = true
        val controller = PerformanceHintController(backend) { logs += it }
        controller.startInitialDiscovery()
        controller.onResume()
        controller.reportActualWorkDuration(4_000_000L)
        controller.reportActualWorkDuration(5_000_000L)
        assertEquals(1, backend.createdTids.size)
        assertEquals(1, logs.size)
        assertTrue(logs[0].contains("createSession threw IllegalArgumentException"))
        assertTrue(logs[0].contains("tids=[1001, 401]"))
        assertTrue(logs[0].contains("targetNs=16666667"))

        // After pause/resume, creation is retried once and runtime errors close cleanly.
        controller.onPause()
        controller.onResume()
        controller.reportActualWorkDuration(4_000_000L)
        assertEquals(1, logs.size) // duplicate throw outcome is not re-logged

        backend.throwOnCreate = false
        controller.onPause()
        controller.onResume()
        controller.reportActualWorkDuration(4_000_000L)
        assertEquals(2, logs.size)
        assertTrue(logs[1].contains("createSession ok tids=[1001, 401] targetNs=16666667"))
        val active = backend.sessions.last()
        active.throwOnReport = true
        controller.reportActualWorkDuration(4_000_000L)
        assertEquals(1, active.closed)

        backend.returnNullSession = true
        controller.onPause()
        controller.onResume()
        controller.reportActualWorkDuration(4_000_000L)
        assertEquals(3, logs.size)
        assertTrue(logs[2].contains("createSession returned null tids=[1001, 401] targetNs=16666667"))
    }

    @Test
    fun `picks minimum 1 raster TID when driver helper threads share comm`() {
        val tempRoot = Files.createTempDirectory("proc-task-multi-raster").toFile()
        try {
            File(tempRoot, "29890").apply { mkdirs(); File(this, "comm").writeText("opution.parfait\n") }
            File(tempRoot, "30849").apply { mkdirs(); File(this, "comm").writeText("1.raster\n") }
            File(tempRoot, "29954").apply { mkdirs(); File(this, "comm").writeText("1.raster\n") }
            File(tempRoot, "29901").apply { mkdirs(); File(this, "comm").writeText("1.raster\n") }
            File(tempRoot, "not-a-tid").apply { mkdirs(); File(this, "comm").writeText("1.raster\n") }
            assertEquals(29901, PerformanceHintController.findRasterTidIn(tempRoot))
        } finally {
            tempRoot.deleteRecursively()
        }
    }

    @Test
    fun `validates method channel arguments and finds 1 raster in proc task dir`() {
        val backend = FakeHintBackend(sdkInt = 34, rasterToFind = 501)
        val controller = PerformanceHintController(backend)
        controller.startInitialDiscovery()
        controller.onResume()

        val bad = RecordingMethodResult()
        controller.handle(MethodCall("reportActualWorkDuration", 0), bad)
        assertEquals("perf_hint_invalid_argument", bad.errorCode)

        val ok = RecordingMethodResult()
        controller.handle(MethodCall("reportActualWorkDuration", 7_000_000), ok)
        assertTrue(ok.hasSuccess())
        assertEquals(listOf(7_000_000L), backend.sessions[0].reports)

        val upd = RecordingMethodResult()
        controller.handle(MethodCall("updateTargetWorkDuration", 8_333_333L), upd)
        assertTrue(upd.hasSuccess())
        assertEquals(listOf(8_333_333L), backend.sessions[0].targetUpdates)

        val unknown = RecordingMethodResult()
        controller.handle(MethodCall("nope", null), unknown)
        assertTrue(unknown.notImplemented)

        val tempRoot = Files.createTempDirectory("proc-task-test").toFile()
        try {
            File(tempRoot, "100").apply { mkdirs(); File(this, "comm").writeText("opution.parfait\n") }
            File(tempRoot, "101").apply { mkdirs(); File(this, "comm").writeText("1.raster\n") }
            assertEquals(101, PerformanceHintController.findRasterTidIn(tempRoot))
            assertNull(PerformanceHintController.findRasterTidIn(File(tempRoot, "missing")))
        } finally {
            tempRoot.deleteRecursively()
        }
    }
}
