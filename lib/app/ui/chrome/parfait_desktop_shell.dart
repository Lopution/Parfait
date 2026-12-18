import 'package:flutter/widgets.dart';

import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';

/// Resolved native desktop translucency policy (`M4`).
///
/// Best-effort macOS vibrancy / Windows 11 Mica activates ONLY when enabled,
/// window is focused ([isActive]), OS "Reduce Transparency" is off, and host
/// is macOS or Windows; otherwise falls back to opaque [SurfaceLevel.pageGrouped].
@immutable
class DesktopTranslucencyPolicy {
  const DesktopTranslucencyPolicy({required this.useNativeTranslucency});

  final bool useNativeTranslucency;

  factory DesktopTranslucencyPolicy.resolve({
    required TargetPlatform platform,
    required bool isActive,
    required bool reduceTransparency,
    bool enabled = true,
  }) {
    final supportedPlatform =
        platform == TargetPlatform.macOS || platform == TargetPlatform.windows;
    return DesktopTranslucencyPolicy(
      useNativeTranslucency:
          enabled && supportedPlatform && isActive && !reduceTransparency,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DesktopTranslucencyPolicy &&
      other.useNativeTranslucency == useNativeTranslucency;

  @override
  int get hashCode => useNativeTranslucency.hashCode;
}

/// Full-height desktop sidebar surface container separating navigation chrome
/// cleanly from the gallery canvas via [SurfaceScope] luminance tiers and
/// [DesktopTranslucencyPolicy] lifecycle guards (`0` `material_ui`).
class ParfaitDesktopSidebarSurface extends StatelessWidget {
  const ParfaitDesktopSidebarSurface({
    super.key,
    required this.child,
    this.isWindowActive = true,
    this.enableTranslucency = false,
  });

  final Widget child;
  final bool isWindowActive;
  final bool enableTranslucency;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final policy = DesktopTranslucencyPolicy.resolve(
      platform: theme.platform,
      isActive: isWindowActive,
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
