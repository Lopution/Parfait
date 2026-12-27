import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../../motion/removal.dart';
import '../../ui/containers/parfait_row.dart';
import '../../ui/primitives/parfait_surface.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/theme/surface_scope.dart';
import '../../ui/tokens/parfait_shape.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../master_detail_workspace.dart';
import 'settings_anchor.dart';

const double _kSettingsDividerThickness = 0.75;

/// Inset settings group: optional header, one grouped card of rows, and an
/// optional footnote below (`0` `material_ui`).
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    this.title,
    this.footer,
    this.setting,
    this.horizontalPadding,
    required this.children,
  });

  final SettingsEntry? setting;

  static const double rowGap = ParfaitSpacing.sm;

  final Widget? title;
  final Widget? footer;
  final double? horizontalPadding;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final inMasterIndex = MasterDetailIndexScope.isActiveOf(context);
    final title = this.title;
    final footer = this.footer;
    final setting = this.setting;
    final padH =
        horizontalPadding ??
        (inMasterIndex
            ? ParfaitSpacing.sm + ParfaitSpacing.xxs
            : ParfaitSpacing.lg);
    final textPadH = inMasterIndex ? ParfaitSpacing.md : ParfaitSpacing.lg;
    final group = Padding(
      padding: EdgeInsets.fromLTRB(
        padH,
        0,
        padH,
        inMasterIndex ? ParfaitSpacing.lg : ParfaitSpacing.lgPlus,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                textPadH,
                inMasterIndex ? ParfaitSpacing.xs : 0,
                textPadH,
                inMasterIndex ? ParfaitSpacing.xs : ParfaitSpacing.sm,
              ),
              child: DefaultTextStyle.merge(
                style:
                    (inMasterIndex
                            ? theme.typography.labelMedium
                            : theme.typography.titleSmall)
                        .copyWith(
                          color: colors.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                child: Semantics(header: true, child: title),
              ),
            ),
          if (children.isNotEmpty) _rows(context, inMasterIndex: inMasterIndex),
          if (footer != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                textPadH,
                ParfaitSpacing.sm,
                textPadH,
                0,
              ),
              child: DefaultTextStyle.merge(
                style: theme.typography.bodySmall.copyWith(
                  color: colors.textSecondary,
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
      return _layoutRows(
        context,
        const {},
        inMasterIndex: inMasterIndex,
        animateRemovals: false,
      );
    }
    return ValueListenableBuilder(
      valueListenable: leaving,
      builder: (context, ids, _) => _layoutRows(
        context,
        ids,
        inMasterIndex: inMasterIndex,
        animateRemovals: true,
      ),
    );
  }

  Widget _layoutRows(
    BuildContext context,
    Set<Object> leaving, {
    required bool inMasterIndex,
    required bool animateRemovals,
  }) {
    final motion = inMasterIndex || !animateRemovals
        ? null
        : MotionTokens.springCurve(context, MotionSpring.spatialFast);
    final dividerColor = !inMasterIndex && !animateRemovals
        ? ParfaitTheme.colorsOf(context).divider
        : null;
    final visibleCount = inMasterIndex
        ? 0
        : animateRemovals
        ? children
              .where((c) => !(c is Removable && leaving.contains(c.id)))
              .length
        : children.length;
    final rows = <Widget>[];
    var position = 0;
    for (final child in children) {
      final isLeaving =
          animateRemovals && child is Removable && leaving.contains(child.id);
      if (inMasterIndex) {
        if (!isLeaving && position > 0) {
          rows.add(const SizedBox(height: ParfaitSpacing.xxs));
        }
        rows.add(child);
      } else {
        final BorderRadiusGeometry rowRadius = isLeaving
            ? BorderRadius.zero
            : switch ((position, visibleCount)) {
                (_, 1) => ParfaitShape.group,
                (0, _) => BorderRadius.vertical(
                  top: ParfaitShape.group.topLeft,
                ),
                (final p, final count) when p == count - 1 =>
                  BorderRadius.vertical(bottom: ParfaitShape.group.bottomLeft),
                _ => BorderRadius.zero,
              };
        final scoped = ParfaitRowRadiusScope(
          borderRadius: rowRadius,
          child: child,
        );
        if (animateRemovals) {
          rows.add(
            _Row(
              key: child is Removable ? ValueKey(child.id) : null,
              showDivider: !isLeaving && position > 0,
              motion: motion!,
              child: scoped,
            ),
          );
        } else {
          if (position > 0) {
            rows.add(
              _settingsRowDivider(dividerColor!, _kSettingsDividerThickness),
            );
          }
          rows.add(scoped);
        }
      }
      if (!isLeaving) position++;
    }
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
    return inMasterIndex ? column : SettingsCard(child: column);
  }
}

Widget _settingsRowDivider(Color color, double height) => Padding(
  padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.lg),
  child: SizedBox(
    height: height,
    child: ColoredBox(color: color),
  ),
);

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
          builder: (context, factor, _) {
            final height = math.max(factor, 0.0) * _kSettingsDividerThickness;
            if (height == 0) return const SizedBox.shrink();
            return _settingsRowDivider(
              ParfaitTheme.colorsOf(context).divider,
              height,
            );
          },
        ),
        child,
      ],
    );
  }
}

/// The rounded superellipse card container for a [SettingsGroup] (or an
/// individually lifted reorderable row in `bottom_bar_settings_page.dart`).
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mark = SettingHighlight.maybeOf(context);
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final canvas = SurfaceScope.canvasOf(context);
    final elevated = SurfaceScope.isElevatedOf(context);
    final onPaper =
        canvas == SurfaceCanvas.grouped &&
        SurfaceScope.levelOf(context) == SurfaceLevel.page;
    final surfaceColor = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.group,
    );
    final side = theme.isDark || onPaper
        ? BorderSide.none
        : BorderSide(color: colors.divider);
    return SurfaceScope(
      canvas: canvas,
      level: SurfaceLevel.group,
      elevated: elevated,
      child: ParfaitSurface(
        color: surfaceColor,
        borderRadius: ParfaitShape.group,
        borderSide: side,
        clipContent: true,
        child: mark == null
            ? child
            : SettingMarkOverlay(mark: mark, child: child),
      ),
    );
  }
}
