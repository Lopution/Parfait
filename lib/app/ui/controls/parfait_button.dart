import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../../l10n/context.dart';
import '../../motion/hero_chrome.dart' show DirectOpacity;
import '../glass/liquid_glass_surface.dart';
import '../overlays/parfait_dialog.dart' show ParfaitDialogGlassScope;
import '../primitives/parfait_surface.dart';
import '../primitives/parfait_tappable.dart';
import '../primitives/parfait_tooltip.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_spinner.dart';

enum ParfaitButtonVariant { primary, tonal, quiet, danger }

/// Marks descendants inside a floating glass [ParfaitTonalButtonGroup] whose
/// outer capsule drives [ElasticPress] and glass press glow, so inner icon
/// buttons disable conflicting `scaleOnPress`, `pressOverlay`, and nested glass.
class _ParfaitGlassPressScope extends InheritedWidget {
  const _ParfaitGlassPressScope({required this.active, required super.child});

  final bool active;

  static bool isActiveOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_ParfaitGlassPressScope>()
          ?.active ??
      false;

  @override
  bool updateShouldNotify(_ParfaitGlassPressScope oldWidget) =>
      active != oldWidget.active;
}

/// Shared pointer-tracked [ElasticPress] wrapper for interactive
/// [LiquidGlassSurface] capsules.
///
/// Tracks the active primary pointer inside its full child bounds (including
/// any outer hit-test padding) and passes `pressed` to [builder].
class ParfaitGlassInteractive extends StatefulWidget {
  const ParfaitGlassInteractive({
    super.key,
    required this.enabled,
    required this.builder,
    this.child,
  });

  final bool enabled;
  final Widget Function(BuildContext context, bool pressed, Widget? child)
  builder;
  final Widget? child;

  @override
  State<ParfaitGlassInteractive> createState() =>
      _ParfaitGlassInteractiveState();
}

class _ParfaitGlassInteractiveState extends State<ParfaitGlassInteractive> {
  final _pointer = ValueNotifier<int?>(null);

  @override
  void didUpdateWidget(covariant ParfaitGlassInteractive oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _pointer.value != null) {
      _pointer.value = null;
    }
  }

  @override
  void dispose() {
    _pointer.dispose();
    super.dispose();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (widget.enabled &&
        _pointer.value == null &&
        event.buttons & kPrimaryButton != 0) {
      _pointer.value = event.pointer;
    }
  }

  void _handlePointerEnd(PointerEvent event) {
    if (event.pointer == _pointer.value) {
      _pointer.value = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ElasticPress(
      enabled: widget.enabled,
      child: Listener(
        onPointerDown: widget.enabled ? _handlePointerDown : null,
        onPointerUp: widget.enabled ? _handlePointerEnd : null,
        onPointerCancel: widget.enabled ? _handlePointerEnd : null,
        child: ValueListenableBuilder<int?>(
          valueListenable: _pointer,
          child: widget.child,
          builder: (context, pointer, child) =>
              widget.builder(context, widget.enabled && pointer != null, child),
        ),
      ),
    );
  }
}

/// Unified non-Material button family (`primary`, `tonal`, `quiet`, `danger`,
/// and [ParfaitButton.iconCircle]).
class ParfaitButton extends StatelessWidget {
  const ParfaitButton({
    super.key,
    required this.variant,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  });

  const ParfaitButton.primary({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  }) : variant = ParfaitButtonVariant.primary;

  const ParfaitButton.tonal({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  }) : variant = ParfaitButtonVariant.tonal;

  const ParfaitButton.quiet({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  }) : variant = ParfaitButtonVariant.quiet;

  const ParfaitButton.danger({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  }) : variant = ParfaitButtonVariant.danger;

  final ParfaitButtonVariant variant;
  final VoidCallback? onPressed;
  final Widget child;
  final IconData? icon;
  final Color? foregroundColor;
  final BorderRadiusGeometry? borderRadius;
  final EdgeInsetsGeometry? padding;
  final Size? minSize;
  final bool expand;
  final bool compact;
  final bool large;
  final bool loading;

