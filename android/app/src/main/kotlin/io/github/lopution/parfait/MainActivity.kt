package io.github.lopution.parfait

import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Display
import android.view.Surface
import android.view.SurfaceHolder
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var transferClipboard: AccountTransferClipboardChannel.Sweeper? = null
    private var localNetwork: LocalNetworkChannel? = null
    private var cachedProcessTextActions: Map<*, *>? = null
    private var renderSurfaceView: FlutterSurfaceView? = null
    private var surfaceCallback: SurfaceHolder.Callback? = null
    private var displayListener: DisplayManager.DisplayListener? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var isResumed = false
    private var lastVotedModeId = -1
    private var lastVotedRate = -1f

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        installProcessTextActionCache(flutterEngine)
        MediaStoreChannel.configure(this, flutterEngine)
        AndroidIntentChannel.configure(this, flutterEngine)
        ReverseImageInputChannel.configure(this, flutterEngine)
        transferClipboard = AccountTransferClipboardChannel.configure(this, flutterEngine)
        localNetwork = LocalNetworkChannel.configure(this, flutterEngine)
        DistributionUpdaterChannel.configure(this, flutterEngine)
        SafTreeChannel.configure(this, flutterEngine)
        WebProfileChannel.configure(this, flutterEngine)
        HapticsChannel.configure(this, flutterEngine)
        AccessibilityChannel.configure(this, flutterEngine)
        NetworkIdentityChannel.configure(this, flutterEngine)
        DisplayPolicyChannel.configure(flutterEngine)
        RemovedWidgetCleanup.runInBackground(this)
    }

    // Flutter's ProcessTextPlugin caches ResolveInfos per engine lifetime but
    // calls ResolveInfo.loadLabel(packageManager) on every queryTextActions()
    // invocation (every EditableText mount). Cache the returned label map for
    // the same engine lifetime while forwarding processTextAction unchanged.
    private fun installProcessTextActionCache(flutterEngine: FlutterEngine) {
        cachedProcessTextActions = null
        val processTextChannel = flutterEngine.processTextChannel
        val delegate = processTextChannel.parsingMethodHandler
        processTextChannel.channel.setMethodCallHandler { call, result ->
            if (call.method == "ProcessText.queryTextActions") {
                cachedProcessTextActions?.let { cached ->
                    result.success(cached)
                    return@setMethodCallHandler
                }
                delegate.onMethodCall(
                    call,
                    object : MethodChannel.Result {
                        override fun success(value: Any?) {
                            if (value is Map<*, *>) {
                                cachedProcessTextActions = value
                            }
                            result.success(value)
                        }

                        override fun error(
                            errorCode: String,
                            errorMessage: String?,
                            errorDetails: Any?,
                        ) {
                            result.error(errorCode, errorMessage, errorDetails)
                        }

                        override fun notImplemented() {
                            result.notImplemented()
                        }
                    },
                )
            } else {
                delegate.onMethodCall(call, result)
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        cachedProcessTextActions = null
        val processTextChannel = flutterEngine.processTextChannel
        processTextChannel.channel.setMethodCallHandler(processTextChannel.parsingMethodHandler)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // Android 10+ lets only the focused app see the clipboard, so an
    // exported credential whose lifetime ended while we were away is
    // cleared when focus comes back.
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) transferClipboard?.sweep()
    }

    override fun onResume() {
        super.onResume()
        isResumed = true
        if (renderSurfaceView != null) {
            registerDisplayRefreshListener()
            revoteMaxRefreshRate()
        }
    }

    override fun onPause() {
        isResumed = false
        lastVotedModeId = -1
        lastVotedRate = -1f
        unregisterDisplayRefreshListener()
        super.onPause()
    }

    override fun onDestroy() {
        isResumed = false
        unregisterDisplayRefreshListener()
        detachSurfaceRefreshCallback()
        lastVotedModeId = -1
        lastVotedRate = -1f
        transferClipboard?.dispose()
        // The engine, and the Dart call waiting on an open picker, go with
        // this activity; a kept slot would answer every later pick busy.
        SafTreeChannel.abandonPendingPicker()
        ReverseImageInputChannel.abandonPendingPicker()
        super.onDestroy()
    }

    // On this device class, vsync delivery to the app drops to ~60Hz a few
    // seconds after the last touch and only a touch — or an explicit
    // Surface.setFrameRate vote — restores the full rate. Return animations
    // always play after the touch ends, so they alone ran inside the
    // throttled window. Voting the panel's top refresh rate on Flutter's
    // render surface keeps vsync delivery at full rate while foregrounded.
    override fun onFlutterSurfaceViewCreated(flutterSurfaceView: FlutterSurfaceView) {
        super.onFlutterSurfaceViewCreated(flutterSurfaceView)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            detachSurfaceRefreshCallback()
            renderSurfaceView = flutterSurfaceView
            // The surface is recreated across pause/resume and config
            // changes, so the vote re-applies on every surfaceCreated, plus on
            // resume and display mode changes (refresh-rate toggle / fold /
            // leaving battery saver).
            val callback =
                object : SurfaceHolder.Callback {
                    override fun surfaceCreated(holder: SurfaceHolder) {
                        lastVotedModeId = -1
                        lastVotedRate = -1f
                        if (isResumed) voteMaxRefreshRate(holder.surface)
                    }

                    override fun surfaceChanged(
                        holder: SurfaceHolder,
                        format: Int,
                        width: Int,
                        height: Int,
                    ) {}

                    override fun surfaceDestroyed(holder: SurfaceHolder) {
                        lastVotedModeId = -1
                        lastVotedRate = -1f
                    }
                }
            surfaceCallback = callback
            flutterSurfaceView.holder.addCallback(callback)
            if (isResumed) {
                registerDisplayRefreshListener()
                revoteMaxRefreshRate()
            }
        }
    }

    private fun detachSurfaceRefreshCallback() {
        surfaceCallback?.let { cb ->
            renderSurfaceView?.holder?.removeCallback(cb)
        }
        surfaceCallback = null
        renderSurfaceView = null
    }

    private fun registerDisplayRefreshListener() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || displayListener != null) return
        val dm = getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager ?: return
        val listener =
            object : DisplayManager.DisplayListener {
                override fun onDisplayAdded(displayId: Int) {}

                override fun onDisplayRemoved(displayId: Int) {}

                override fun onDisplayChanged(displayId: Int) {
                    if (displayId == Display.DEFAULT_DISPLAY && isResumed) {
                        revoteMaxRefreshRate()
                    }
                }
            }
        dm.registerDisplayListener(listener, mainHandler)
        displayListener = listener
    }

    private fun unregisterDisplayRefreshListener() {
        displayListener?.let { listener ->
            (getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager)
                ?.unregisterDisplayListener(listener)
        }
        displayListener = null
    }

    private fun revoteMaxRefreshRate() {
        val surface = renderSurfaceView?.holder?.surface ?: return
        if (surface.isValid) {
            voteMaxRefreshRate(surface)
        }
    }

    private fun voteMaxRefreshRate(surface: Surface) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || !surface.isValid) return
        val dm = getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
        val display = dm?.getDisplay(Display.DEFAULT_DISPLAY) ?: return
        val active = display.mode
        val sameResMax =
            display.supportedModes
                .filter {
                    it.physicalWidth == active.physicalWidth &&
                        it.physicalHeight == active.physicalHeight
                }
                .maxOfOrNull { it.refreshRate }
                ?: active.refreshRate
        // Avoid voting an unreachable game-only 144Hz mode when the OS active
        // display mode is capped at 120Hz (prevents Display HAL ModeChange
        // stutter on ColorOS/LTPO panels).
        val targetRate =
            if (active.refreshRate > 120.5f) sameResMax else minOf(sameResMax, 120f)
        if (active.modeId == lastVotedModeId && targetRate == lastVotedRate) return
        try {
            surface.setFrameRate(targetRate, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            lastVotedModeId = active.modeId
            lastVotedRate = targetRate
        } catch (t: Throwable) {
            // Advisory hint only — an invalid/recreated surface just skips.
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        AndroidIntentChannel.dispatch(intent)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (localNetwork?.onPermissionResult(requestCode, grantResults) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (ReverseImageInputChannel.onActivityResult(this, requestCode, resultCode, data)) {
            return
        }
        if (SafTreeChannel.onActivityResult(requestCode, resultCode, data)) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }
}
