import 'dart:async' show unawaited;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/app_settings.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../l10n/context.dart';
import '../../haptics/app_haptics.dart';
import '../../icons/app_icons.dart';
import '../../layout/app_breakpoints.dart';
import '../../navigation/home_shell_metrics.dart';
import '../../ui/controls/parfait_filter_button.dart';
import '../../ui/primitives/parfait_tooltip.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../../window/desktop_command_bar_scope.dart';
import '../app_menu_button.dart';
import '../settings/persist_settings.dart';
import 'desktop_inspector_scope.dart';

/// Shared desktop gallery header controls backed by [ParfaitFilterButton]
/// (`0` `material_ui`).
class DesktopGalleryControls extends ConsumerWidget {
  const DesktopGalleryControls({
    super.key,
    this.visible = true,
    this.reserveSpaceWhenHidden = false,
  });

  final bool visible;

  /// Reserves the exact width of the visible controls when [visible] is false
  /// so adjacent tabbed headers never shift across illust/novel/user tabs.
  /// Leave false on non-tabbed pages so hidden controls do not truncate titles.
  final bool reserveSpaceWhenHidden;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if ((!visible && !reserveSpaceWhenHidden) ||
        !DesktopCommandBarScope.isActiveOf(context)) {
      return const SizedBox.shrink();
    }
    final width = HomeShellChrome.contentSizeOf(context).width;
    final showDensity = width >= AppBreakpoints.medium;
    final showDetailMode = width >= desktopInspectorHostMinWidth;
    if (!showDensity && !showDetailMode) {
      return const SizedBox.shrink();
    }

    final l10n = context.l10n;
    String detailModeLabel(DesktopDetailMode mode) => switch (mode) {
      DesktopDetailMode.modal => l10n.desktopDetailModeModal,
      DesktopDetailMode.inspector => l10n.desktopDetailModeInspector,
    };
    String densityLabel(FeedDensity value) => switch (value) {
      FeedDensity.comfortable => l10n.feedDensityComfortable,
      FeedDensity.standard => l10n.feedDensityStandard,
      FeedDensity.compact => l10n.feedDensityCompact,
    };

    final detailMinWidth = showDetailMode
        ? ParfaitFilterButton.measureMinWidth(context, [
            for (final m in DesktopDetailMode.values) detailModeLabel(m),
          ], hasLeadingIcon: true)
        : 0.0;
    final densityMinWidth = showDensity
        ? ParfaitFilterButton.measureMinWidth(context, [
            for (final d in FeedDensity.values) densityLabel(d),
          ], hasLeadingIcon: true)
        : 0.0;

    if (!visible) {
      // Reserve the exact action-bar span across non-gallery tabs (novel/user)
      // so the adjacent AppTopBar ParfaitTabBar never resizes or shifts.
      final reservedWidth =
          ParfaitSpacing.xs * 2 +
          detailMinWidth +
          (showDetailMode && showDensity ? ParfaitSpacing.sm : 0.0) +
          densityMinWidth;
      return SizedBox(width: reservedWidth);
    }

    final detailMode = ref.watch(desktopDetailModeProvider);
    final density = ref.watch(feedDensityProvider);

    IconData detailModeIcon(DesktopDetailMode mode) => switch (mode) {
      DesktopDetailMode.modal => AppIcons.externalLink,
      DesktopDetailMode.inspector => AppIcons.inspectorSidebar,
    };

    IconData densityIcon(FeedDensity value) => switch (value) {
      FeedDensity.comfortable => AppIcons.layoutComfortable,
      FeedDensity.standard => AppIcons.layoutStandard,
      FeedDensity.compact => AppIcons.layoutCompact,
    };

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.xs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDetailMode)
            _GalleryMenuControl<DesktopDetailMode>(
              buttonKey: const Key('desktop-detail-mode-menu'),
              tooltip: l10n.desktopDetailMode,
              currentLabel: detailModeLabel(detailMode),
              icon: detailModeIcon(detailMode),
              minWidth: detailMinWidth,
              value: detailMode,
              entries: [
                for (final mode in DesktopDetailMode.values)
                  AppMenuEntry(
                    value: mode,
                    label: detailModeLabel(mode),
                    icon: detailModeIcon(mode),
                    checked: mode == detailMode,
                  ),
              ],
              onSelected: (next) {
                unawaited(
                  persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .patch((s) => s.copyWith(desktopDetailMode: next)),
                  ),
                );
              },
            ),
          if (showDetailMode && showDensity)
            const SizedBox(width: ParfaitSpacing.sm),
          if (showDensity)
            _GalleryMenuControl<FeedDensity>(
              buttonKey: const Key('feed-density-menu'),
              tooltip: l10n.feedDensity,
              currentLabel: densityLabel(density),
              icon: densityIcon(density),
              minWidth: densityMinWidth,
              value: density,
              entries: [
                for (final item in FeedDensity.values)
                  AppMenuEntry(
                    value: item,
                    label: densityLabel(item),
                    icon: densityIcon(item),
                    checked: item == density,
                  ),
              ],
              onSelected: (next) {
                unawaited(
                  persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .patch((s) => s.copyWith(feedDensity: next)),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

class _GalleryMenuControl<T> extends StatelessWidget {
  const _GalleryMenuControl({
    required this.buttonKey,
    required this.tooltip,
    required this.currentLabel,
    required this.icon,
    required this.minWidth,
    required this.value,
    required this.entries,
    required this.onSelected,
  });

  final Key buttonKey;
  final String tooltip;
  final String currentLabel;
  final IconData icon;
  final double minWidth;
  final T value;
  final List<AppMenuEntry<T>> entries;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return AppMenuButton<T>(
      edge: AppMenuEdge.end,
      entries: entries,
      onSelected: (_, next) {
        if (next == value) return;
        AppHaptics.select();
        onSelected(next);
      },
      anchorBuilder: (context, toggle) => ParfaitTooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: ParfaitFilterButton(
          key: buttonKey,
          label: currentLabel,
          leadingIcon: icon,
          minWidth: minWidth,
          semanticLabel: '$tooltip: $currentLabel',
          onPressed: toggle,
        ),
      ),
    );
  }
}
