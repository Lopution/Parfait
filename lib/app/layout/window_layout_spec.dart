import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/widgets.dart';

import '../ui/theme/parfait_theme_data.dart';

import '../../core/platform/desktop_window_channel.dart';
import '../../core/platform/platform_caps.dart';
import 'app_breakpoints.dart';
import 'input_modality.dart';

void _noopAction() {}
void _noopRegions(List<DesktopTitleBarRegion> _) {}

/// Action callbacks exposed by desktop window scopes to title-bar frames.
@immutable
class DesktopWindowActions {
  const DesktopWindowActions({
    required this.onMinimize,
    required this.onToggleMaximize,
    required this.onClose,
    required this.onToggleFullScreen,
    required this.onStartDragging,
    required this.onTitleBarDoubleClick,
    required this.onRegionsChanged,
    this.onRegionsWithHeightChanged,
    this.onRestoreEditMenu,
  });

  /// Non-interactive stub actions used in simulated desktop shells and review
  /// screenshots so caption buttons render in their enabled state.
  static const DesktopWindowActions noop = DesktopWindowActions(
    onMinimize: _noopAction,
    onToggleMaximize: _noopAction,
    onClose: _noopAction,
    onToggleFullScreen: _noopAction,
    onStartDragging: _noopAction,
    onTitleBarDoubleClick: _noopAction,
    onRegionsChanged: _noopRegions,
  );

  final VoidCallback onMinimize;
  final VoidCallback onToggleMaximize;
  final VoidCallback onClose;
  final VoidCallback onToggleFullScreen;
  final VoidCallback onStartDragging;
  final VoidCallback onTitleBarDoubleClick;
  final ValueChanged<List<DesktopTitleBarRegion>> onRegionsChanged;
  final void Function(
    List<DesktopTitleBarRegion> regions,
    double titleBarHeight,
  )?
  onRegionsWithHeightChanged;
  final VoidCallback? onRestoreEditMenu;
}

/// Material 3 window width tier independent of platform or input modality.
enum WindowWidthClass { compact, medium, expanded, large, extraLarge }

/// Physical or virtual hinge/fold posture across the viewport.
enum FoldPosture { flat, book, tabletop }

/// Left wing, hinge gap, and right wing widths inside a pane split by a
/// vertical [FoldPosture.book] hinge.
typedef BookHingeSplit = ({
  double leftWidth,
  double hingeGap,
  double rightWidth,
});

/// Ephemeral host environment overrides (simulated shell, headless review).
///
/// Sits above [AppChrome] so platform chrome, display size, and desktop
/// title-bar metrics can hot-swap without resetting routes, providers, or
/// image worker state.
class WindowEnvironmentOverride extends InheritedWidget {
  const WindowEnvironmentOverride({
    super.key,
    this.displaySize,
    this.targetPlatform,
    this.platformCaps,
    this.desktopMetrics,
    this.desktopActions,
    this.showSimulatedTrafficLights = false,
    required super.child,
  });

  final Size? displaySize;
  final TargetPlatform? targetPlatform;
  final PlatformCaps? platformCaps;
  final DesktopWindowPlatformMetrics? desktopMetrics;
  final DesktopWindowActions? desktopActions;
  final bool showSimulatedTrafficLights;

  static WindowEnvironmentOverride? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WindowEnvironmentOverride>();

  @override
  bool updateShouldNotify(WindowEnvironmentOverride oldWidget) =>
      displaySize != oldWidget.displaySize ||
      targetPlatform != oldWidget.targetPlatform ||
      platformCaps != oldWidget.platformCaps ||
      desktopMetrics != oldWidget.desktopMetrics ||
      desktopActions != oldWidget.desktopActions ||
      showSimulatedTrafficLights != oldWidget.showSimulatedTrafficLights;
}

/// Four-dimensional orthogonal layout specification:
///
/// 1. Spatial size & width tier ([windowSize], [widthClass])
/// 2. Physical hinge / fold posture ([posture], [hingeBounds])
/// 3. Interaction modality ([inputModality])
/// 4. Host platform conventions & display density ([targetPlatform], [platformCaps], [devicePixelRatio])
@immutable
class WindowLayoutSpec {
  const WindowLayoutSpec({
    required this.windowSize,
    required this.widthClass,
    required this.posture,
    required this.hingeBounds,
    required this.safePadding,
    required this.devicePixelRatio,
    required this.inputModality,
    required this.targetPlatform,
    required this.platformCaps,
  });

  /// Minimum height left for each pane to accept a horizontal tabletop split.
  static const double minTabletopPaneHeight = 180;

  final Size windowSize;
  final WindowWidthClass widthClass;
  final FoldPosture posture;
  final Rect? hingeBounds;
  final EdgeInsets safePadding;
  final double devicePixelRatio;
  final InputModality inputModality;
  final TargetPlatform targetPlatform;
  final PlatformCaps platformCaps;

  /// Computes left wing, hinge gap, and right wing widths for a pane of
  /// [paneWidth] starting at window x-coordinate [leftOrigin] under
  /// [FoldPosture.book], or `null` when flat/tabletop or either side would be
  /// narrower than [minSideWidth].
  BookHingeSplit? bookSplitFor(
    double paneWidth, {
    double leftOrigin = 0,
    double minSideWidth = 180,
  }) {
    if (posture != FoldPosture.book) return null;
    final hinge = hingeBounds;
    if (hinge == null) return null;
    final localLeft = hinge.left - leftOrigin;
    final localRight = hinge.right - leftOrigin;
    final rightWidth = paneWidth - localRight;
    if (localLeft < minSideWidth || rightWidth < minSideWidth) return null;
    return (
      leftWidth: localLeft,
      hingeGap: math.max(0.0, localRight - localLeft),
      rightWidth: rightWidth,
    );
  }

