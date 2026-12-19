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

    final bg = colors.textPrimary;
    final fg = colors.surfaces.pageGallery;
    final tint = rawTint == null
        ? null
        : ensureReadableAccent(rawTint, bg, goLighter: !dark);
    final actionColor =
        tint ??
        ensureReadableAccent(
          dark ? colors.accentText : colors.accentGraphic,
          bg,
          goLighter: !dark,
        );
    final messageWidget = Padding(
      padding: EdgeInsets.symmetric(
        vertical: compact
            ? ParfaitSpacing.sm + ParfaitSpacing.xxs
            : ParfaitSpacing.md,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: ParfaitSpacing.sm,
        children: [
          if (icon != null && tint != null) Icon(icon, size: 17, color: tint),
          Expanded(child: Text(message)),
        ],
      ),
    );
    final button = actionLabel == null
        ? null
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.sm),
            child: ParfaitButton.quiet(
              key: actionKey,
              foregroundColor: actionColor,
              compact: true,
              onPressed: actionDisabled ? null : onAction,
              child: Text(actionLabel!),
            ),
          );
    final surface = DefaultTextStyle(
      style: theme.typography.bodyMedium.copyWith(
        color: fg,
        fontWeight: FontWeight.w500,
      ),
      child: ParfaitSurface(
        color: bg,
        borderRadius: ParfaitShape.card,
        borderSide: BorderSide(
          color: tint != null
              ? tint.withValues(alpha: dark ? 0.35 : 0.45)
              : (dark ? const Color(0x14000000) : const Color(0x22FFFFFF)),
        ),
        shadows: dark
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.floatingLight,
        padding: EdgeInsetsDirectional.only(
          start: ParfaitSpacing.lg,
          end: button == null ? ParfaitSpacing.lg : ParfaitSpacing.xs,
        ),
        child: _buildCardBody(context, messageWidget, button),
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

  Widget _buildCardBody(
    BuildContext context,
    Widget messageWidget,
    Widget? button,
  ) {
    if (button == null) return messageWidget;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!_actionOverflows(context, actionLabel!, constraints.maxWidth)) {
          return Row(
            children: [
              Expanded(child: messageWidget),
              button,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: ParfaitSpacing.lg),
              child: messageWidget,
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: ParfaitSpacing.sm),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: button,
              ),
            ),
          ],
        );
      },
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
    final actionWidth =
        painter.width + 2 * ParfaitSpacing.lg + ParfaitSpacing.sm;
    painter.dispose();
    return actionWidth / width > 0.42 || (width - actionWidth) < 120;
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
        spacing: ParfaitSpacing.sm,
        children: children,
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
    this.kind = PromptKind.info,
    this.liveRegion,
  });

  final Widget? leading;
  final Widget content;
  final List<Widget> actions;
  final PromptKind kind;
  final bool? liveRegion;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final leadingColor = switch (kind) {
      PromptKind.info => colors.textSecondary,
      PromptKind.success => colors.success,
      PromptKind.warning => colors.warning,
      PromptKind.error => colors.danger,
    };
    final messageRow = Row(
      spacing: ParfaitSpacing.md,
      children: [
        if (leading != null)
          IconTheme.merge(
            data: IconThemeData(color: leadingColor, size: 20),
            child: leading!,
          ),
        Expanded(child: content),
      ],
    );
    final body = actions.isEmpty
        ? messageRow
        : LayoutBuilder(
            builder: (c, box) => _layoutWithActions(c, box, messageRow),
          );
    final banner = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaces.group,
        border: Border(bottom: BorderSide(color: colors.divider)),
      ),
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          ParfaitSpacing.lg,
          ParfaitSpacing.xs,
          actions.isEmpty ? ParfaitSpacing.lg : ParfaitSpacing.xs,
          ParfaitSpacing.xs,
        ),
        child: body,
      ),
    );
    final announce =
        liveRegion ?? (kind == PromptKind.error || kind == PromptKind.warning);
    return announce
        ? Semantics(container: true, liveRegion: true, child: banner)
        : banner;
  }

  Widget _layoutWithActions(
    BuildContext context,
    BoxConstraints constraints,
    Widget messageRow,
  ) {
    final stack =
        constraints.maxWidth < 360 ||
        MediaQuery.textScalerOf(context).scale(14) / 14 >= 1.25;
    return !stack
        ? Row(
            children: [
              Expanded(child: messageRow),
              ...actions,
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  end: ParfaitSpacing.md,
                ),
                child: messageRow,
              ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: ParfaitSpacing.xs,
                  runSpacing: ParfaitSpacing.xs,
                  children: actions,
                ),
              ),
            ],
          );
  }
}
