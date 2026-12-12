import 'package:flutter/widgets.dart';

import '../tokens/parfait_color_engine.dart';
import 'parfait_theme_data.dart';

/// Page background family distinguishing borderless artwork canvases from
/// grouped neutral paper screens.
enum SurfaceCanvas {
  /// Artwork feeds, detail stage, and full-screen viewer (`#FAFAFA` light).
  gallery,

  /// Settings, Me, management lists, and forms (`#F2F3F6` light).
  grouped,
}

/// Four-tier luminance hierarchy inside Parfait's non-Material surface system.
enum SurfaceLevel {
  /// Root page canvas (`Level 0`).
  page,

  /// Elevated card / settings group container (`Level 1`).
  group,

  /// Nested input / chip / well inside a group (`Level 2`).
  inset,

  /// Deep inset well / pressed container inside `Level 2`.
  insetDeep,

  /// Floating chrome, modal dialog, sheet, or menu (`Level 3`).
  floating,
}

/// Ambient surface tier context that lets nested containers auto-step contrast
/// and automatically shifts dark/OLED modals up by `+1` luminance tier.
class SurfaceScope extends InheritedTheme {
  const SurfaceScope({
    super.key,
    this.canvas = SurfaceCanvas.gallery,
    this.level = SurfaceLevel.page,
    this.elevated = false,
    required super.child,
  });

  final SurfaceCanvas canvas;
  final SurfaceLevel level;

  /// When `true` in dark/OLED mode, resolves colors from
  /// `ParfaitColorTokens.elevatedSurfaces` (`+1` tier) so cards and inputs
  /// inside dark modals stay crisply separated.
  final bool elevated;

  static SurfaceScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SurfaceScope>();

  static SurfaceCanvas canvasOf(BuildContext context) =>
      maybeOf(context)?.canvas ?? SurfaceCanvas.gallery;

  static SurfaceLevel levelOf(BuildContext context) =>
      maybeOf(context)?.level ?? SurfaceLevel.page;

  static bool isElevatedOf(BuildContext context) =>
      maybeOf(context)?.elevated ?? false;

  /// Resolves the concrete surface fill color for [level] using the ambient
  /// [ParfaitTheme], [SurfaceCanvas], and modal [elevated] flag.
  static Color resolveSurface(
    BuildContext context, {
    required SurfaceLevel level,
    SurfaceCanvas? canvas,
  }) => resolveColor(
    ParfaitTheme.colorsOf(context),
    level: level,
    canvas: canvas ?? canvasOf(context),
    elevated: isElevatedOf(context),
  );

  /// Resolves the concrete surface fill color for [level] and [canvas] under
  /// [tokens], honoring [elevated] in dark/OLED mode.
  static Color resolveColor(
    ParfaitColorTokens tokens, {
    required SurfaceLevel level,
    SurfaceCanvas canvas = SurfaceCanvas.gallery,
    bool elevated = false,
  }) {
    final set = elevated ? tokens.elevatedSurfaces : tokens.surfaces;
    return switch (level) {
      SurfaceLevel.page =>
        canvas == SurfaceCanvas.grouped ? set.pageGrouped : set.pageGallery,
      SurfaceLevel.group => set.group,
      SurfaceLevel.inset => set.inset,
      SurfaceLevel.insetDeep => set.insetDeep,
      SurfaceLevel.floating => set.floating,
    };
  }

  @override
  Widget wrap(BuildContext context, Widget child) => SurfaceScope(
    canvas: canvas,
    level: level,
    elevated: elevated,
    child: child,
  );

  @override
  bool updateShouldNotify(SurfaceScope oldWidget) =>
      oldWidget.canvas != canvas ||
      oldWidget.level != level ||
      oldWidget.elevated != elevated;
}

/// Explicit [InheritedWidget] marker published by `ArtworkControls` so unboxed
/// icon buttons honor artwork glyph contrast without reading root `IconTheme`.
class ArtworkControlsScope extends InheritedWidget {
  const ArtworkControlsScope({
    super.key,
    required this.iconTheme,
    required super.child,
  });

  final IconThemeData iconTheme;

  static IconThemeData? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ArtworkControlsScope>()
      ?.iconTheme;

  @override
  bool updateShouldNotify(ArtworkControlsScope oldWidget) =>
      oldWidget.iconTheme != iconTheme;
}
