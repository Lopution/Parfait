import 'package:flutter/widgets.dart';

import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';

/// Resolved native desktop translucency and window-corner policy (`M4`).
///
/// Enforces mandatory lifecycle guards:
/// - Best-effort macOS vibrancy / Windows 11 Mica activates ONLY when enabled,
///   window is focused ([isActive]), OS "Reduce Transparency" is off, and host
///   is macOS or Windows.
/// - Automatically falls back to opaque [SurfaceLevel.pageGrouped] when focus
///   is lost, Reduce Transparency is enabled, or on unsupported compositors.
/// - Toggles Windows 11 rounded corners off while maximized and restores them
///   on unmaximize.
@immutable
class DesktopTranslucencyPolicy {
  const DesktopTranslucencyPolicy({
    required this.useNativeTranslucency,
    required this.useRoundedWindowCorners,
  });

  final bool useNativeTranslucency;
  final bool useRoundedWindowCorners;

  factory DesktopTranslucencyPolicy.resolve({
    required TargetPlatform platform,
    required bool isActive,
    required bool isMaximized,
    required bool reduceTransparency,
    bool enabled = true,
  }) {
    final supportedPlatform =
        platform == TargetPlatform.macOS || platform == TargetPlatform.windows;
    final useNative =
        enabled && supportedPlatform && isActive && !reduceTransparency;
    final useRounded = platform == TargetPlatform.windows && !isMaximized;
    return DesktopTranslucencyPolicy(
      useNativeTranslucency: useNative,
      useRoundedWindowCorners: useRounded,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DesktopTranslucencyPolicy &&
      other.useNativeTranslucency == useNativeTranslucency &&
      other.useRoundedWindowCorners == useRoundedWindowCorners;

  @override
  int get hashCode =>
      Object.hash(useNativeTranslucency, useRoundedWindowCorners);
}

/// Full-height desktop sidebar surface container separating navigation chrome
/// cleanly from the gallery canvas via [SurfaceScope] luminance tiers and
/// [DesktopTranslucencyPolicy] lifecycle guards (`0` `material_ui`).
class ParfaitDesktopSidebarSurface extends StatelessWidget {
  const ParfaitDesktopSidebarSurface({
    super.key,
    required this.child,
    this.isWindowActive = true,
    this.isWindowMaximized = false,
    this.enableTranslucency = false,
  });

  final Widget child;
  final bool isWindowActive;
  final bool isWindowMaximized;
  final bool enableTranslucency;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final policy = DesktopTranslucencyPolicy.resolve(
      platform: theme.platform,
      isActive: isWindowActive,
      isMaximized: isWindowMaximized,
      reduceTransparency: MediaQuery.highContrastOf(context),
      enabled: enableTranslucency,
    );
    final baseBg = colors.surfaces.pageGrouped;
    final bg = policy.useNativeTranslucency
        ? baseBg.withValues(alpha: theme.isDark ? 0.86 : 0.88)
        : baseBg;

    return SurfaceScope(
      canvas: SurfaceCanvas.grouped,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          border: BorderDirectional(end: BorderSide(color: colors.divider)),
        ),
        child: child,
      ),
    );
  }
}
