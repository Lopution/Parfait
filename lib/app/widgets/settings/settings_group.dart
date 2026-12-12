import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../../motion/removal.dart';
import '../../ui/primitives/parfait_surface.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/theme/surface_scope.dart';
import '../../ui/tokens/parfait_shape.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../master_detail_workspace.dart';
import 'settings_anchor.dart';

/// Inset settings group: optional header, one grouped card of rows, and an
/// optional footnote below (`0` `material_ui`).
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    this.title,
    this.footer,
    this.setting,
    required this.children,
  });

  final SettingsEntry? setting;

  static const double rowGap = ParfaitSpacing.sm;

  final Widget? title;
  final Widget? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final inMasterIndex = MasterDetailIndexScope.isActiveOf(context);
    final title = this.title;
    final footer = this.footer;
    final setting = this.setting;
    final group = Padding(
      padding: inMasterIndex
          ? const EdgeInsets.fromLTRB(
              ParfaitSpacing.sm + ParfaitSpacing.xxs,
              0,
              ParfaitSpacing.sm + ParfaitSpacing.xxs,
              ParfaitSpacing.lg,
            )
          : const EdgeInsets.fromLTRB(
              ParfaitSpacing.lg,
              0,
              ParfaitSpacing.lg,
              ParfaitSpacing.lgPlus,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: inMasterIndex
                  ? const EdgeInsets.fromLTRB(
                      ParfaitSpacing.md,
                      ParfaitSpacing.xs,
                      ParfaitSpacing.md,
                      ParfaitSpacing.xs,
                    )
                  : const EdgeInsets.fromLTRB(
                      ParfaitSpacing.lg,
                      0,
                      ParfaitSpacing.lg,
                      ParfaitSpacing.sm,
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
                inMasterIndex ? ParfaitSpacing.md : ParfaitSpacing.lg,
                ParfaitSpacing.sm,
                inMasterIndex ? ParfaitSpacing.md : ParfaitSpacing.lg,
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
          rows.add(const SizedBox(height: ParfaitSpacing.xxs));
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
            final height = math.max(factor, 0.0) * 0.75;
            if (height == 0) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.lg,
              ),
              child: SizedBox(
                height: height,
                child: ColoredBox(
                  color: ParfaitTheme.colorsOf(context).divider,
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
    final onPaper = SurfaceScope.canvasOf(context) == SurfaceCanvas.grouped;
    final surfaceColor = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.group,
    );
    final side = theme.isDark || onPaper
        ? BorderSide.none
        : BorderSide(color: colors.divider);
    return SurfaceScope(
      level: SurfaceLevel.group,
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
