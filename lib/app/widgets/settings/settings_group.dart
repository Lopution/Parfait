import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../motion/motion_tokens.dart';
import '../../motion/removal.dart';
import '../../theme/func_semantic_tokens.dart';
import '../master_detail_workspace.dart';
import 'settings_anchor.dart';

/// Inset settings group: optional header, one grouped card of rows, and an
/// optional footnote below.
///
/// Non-empty rows sit inside a single [SettingsCard] separated by 1dp inset
/// hairlines so stacked controls read as one calm list rather than isolated
/// slabs. A composite control (a slider block) remains a single child row. The
/// group's bottom padding ([FuncSpacing.xl]) separates groups.
///
/// Under a [RemovalScope], a [Removable] row whose exit is playing no
/// longer counts: the hairline above it closes as the exit starts, animated on
/// the same spring as the row's collapse, so nothing jumps when the data
/// drops the row.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    this.title,
    this.footer,
    this.setting,
    required this.children,
  });

  /// The catalog entry this group is the place of (settings search): a
  /// choice group, or a block whose rows only exist in some states. When
  /// the search reveals it, every row takes the mark.
  final SettingsEntry? setting;

  /// Space between two rows of one group.
  static const double rowGap = FuncSpacing.sm;

  /// Section heading, rendered as a semantics header in onSurfaceVariant.
  /// A whole row (title + action button) is allowed — only its text picks up
  /// the heading style.
  final Widget? title;

  /// Explanatory text below the rows ("先看行，再看说明").
  final Widget? footer;

  /// The group's rows. An empty list skips the container — title and footer
  /// still render (an empty mute section reads as its heading only).
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final inMasterIndex = MasterDetailIndexScope.isActiveOf(context);
    final title = this.title;
    final footer = this.footer;
    final setting = this.setting;
    final group = Padding(
      padding: inMasterIndex
          ? const EdgeInsets.fromLTRB(
              FuncSpacing.sm + FuncSpacing.xxs,
              0,
              FuncSpacing.sm + FuncSpacing.xxs,
              FuncSpacing.lg,
            )
          : const EdgeInsets.fromLTRB(
              FuncSpacing.lg,
              0,
              FuncSpacing.lg,
              FuncSpacing.xl,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: inMasterIndex
                  ? const EdgeInsets.fromLTRB(
                      FuncSpacing.md,
                      FuncSpacing.xs,
                      FuncSpacing.md,
                      FuncSpacing.xs,
                    )
                  : const EdgeInsets.fromLTRB(
                      FuncSpacing.lg,
                      0,
                      FuncSpacing.lg,
                      FuncSpacing.sm,
                    ),
              child: DefaultTextStyle.merge(
                style:
                    (inMasterIndex
                            ? theme.textTheme.labelMedium
                            : theme.textTheme.titleSmall)
                        ?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                child: Semantics(header: true, child: title),
              ),
            ),
          if (children.isNotEmpty) _rows(context, inMasterIndex: inMasterIndex),
          if (footer != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                inMasterIndex ? FuncSpacing.md : FuncSpacing.lg,
                FuncSpacing.sm,
                inMasterIndex ? FuncSpacing.md : FuncSpacing.lg,
                0,
              ),
              child: DefaultTextStyle.merge(
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                child: footer,
              ),
            ),
        ],
      ),
    );
    if (setting == null) return group;
    return SettingAnchor(entry: setting, paintsMark: false, child: group);
  }

  Widget _rows(BuildContext context, {required bool inMasterIndex}) {
    final leaving = RemovalScope.maybeOf(context)?.leaving;
    if (leaving == null) {
      return _layoutRows(context, const {}, inMasterIndex: inMasterIndex);
    }
    return ValueListenableBuilder(
      valueListenable: leaving,
      builder: (context, ids, _) =>
          _layoutRows(context, ids, inMasterIndex: inMasterIndex),
    );
  }

  Widget _layoutRows(
    BuildContext context,
    Set<Object> leaving, {
    required bool inMasterIndex,
  }) {
    if (inMasterIndex) {
      final rows = <Widget>[];
      var position = 0;
      for (final child in children) {
        final isLeaving = child is Removable && leaving.contains(child.id);
        if (!isLeaving && position > 0) {
          rows.add(const SizedBox(height: FuncSpacing.xxs));
        }
        rows.add(child);
        if (!isLeaving) position++;
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      );
    }
    final motion = MotionTokens.springCurve(context, MotionSpring.spatialFast);
    final rows = <Widget>[];
    var position = 0;
    for (final child in children) {
      final key = child is Removable ? ValueKey(child.id) : null;
      // A leaving row's hairline closes with it as it collapses.
      final isLeaving = child is Removable && leaving.contains(child.id);
      rows.add(
        _Row(
          key: key,
          showDivider: !isLeaving && position > 0,
          motion: motion,
          child: child,
        ),
      );
      if (!isLeaving) position++;
    }
    return SettingsCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      ),
    );
  }
}

/// One row of a [SettingsGroup] and the inset 1dp hairline above it. The
/// separator animates on [motion] when the group reshapes.
class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.showDivider,
    required this.motion,
    required this.child,
  });

  final bool showDivider;
  final (Duration, Curve) motion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final (duration, curve) = motion;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TweenAnimationBuilder<double>(
          tween: Tween<double>(end: showDivider ? 1.0 : 0.0),
          duration: duration,
          curve: curve,
          // The spring curve can land a hair past its end: clamp below zero.
          builder: (context, factor, _) {
            final height = math.max(factor, 0.0);
            if (height == 0) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsetsDirectional.only(start: FuncSpacing.lg),
              child: SizedBox(
                height: height,
                child: ColoredBox(
                  color: FuncSemanticTokens.of(context).neutralHairline,
                ),
              ),
            );
          },
        ),
        child,
      ],
    );
  }
}

/// Marks a settings or Me page surface whose light-mode canvas sits on
/// `surfaceContainerLow` so [SettingsCard] renders as a borderless pure-white
/// superellipse card (`SET-01`) rather than a hairline-outlined card.
class SettingsPaperScope extends InheritedWidget {
  const SettingsPaperScope({super.key, required super.child});

  static bool isActiveOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsPaperScope>() != null;

  @override
  bool updateShouldNotify(SettingsPaperScope oldWidget) => false;
}

/// The rounded superellipse card container for a [SettingsGroup] (or an
/// individually lifted reorderable row in `bottom_bar_settings_page.dart`).
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mark = SettingHighlight.maybeOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final onPaper = SettingsPaperScope.isActiveOf(context);
    final hairline = FuncSemanticTokens.of(context).neutralHairline;
    final surfaceColor = dark
        ? colors.surfaceContainer
        : colors.surfaceContainerLowest;
    final side = dark || onPaper
        ? BorderSide.none
        : BorderSide(color: hairline);
    return Material(
      color: surfaceColor,
      shape: RoundedSuperellipseBorder(
        borderRadius: FuncShape.panel,
        side: side,
      ),
      // Ink stays inside its own card.
      clipBehavior: Clip.antiAlias,
      child: mark == null
          ? child
          : SettingMarkOverlay(mark: mark, child: child),
    );
  }
}