  static WindowWidthClass widthClassFor(double width) {
    if (width >= AppBreakpoints.extraLarge) return WindowWidthClass.extraLarge;
    if (width >= AppBreakpoints.large) return WindowWidthClass.large;
    if (width >= AppBreakpoints.expanded) return WindowWidthClass.expanded;
    if (width >= AppBreakpoints.medium) return WindowWidthClass.medium;
    return WindowWidthClass.compact;
  }

  /// Resolves [FoldPosture] and logical hinge bounds from engine display features.
  ///
  /// Engine [ui.DisplayFeature.bounds] arrive in logical pixels already; do not
  /// divide by DPR.
  static (FoldPosture, Rect?) resolveFold(
    Size windowSize,
    Iterable<ui.DisplayFeature> features,
  ) {
    for (final feature in features) {
      final bounds = feature.bounds;
      final isFoldOrHinge =
          feature.type == ui.DisplayFeatureType.hinge ||
          feature.type == ui.DisplayFeatureType.fold;
      if (!isFoldOrHinge) continue;
      if (bounds.width <= 0 && bounds.height <= 0) continue;

      final isVertical = bounds.height > bounds.width;
      final isHorizontal = bounds.width > bounds.height;

      if (isVertical) {
        final active =
            feature.type == ui.DisplayFeatureType.hinge ||
            feature.state == ui.DisplayFeatureState.postureHalfOpened;
        if (active && windowSize.width >= AppBreakpoints.medium) {
          return (FoldPosture.book, bounds);
        }
        continue;
      }

      if (isHorizontal) {
        final halfOpened =
            feature.state == ui.DisplayFeatureState.postureHalfOpened ||
            (feature.type == ui.DisplayFeatureType.hinge &&
                bounds.height > 0 &&
                feature.state != ui.DisplayFeatureState.postureFlat);
        final topAvailable = bounds.top;
        final bottomAvailable = windowSize.height - bounds.bottom;
        if (halfOpened &&
            topAvailable >= minTabletopPaneHeight &&
            bottomAvailable >= minTabletopPaneHeight) {
          return (FoldPosture.tabletop, bounds);
        }
      }
    }
    return (FoldPosture.flat, null);
  }

  /// Computes a [WindowLayoutSpec] from an explicit [MediaQueryData].
  factory WindowLayoutSpec.fromMediaQuery(
    MediaQueryData data, {
    InputModality? inputModality,
    TargetPlatform? targetPlatform,
    PlatformCaps? platformCaps,
  }) {
    final resolvedPlatform = targetPlatform ?? defaultTargetPlatform;
    final (posture, hingeBounds) = resolveFold(data.size, data.displayFeatures);
    return WindowLayoutSpec(
      windowSize: data.size,
      widthClass: widthClassFor(data.size.width),
      posture: posture,
      hingeBounds: hingeBounds,
      safePadding: data.padding,
      devicePixelRatio: data.devicePixelRatio,
      inputModality: inputModality ?? defaultInputModalityFor(resolvedPlatform),
      targetPlatform: resolvedPlatform,
      platformCaps: platformCaps ?? PlatformCaps.system(),
    );
  }

  /// Resolves only the ambient [FoldPosture] without subscribing to theme or modality.
  static FoldPosture postureOf(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final features = MediaQuery.displayFeaturesOf(context);
    return resolveFold(size, features).$1;
  }

  /// Resolves and subscribes to the full four-dimensional [WindowLayoutSpec].
  static WindowLayoutSpec of(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final safePadding = MediaQuery.paddingOf(context);
    final features = MediaQuery.displayFeaturesOf(context);
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final env = WindowEnvironmentOverride.maybeOf(context);
    final platform = env?.targetPlatform ?? ParfaitTheme.platformOf(context);
    final modality =
        InputModalityScope.maybeOf(context) ??
        defaultInputModalityFor(platform);
    final caps = env?.platformCaps ?? PlatformCaps.system();
    final (posture, hingeBounds) = resolveFold(size, features);
    return WindowLayoutSpec(
      windowSize: size,
      widthClass: widthClassFor(size.width),
      posture: posture,
      hingeBounds: hingeBounds,
      safePadding: safePadding,
      devicePixelRatio: devicePixelRatio,
      inputModality: modality,
      targetPlatform: platform,
      platformCaps: caps,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WindowLayoutSpec &&
          other.windowSize == windowSize &&
          other.widthClass == widthClass &&
          other.posture == posture &&
          other.hingeBounds == hingeBounds &&
          other.safePadding == safePadding &&
          other.devicePixelRatio == devicePixelRatio &&
          other.inputModality == inputModality &&
          other.targetPlatform == targetPlatform &&
          other.platformCaps.isAndroid == platformCaps.isAndroid &&
          other.platformCaps.isIOS == platformCaps.isIOS &&
          other.platformCaps.isWindows == platformCaps.isWindows &&
          other.platformCaps.isMacOS == platformCaps.isMacOS &&
          other.platformCaps.isLinux == platformCaps.isLinux;

  @override
  int get hashCode => Object.hash(
    windowSize,
    widthClass,
    posture,
    hingeBounds,
    safePadding,
    devicePixelRatio,
    inputModality,
    targetPlatform,
    platformCaps.isAndroid,
    platformCaps.isIOS,
    platformCaps.isWindows,
    platformCaps.isMacOS,
    platformCaps.isLinux,
  );
}
