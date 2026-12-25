import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../core/log.dart';
import '../core/platform/platform_caps.dart';

/// The only file that may construct `SystemUiOverlayStyle` / write
/// `AnnotatedRegion<SystemUiOverlayStyle>` / call `SystemChrome` (design §6,
/// enforced by test/architecture/feedback_channels_test.dart).

/// Coordinates active route background brightness so desktop custom title-bar
/// controls adapt contrast over dark immersive surfaces (e.g. artwork viewer
/// or night reading mode) even when the outer app theme is light.
class DesktopSystemBarsController {
  DesktopSystemBarsController({Brightness initial = Brightness.light})
    : _brightness = ValueNotifier<Brightness>(initial);

  final ValueNotifier<Brightness> _brightness;
  Brightness? _rootBrightness;
  final List<_BarsEntry> _routeEntries = <_BarsEntry>[];
  bool _disposed = false;

  ValueListenable<Brightness> get brightness => _brightness;

  void _setEntry(Object token, Brightness background, {required bool isRoute}) {
    if (_disposed) return;
    if (!isRoute) {
      _rootBrightness = background;
    } else {
      final index = _routeEntries.indexWhere((e) => identical(e.token, token));
      if (index >= 0) {
        _routeEntries[index] = _BarsEntry(token, background);
      } else {
        _routeEntries.add(_BarsEntry(token, background));
      }
    }
    _sync();
  }

  void _removeEntry(Object token) {
    if (_disposed) return;
    final removed = _routeEntries.length;
    _routeEntries.removeWhere((e) => identical(e.token, token));
    if (_routeEntries.length != removed) {
      _sync();
    }
  }

  void _sync() {
    if (_disposed) return;
    final effective = _routeEntries.isNotEmpty
        ? _routeEntries.last.background
        : _rootBrightness;
    if (effective != null && _brightness.value != effective) {
      _brightness.value = effective;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _routeEntries.clear();
    _brightness.dispose();
  }
}

class _BarsEntry {
  const _BarsEntry(this.token, this.background);

  final Object token;
  final Brightness background;
}

/// Exposes [DesktopSystemBarsController] down to [FuncSystemBars] instances.
class DesktopSystemBarsScope extends InheritedWidget {
  const DesktopSystemBarsScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final DesktopSystemBarsController controller;

  static DesktopSystemBarsController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<DesktopSystemBarsScope>()
      ?.controller;

