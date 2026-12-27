import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../motion/motion_tokens.dart';
import '../glass/liquid_glass_surface.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

const double _dialogPressGrowth = 4.0;
const double _dialogPressPull = 3.0;
const double _dialogSlideShare = 0.04;
const double _dialogMinScale = 0.94;

/// Marks descendants inside a glass [ParfaitDialog] whose whole panel drives
/// [ElasticPress], so inner [ParfaitButton]s disable conflicting `scaleOnPress`.
class ParfaitDialogGlassScope extends InheritedWidget {
  const ParfaitDialogGlassScope({
    super.key,
    required this.active,
    required super.child,
  });

  final bool active;

  static bool isActiveOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ParfaitDialogGlassScope>()
          ?.active ??
      false;

  @override
  bool updateShouldNotify(ParfaitDialogGlassScope oldWidget) =>
      active != oldWidget.active;
}

/// Native Parfait continuous-superellipse modal dialog shell (`0` `material_ui`).
///
/// Wraps its body in `SurfaceScope(level: SurfaceLevel.floating, elevated: true)`
/// so dark/OLED inputs and cards inside dialogs lift automatically by +1 tier.
class ParfaitDialog extends StatelessWidget {
  const ParfaitDialog({
    super.key,
    this.backgroundColor,
    this.brightness,
    this.titleStyle,
    this.bodyStyle,
    this.borderSide,
    this.title,
    this.content,
    this.actions,
    this.scrollable = false,
    this.contentWrapper,
  });

  final Color? backgroundColor;
  final Brightness? brightness;
  final TextStyle? titleStyle;
  final TextStyle? bodyStyle;
  final BorderSide? borderSide;
  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;
  final bool scrollable;

  /// Optional wrapper around the inner body (used during transition to
  /// provide an inner transparent `Material` for legacy dialog children).
  final Widget Function(BuildContext context, Widget child)? contentWrapper;

