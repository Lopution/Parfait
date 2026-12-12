import 'package:flutter/widgets.dart';

import '../../icons/ui_icons.dart';
import '../../theme/replica_theme.dart' show ensureReadableAccent;
import '../controls/parfait_button.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Semantic severity for transient [PromptHost] / [ParfaitBannerCard] messages.
enum PromptKind { info, success, warning, error }

/// Pure-widgets non-Material transient notification banner (`0` `material_ui`,
/// `0` direct `PromptHost` coupling).
class ParfaitBannerCard extends StatelessWidget {
  const ParfaitBannerCard({
    super.key,
    required this.message,
    this.kind = PromptKind.info,
    this.actionLabel,
    this.actionDisabled = false,
    this.onAction,
    this.onDismiss,
    this.onSwiped,
    this.dismissDirection = DismissDirection.down,
    this.promptKey,
    this.dismissKey,
    this.compact = false,
  });

  /// Stable key attached to the banner's action button for widget tests.
  static const actionKey = ValueKey<String>('ParfaitBanner.action');

  static const _verticalPadding = 12.0;
  static const _horizontalPadding = ParfaitSpacing.lg;
  static const _actionMargin = ParfaitSpacing.sm;
  static const _actionOverflowThreshold = 0.25;

  final String message;
  final PromptKind kind;
  final String? actionLabel;
  final bool actionDisabled;
  final VoidCallback? onAction;
  final VoidCallback? onDismiss;
  final VoidCallback? onSwiped;
  final DismissDirection dismissDirection;
  final Key? promptKey;
  final Key? dismissKey;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final dark = theme.isDark;

    final (Color? rawTint, IconData? icon) = switch (kind) {
      PromptKind.info => (null, null),
      PromptKind.success => (colors.success, UiIcons.check),
      PromptKind.warning => (colors.warning, UiIcons.warning),
      PromptKind.error => (colors.danger, UiIcons.errorOutline),
    };

    final backgroundColor = colors.textPrimary;
    final foregroundColor = colors.surfaces.pageGallery;
    final tint = rawTint == null
        ? null
        : ensureReadableAccent(rawTint, backgroundColor, goLighter: !dark);
    final actionColor =
        tint ??
        ensureReadableAccent(
          dark ? colors.accentText : colors.accentGraphic,
          backgroundColor,
          goLighter: !dark,
        );

    final contentTextStyle = theme.typography.bodyMedium.copyWith(
      color: foregroundColor,
      fontWeight: FontWeight.w500,
    );

    final messageWidget = Padding(
      padding: EdgeInsets.symmetric(
        vertical: compact
            ? ParfaitSpacing.sm + ParfaitSpacing.xxs
            : _verticalPadding,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null && tint != null) ...[
            Icon(icon, size: 17, color: tint),
            const SizedBox(width: ParfaitSpacing.sm),
          ],
          Expanded(
            child: DefaultTextStyle(
              style: contentTextStyle,
              child: Text(message),
            ),
          ),
        ],
      ),
    );

    final button = actionLabel == null
        ? null
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: _actionMargin),
            child: ParfaitButton.quiet(
              key: actionKey,
              foregroundColor: actionColor,
              compact: true,
              onPressed: actionDisabled ? null : onAction,
              child: Text(actionLabel!),
            ),
          );

    final surface = DefaultTextStyle(
      style: contentTextStyle,
      child: ParfaitSurface(
        color: backgroundColor,
        borderRadius: ParfaitShape.card,
        borderSide: BorderSide(
          color: tint != null
              ? tint.withValues(alpha: dark ? 0.35 : 0.45)
              : (dark ? const Color(0x14000000) : const Color(0x22FFFFFF)),
        ),
        shadows: dark
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.floatingLight,
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: _horizontalPadding,
            end: button == null ? _horizontalPadding : ParfaitSpacing.xs,
          ),
          child: button == null
              ? messageWidget
              : LayoutBuilder(
                  builder: (context, constraints) =>
                      _actionOverflows(
                        context,
                        actionLabel!,
                        constraints.maxWidth,
                      )
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Padding(
                              padding: const EdgeInsetsDirectional.only(
                                end: _horizontalPadding,
                              ),
                              child: messageWidget,
                            ),
                            Padding(
                              padding: const EdgeInsets.only(
                                bottom: _actionMargin,
                              ),
                              child: Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: button,
                              ),
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            Expanded(child: messageWidget),
                            button,
                          ],
                        ),
                ),
        ),
      ),
    );

    return Semantics(
      key: promptKey,
      container: true,
      liveRegion: true,
      onDismiss: onDismiss,
      child: onSwiped == null
          ? surface
          : Dismissible(
              key: dismissKey ?? ValueKey<String>(message),
              direction: dismissDirection,
              resizeDuration: null,
              behavior: HitTestBehavior.deferToChild,
              onDismissed: (_) => onSwiped!(),
              child: surface,
            ),
    );
  }

  bool _actionOverflows(BuildContext context, String label, double width) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: ParfaitTheme.typographyOf(context).labelLarge,
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final actionWidth = painter.width + 2 * _horizontalPadding + _actionMargin;
    painter.dispose();
    return actionWidth / width > _actionOverflowThreshold;
  }
}

/// Top-right desktop banner stack for concurrent non-replacing notifications
/// (`maxVisible <= 3`).
class ParfaitBannerStack extends StatelessWidget {
  const ParfaitBannerStack({
    super.key,
    required this.children,
    required this.safePadding,
  });

  static const double maxWidth = 360.0;

  final List<Widget> children;
  final EdgeInsets safePadding;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return PositionedDirectional(
      top: safePadding.top + ParfaitSpacing.lg,
      end: safePadding.right + ParfaitSpacing.lg,
      width: maxWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: ParfaitSpacing.sm),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// Inline status banner replacing Material `MaterialBanner` (`0` `material_ui`).
class ParfaitInlineBanner extends StatelessWidget {
  const ParfaitInlineBanner({
    super.key,
    this.leading,
    required this.content,
    this.actions = const <Widget>[],
  });

  final Widget? leading;
  final Widget content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaces.group,
        border: Border(bottom: BorderSide(color: colors.divider)),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          ParfaitSpacing.lg,
          ParfaitSpacing.xs,
          ParfaitSpacing.xs,
          ParfaitSpacing.xs,
        ),
        child: Row(
          children: [
            if (leading != null) ...[
              IconTheme.merge(
                data: IconThemeData(color: colors.textSecondary, size: 20),
                child: leading!,
              ),
              const SizedBox(width: ParfaitSpacing.md),
            ],
            Expanded(child: content),
            ...actions,
          ],
        ),
      ),
    );
  }
}