  /// Circular icon action button with mandatory localized [tooltip] (`THEME-17`).
  static Widget iconCircle({
    Key? key,
    IconData? icon,
    Widget? iconWidget,
    required String tooltip,
    required VoidCallback? onPressed,
    bool floating = false,
    bool highlighted = false,
    bool loading = false,
    Color? foregroundColor,
    double iconSize = 20,
    double diameter = 40,
  }) {
    assert(icon != null || iconWidget != null);
    return Builder(
      key: key,
      builder: (context) {
        final theme = ParfaitTheme.of(context);
        final colors = theme.colors;
        final interactive = !loading && onPressed != null;
        final active = interactive || loading;
        final inGlassGroup = _ParfaitGlassPressScope.isActiveOf(context);
        final effectiveFloating = floating && !inGlassGroup;
        final artwork = floating ? null : ArtworkControlsScope.maybeOf(context);
        final bg = highlighted
            ? colors.accentSoft
            : effectiveFloating
            ? SurfaceScope.resolveSurface(context, level: SurfaceLevel.floating)
            : const Color(0x00000000);
        final baseFg = foregroundColor ?? (highlighted ? null : artwork?.color);
        final fg = baseFg != null
            ? (active ? baseFg : baseFg.withValues(alpha: 0.45))
            : !active
            ? colors.textPrimary.withValues(alpha: 0.48)
            : highlighted
            ? colors.accentText
            : colors.textPrimary;
        final isGlass =
            effectiveFloating &&
            LiquidGlassSurface.resolveEffectiveMode(context) !=
                GlassMaterialMode.none;
        final suppressScale =
            isGlass ||
            inGlassGroup ||
            ParfaitDialogGlassScope.isActiveOf(context);
        final suppressPressOverlay = isGlass || inGlassGroup;
        final shadows = floating ? null : artwork?.shadows;
        final iconBox = SizedBox.square(
          dimension: diameter,
          child: Center(
            child: loading
                ? _buttonSpinner(math.min(iconSize, 16), fg)
                : iconWidget != null
                ? IconTheme.merge(
                    data: IconThemeData(
                      size: iconSize,
                      color: fg,
                      shadows: shadows,
                    ),
                    child: iconWidget,
                  )
                : Icon(icon, size: iconSize, color: fg, shadows: shadows),
          ),
        );
        if (isGlass) {
          return _loadingSemantics(
            context,
            loading,
            ParfaitGlassInteractive(
              enabled: interactive,
              child: iconBox,
              builder: (_, pressed, child) => ParfaitTappable(
                onTap: interactive ? onPressed : null,
                enabled: interactive,
                scaleOnPress: false,
                highlightColor: const Color(0x00000000),
                borderRadius: ParfaitShape.pill,
                minHitSize: const Size.square(ParfaitSpacing.touchMin),
                child: ParfaitTooltip(
                  message: tooltip,
                  child: LiquidGlassSurface(
                    borderRadius: ParfaitShape.pill,
                    style: LiquidGlassStyle.regular(colors),
                    opaqueColor: bg,
                    shadows: ParfaitElevation.none,
                    pressed: pressed,
                    child: child!,
                  ),
                ),
              ),
            ),
          );
        }
        final circle = _pillSurface(
          theme,
          floating: effectiveFloating,
          color: bg,
          child: iconBox,
        );
        final tappable = ParfaitTappable(
          onTap: interactive ? onPressed : null,
          enabled: interactive,
          scaleOnPress: !suppressScale,
          highlightColor: suppressPressOverlay ? const Color(0x00000000) : null,
          borderRadius: ParfaitShape.pill,
          minHitSize: const Size.square(ParfaitSpacing.touchMin),
          child: ParfaitTooltip(message: tooltip, child: circle),
        );
        return _loadingSemantics(context, loading, tappable);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final interactive = !loading && onPressed != null;
    final active = interactive || loading;
    final radius = borderRadius ?? ParfaitShape.pill;
    final surfaces = SurfaceScope.isElevatedOf(context)
        ? colors.elevatedSurfaces
        : colors.surfaces;
    final inset = surfaces.inset;
    final (bg, fg) = switch (variant) {
      ParfaitButtonVariant.primary => (
        active ? colors.accentFill : inset,
        active ? colors.onAccent : colors.textTertiary,
      ),
      ParfaitButtonVariant.tonal => (
        active ? inset : inset.withValues(alpha: 0.6),
        active ? colors.textPrimary : colors.textTertiary,
      ),
      ParfaitButtonVariant.quiet => (
        const Color(0x00000000),
        active ? colors.accentText : colors.textPrimary.withValues(alpha: 0.48),
      ),
      ParfaitButtonVariant.danger => (
        active ? colors.danger : inset,
        active ? colors.onDanger : colors.textTertiary,
      ),
    };
    final effectiveFg = foregroundColor == null
        ? fg
        : active
        ? foregroundColor!
        : foregroundColor!.withValues(alpha: 0.45);
    final quiet = variant == ParfaitButtonVariant.quiet;
    const compactPad = ParfaitSpacing.xs + ParfaitSpacing.xxs;
    final hPad = quiet
        ? (compact ? compactPad : ParfaitSpacing.sm)
        : (compact ? ParfaitSpacing.md : ParfaitSpacing.lg);
    final vPad = quiet
        ? (compact ? ParfaitSpacing.xs : ParfaitSpacing.sm)
        : (compact ? compactPad : ParfaitSpacing.md);
    final padded = Padding(
      padding:
          padding ??
          (large
              ? ParfaitSpacing.allLg
              : EdgeInsets.symmetric(horizontal: hPad, vertical: vPad)),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: ParfaitSpacing.sm,
        children: [
          if (icon != null) Icon(icon, size: 18, color: effectiveFg),
          Flexible(
            child: DefaultTextStyle.merge(
              style: large
                  ? theme.typography.titleMedium.copyWith(
                      fontWeight: FontWeight.w700,
                      color: effectiveFg,
                    )
                  : theme.typography.labelLarge.copyWith(color: effectiveFg),
              child: IconTheme.merge(
                data: IconThemeData(color: effectiveFg, size: 18),
                child: child,
              ),
            ),
          ),
        ],
      ),
    );
    final visualMin = minSize ?? Size(0, compact ? 36 : 42);
    final surface = ParfaitSurface(
      color: bg,
      borderRadius: radius,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: visualMin.width,
          minHeight: visualMin.height,
        ),
        child: loading
            ? _loadingOverlay(padded, large ? 20 : 16, effectiveFg)
            : padded,
      ),
    );
    final suppressScale = ParfaitDialogGlassScope.isActiveOf(context);
    final button = _loadingSemantics(
      context,
      loading,
      ParfaitTappable(
        onTap: interactive ? onPressed : null,
        enabled: interactive,
        scaleOnPress: !suppressScale,
        borderRadius: radius,
        minHitSize: Size(
          math.max(visualMin.width, ParfaitSpacing.touchMin),
          math.max(visualMin.height, ParfaitSpacing.touchMin),
        ),
        child: surface,
      ),
    );
    return expand
        ? button
        : Center(widthFactor: 1, heightFactor: 1, child: button);
  }
}

