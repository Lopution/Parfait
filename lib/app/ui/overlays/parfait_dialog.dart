import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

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

    return ParfaitSurface(
      color: bg,
      borderRadius: ParfaitShape.dialog,
      borderSide: side,
      shadows: ParfaitElevation.dialogFor(resolvedBrightness),
      clipContent: true,
      child: bodyColumn,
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
