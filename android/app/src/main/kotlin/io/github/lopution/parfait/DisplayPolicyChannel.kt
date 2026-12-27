package io.github.lopution.parfait

import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Exposes OEM display refresh-rate policy quirks to Dart `system_ui.dart`.
 *
 * ColorOS / Realme UI / OxygenOS `OplusScreenMode` (`ViewOverride`) locks
 * fullscreen `SurfaceView` windows to 60Hz whenever both status and navigation
 * bars hide together (`topIsFullscreen: true`). Keeping the transparent bottom
 * gesture bar (`SystemUiOverlay.bottom`) hides the status bar edge-to-edge
 * while preserving 120Hz delivery.
 */
object DisplayPolicyChannel {
    private const val METHOD_CHANNEL = "parfait/display_policy"
    private val OPLUS_BRANDS = setOf("oppo", "oneplus", "realme")

    fun configure(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "keepBottomOverlayForImmersive" ->
                        result.success(isOplusDisplayPolicyDevice())
                    else -> result.notImplemented()
                }
            }
    }

    internal fun isOplusDisplayPolicyDevice(
        sdkInt: Int = Build.VERSION.SDK_INT,
        manufacturer: String = Build.MANUFACTURER.orEmpty(),
        brand: String = Build.BRAND.orEmpty(),
    ): Boolean =
        sdkInt >= Build.VERSION_CODES.R &&
            (manufacturer.lowercase() in OPLUS_BRANDS ||
                brand.lowercase() in OPLUS_BRANDS)
}