  @override
  bool updateShouldNotify(DesktopSystemBarsScope oldWidget) =>
      controller != oldWidget.controller;
}

/// Transparent status and navigation bars whose icons contrast with
/// [statusBarBackground] — the brightness of what is painted under the status
/// bar — while [navBarBackground] independently sets what lies under the
/// bottom system navigation bar (defaulting to [statusBarBackground] when both
/// edges share one surface, and decoupled when a compact phone paints a dark
/// branded top bar over a light page).
SystemUiOverlayStyle funcSystemBarsStyle(
  Brightness statusBarBackground, {
  Brightness? navBarBackground,
}) {
  Brightness iconsOver(Brightness under) =>
      under == Brightness.dark ? Brightness.light : Brightness.dark;
  final bottomBackground = navBarBackground ?? statusBarBackground;
  return SystemUiOverlayStyle(
    statusBarColor: const Color(0x00000000),
    // iOS reads the *bar's* brightness and derives icon colour itself.
    statusBarBrightness: statusBarBackground,
    statusBarIconBrightness: iconsOver(statusBarBackground),
    systemNavigationBarColor: const Color(0x00000000),
    systemNavigationBarIconBrightness: iconsOver(bottomBackground),
    systemNavigationBarDividerColor: const Color(0x00000000),
    // systemNavigationBarContrastEnforced stays unset: with three-button
    // navigation the platform decides whether to add a scrim.
  );
}

const _displayPolicyChannel = MethodChannel('parfait/display_policy');
bool? _cachedKeepBottomOverlayForImmersive;
Future<bool>? _pendingKeepBottomOverlayForImmersive;
int _systemUiModeEpoch = 0;

/// Resets the cached Android OEM display-policy probe for isolated tests.
@visibleForTesting
void debugResetDisplayPolicyCache() {
  _cachedKeepBottomOverlayForImmersive = null;
  _pendingKeepBottomOverlayForImmersive = null;
  _systemUiModeEpoch = 0;
}

/// Resolves once whether this Android device's OEM display scheduler (ColorOS /
/// Realme UI / OxygenOS `ViewOverride`) clamps fullscreen `SurfaceView` windows
/// to 60Hz when both status and navigation bars hide together.
Future<bool> resolveKeepBottomOverlayForImmersive() {
  if (!PlatformCaps.system().isAndroid) return Future<bool>.value(false);
  final cached = _cachedKeepBottomOverlayForImmersive;
  if (cached != null) return Future<bool>.value(cached);
  return _pendingKeepBottomOverlayForImmersive ??=
      _queryKeepBottomOverlayForImmersive();
}

Future<bool> _queryKeepBottomOverlayForImmersive() async {
  try {
    final keep = await _displayPolicyChannel.invokeMethod<bool>(
      'keepBottomOverlayForImmersive',
    );
    return _cachedKeepBottomOverlayForImmersive = keep ?? false;
  } on MissingPluginException {
    return _cachedKeepBottomOverlayForImmersive = false;
  } on Exception catch (error) {
    // Transient platform error: fail open for this call without poisoning
    // subsequent probes for the rest of the process lifetime.
    log('keepBottomOverlayForImmersive query failed: $error');
    return false;
  } finally {
    _pendingKeepBottomOverlayForImmersive = null;
  }
}

/// The only caller of `SystemChrome.setEnabledSystemUIMode`. A platform
/// failure (desktop embedders, a detached engine) is logged, never thrown
/// and never silently dropped. Only [Exception]s are platform failures —
/// a programming error still throws.
///
/// On ColorOS / Realme UI / OxygenOS devices (Android 11+), `immersiveSticky`
/// hides both bars and triggers OEM `ViewOverride` (`mWindowOverrideRateId=2`),
/// clamping the Flutter `SurfaceView` to 60Hz; mapping it to `manual` with
/// `[SystemUiOverlay.bottom]` hides the status bar edge-to-edge while keeping
/// the transparent bottom gesture bar so 120Hz delivery stays intact.
Future<void> setSystemUiMode(SystemUiMode mode) async {
  final epoch = ++_systemUiModeEpoch;
  try {
    if (mode == SystemUiMode.immersiveSticky &&
        PlatformCaps.system().isAndroid) {
      final keepBottom =
          _cachedKeepBottomOverlayForImmersive ??
          await resolveKeepBottomOverlayForImmersive();
      if (epoch != _systemUiModeEpoch) return;
      if (keepBottom) {
        await SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: const [SystemUiOverlay.bottom],
        );
        return;
      }
    }
    await SystemChrome.setEnabledSystemUIMode(mode);
  } on Exception catch (error) {
    log('setEnabledSystemUIMode($mode) failed: $error');
  }
}

/// Scoped system bar style: the root default, or a page override while it
/// is mounted. Built on [AnnotatedRegion], so leaving the page restores the
/// style underneath without any imperative reset — `RenderView` picks the
/// innermost region covering each bar, which is this page while it fills
/// the screen and the root style again the frame after it unmounts.
class FuncSystemBars extends StatefulWidget {
  const FuncSystemBars({
    super.key,
    required this.background,
    this.navBarBackground,
    required this.child,
  });

  /// Brightness of what paints under the status bar; icons take the inverse.
  final Brightness background;

  /// Optional independent brightness under the bottom system navigation bar;
  /// defaults to [background].
  final Brightness? navBarBackground;

  final Widget child;

  @override
  State<FuncSystemBars> createState() => _FuncSystemBarsState();
}

class _FuncSystemBarsState extends State<FuncSystemBars> {
  DesktopSystemBarsController? _controller;
  bool _isRoute = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = DesktopSystemBarsScope.maybeOf(context);
    final isRoute = ModalRoute.of(context) != null;
    if (!identical(_controller, next)) {
      _controller?._removeEntry(this);
      _controller = next;
    }
    _isRoute = isRoute;
    _publish();
  }

  @override
  void didUpdateWidget(FuncSystemBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.background != widget.background) {
      _publish();
    }
  }

  void _publish() {
    final controller = _controller;
    if (controller == null) return;
    final background = widget.background;
    final isRoute = _isRoute;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      controller._setEntry(this, background, isRoute: isRoute);
    });
  }

  @override
  void dispose() {
    final controller = _controller;
    if (controller != null) {
      // Remove outside active build/unmount checks.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        controller._removeEntry(this);
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: funcSystemBarsStyle(
        widget.background,
        navBarBackground: widget.navBarBackground,
      ),
      child: widget.child,
    );
  }
}