  Widget _buildSurface(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final resolvedBrightness = brightness ?? theme.brightness;
    final isDark = resolvedBrightness == Brightness.dark;
    final bg =
        backgroundColor ??
        SurfaceScope.resolveSurface(context, level: SurfaceLevel.floating);
    final side =
        borderSide ??
        BorderSide(
          color: isDark ? colors.specularBorder : colors.neutralHairline,
        );
    final resolvedTitleStyle =
        titleStyle ??
        theme.typography.titleMedium.copyWith(color: colors.textPrimary);
    final resolvedBodyStyle =
        bodyStyle ??
        theme.typography.bodyMedium.copyWith(color: colors.textSecondary);
    final styledTitle = title == null
        ? null
        : DefaultTextStyle.merge(style: resolvedTitleStyle, child: title!);
    final styledContent = content == null
        ? null
        : DefaultTextStyle.merge(style: resolvedBodyStyle, child: content!);

    Widget bodyColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (scrollable)
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ?styledTitle,
                  if (styledTitle != null && styledContent != null)
                    const SizedBox(height: ParfaitSpacing.sm),
                  ?styledContent,
                ],
              ),
            ),
          )
        else ...[
          ?styledTitle,
          if (styledTitle != null && styledContent != null)
            const SizedBox(height: ParfaitSpacing.sm),
          if (styledContent != null)
            Flexible(child: SingleChildScrollView(child: styledContent)),
        ],
        if (actions != null && actions!.isNotEmpty) ...[
          const SizedBox(height: ParfaitSpacing.lg),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: ParfaitSpacing.sm,
            overflowSpacing: ParfaitSpacing.sm,
            children: actions!,
          ),
        ],
      ],
    );

    bodyColumn = DefaultTextStyle(
      style: resolvedBodyStyle,
      child: Padding(padding: ParfaitSpacing.dialogPadding, child: bodyColumn),
    );
    if (contentWrapper != null) {
      bodyColumn = contentWrapper!(context, bodyColumn);
    }

    final isGlass =
        LiquidGlassSurface.resolveEffectiveMode(context) !=
        GlassMaterialMode.none;
    if (!isGlass) {
      return ParfaitSurface(
        color: bg,
        borderRadius: ParfaitShape.dialog,
        borderSide: side,
        shadows: ParfaitElevation.dialogFor(resolvedBrightness),
        clipContent: true,
        child: bodyColumn,
      );
    }
    return ElasticPress(
      pullPastEdges: true,
      maxGrowth: _dialogPressGrowth,
      maxPull: _dialogPressPull,
      child: _AlertGlassCard(
        style: LiquidGlassStyle.alert(colors),
        rim: LiquidGlassRim.alert(colors),
        shadows: glassMenuShadows(colors),
        child: ClipRSuperellipse(
          borderRadius: ParfaitShape.dialog,
          child: ParfaitDialogGlassScope(active: true, child: bodyColumn),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedPadding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    duration: MotionTokens.resolve(context, MotionTokens.stateFade),
    curve: MotionTokens.stateFadeCurve,
    child: MediaQuery.removeViewInsets(
      context: context,
      removeBottom: true,
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: ParfaitSpacing.allLg,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 280, maxWidth: 460),
              child: SurfaceScope(
                canvas: SurfaceScope.canvasOf(context),
                level: SurfaceLevel.floating,
                elevated: true,
                child: Builder(builder: _buildSurface),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _AlertGlassCard extends SingleChildRenderObjectWidget {
  const _AlertGlassCard({
    required this.style,
    required this.rim,
    required this.shadows,
    super.child,
  });

  final LiquidGlassStyle style;
  final LiquidGlassRim rim;
  final List<BoxShadow> shadows;

  @override
  _RenderAlertGlassCard createRenderObject(BuildContext context) =>
      _RenderAlertGlassCard(style, rim, shadows);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderAlertGlassCard renderObject,
  ) {
    renderObject
      ..style = style
      ..rim = rim
      ..shadows = shadows;
  }
}

class _RenderAlertGlassCard extends RenderProxyBox {
  _RenderAlertGlassCard(this._style, this._rim, this._shadows);

  late final _pane = LiquidGlassPane(markNeedsPaint);

  LiquidGlassStyle _style;
  set style(LiquidGlassStyle value) {
    if (value == _style) return;
    _style = value;
    markNeedsPaint();
  }

  LiquidGlassRim _rim;
  set rim(LiquidGlassRim value) {
    if (value == _rim) return;
    _rim = value;
    markNeedsPaint();
  }

  List<BoxShadow> _shadows;
  set shadows(List<BoxShadow> value) {
    if (listEquals(value, _shadows)) return;
    _shadows = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void dispose() {
    _pane.dispose();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) {
      _pane.clear();
    } else {
      final rect = offset & size;
      final halfW = size.width * 0.5;
      final halfH = size.height * 0.5;
      final pressScale =
          1.0 +
          ElasticPress.growthOf(
            size.longestSide,
            maxGrowth: _dialogPressGrowth,
          );
      final targetHalfW = halfW * pressScale + _dialogPressPull;
      final targetHalfH =
          halfH * pressScale +
          _dialogPressPull +
          size.height * _dialogSlideShare;
      final padX = math.max(
        _dialogPressGrowth + _dialogPressPull,
        targetHalfW / _dialogMinScale - halfW,
      );
      final padY = math.max(
        _dialogPressGrowth + _dialogPressPull,
        targetHalfH / _dialogMinScale - halfH,
      );
      _pane.paint(
        context,
        rect,
        shape: LiquidGlassCorners(
          ParfaitShape.dialog,
          shadows: _shadows,
          rim: _rim,
        ),
        style: _style,
        hold: Rect.fromLTRB(
          rect.left - padX,
          rect.top - padY,
          rect.right + padX,
          rect.bottom + padY,
        ),
        steadyFrost: true,
      );
      _rim.paintLine(context.canvas, rect, ParfaitShape.dialog.topLeft.x);
    }
    super.paint(context, offset);
  }
}