Widget _loadingOverlay(Widget child, double spinnerSize, Color fg) => Stack(
  alignment: Alignment.center,
  children: [
    DirectOpacity(
      opacity: 0,
      alwaysIncludeSemantics: true,
      child: IgnorePointer(child: child),
    ),
    Positioned.fill(child: Center(child: _buttonSpinner(spinnerSize, fg))),
  ],
);

Widget _buttonSpinner(double size, Color fg) => ParfaitSpinner(
  size: size,
  strokeWidth: 2,
  color: fg,
  trackColor: fg.withValues(alpha: 0.25),
  excludeFromSemantics: true,
);

Widget _loadingSemantics(BuildContext context, bool loading, Widget child) =>
    MergeSemantics(
      child: Semantics(
        value: loading
            ? (context.maybeL10n?.contentLoading ?? 'Loading')
            : null,
        liveRegion: loading ? true : null,
        child: child,
      ),
    );

Widget _pillSurface(
  ParfaitThemeData theme, {
  required bool floating,
  required Color color,
  required Widget child,
}) {
  if (!floating) {
    return ParfaitSurface(
      color: color,
      borderRadius: ParfaitShape.pill,
      child: child,
    );
  }
  return LiquidGlassSurface(
    borderRadius: ParfaitShape.pill,
    opaqueColor: color,
    shadows: theme.isDark
        ? ParfaitElevation.floatingDark
        : ParfaitElevation.floatingLight,
    child: child,
  );
}

/// Shared floating/tonal capsule merging 2+ neighboring top-bar icon actions
/// into one cohesive cluster.
class ParfaitTonalButtonGroup extends StatelessWidget {
  const ParfaitTonalButtonGroup({
    super.key,
    required this.children,
    this.floating = true,
  });

  final List<Widget> children;
  final bool floating;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final theme = ParfaitTheme.of(context);
    final isGlass =
        floating &&
        LiquidGlassSurface.resolveEffectiveMode(context) !=
            GlassMaterialMode.none;
    final color = SurfaceScope.resolveSurface(
      context,
      level: floating ? SurfaceLevel.floating : SurfaceLevel.inset,
    );
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.xs),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
    if (isGlass) {
      return RepaintBoundary(
        child: LiquidGlassGroup(
          child: ParfaitGlassInteractive(
            enabled: true,
            child: _ParfaitGlassPressScope(active: true, child: row),
            builder: (_, pressed, child) => LiquidGlassSurface(
              borderRadius: ParfaitShape.pill,
              style: LiquidGlassStyle.regular(theme.colors),
              opaqueColor: color,
              shadows: ParfaitElevation.none,
              pressed: pressed,
              child: child!,
            ),
          ),
        ),
      );
    }
    return RepaintBoundary(
      child: _pillSurface(theme, floating: floating, color: color, child: row),
    );
  }
}
