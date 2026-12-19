import 'dart:async' show unawaited;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/widgets.dart';

import '../../core/settings/app_settings.dart' show AppThemeMode;
import '../../l10n/context.dart';
import '../icons/app_icons.dart';
import '../icons/ui_icons.dart';
import '../layout/form_factor.dart';
import '../motion/motion_tokens.dart';
import '../ui/ui.dart';
import '../window/desktop_command_bar_scope.dart';
import '../window/desktop_title_bar.dart';
import 'download_count_pill.dart';
import 'fit_label.dart';
import 'func_bottom_nav.dart';
import 'smooth_wheel_scroll.dart';

/// The shell's side rail on larger screens: destinations from the top, a short
/// rule, then bookmarks/downloads shortcuts, and (under `DesktopCommandBarScope`)
/// bottom theme/settings controls. Collapsed ([width]) is used on touch tablets
/// until toggled open; expanded ([expandedWidth]) is always used on PCs from
/// 600dp wide and on large touch screens when expanded.
///
/// Keeps navigation items and the collapse toggle mounted across [expanded]
/// transitions so keyboard and accessibility focus stay intact while the host
/// animates width smoothly.
///
/// The destinations read as tabs ("Recommended, tab 1 of 5"), as on the bottom
/// bar; the shortcuts are plain buttons outside that group.
class ShellRail extends StatefulWidget {
  const ShellRail({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
    required this.form,
    required this.expanded,
    required this.onToggle,
    this.onBookmarks,
    this.onDownloads,
    this.onSettings,
    this.bookmarksSelected = false,
    this.downloadsSelected = false,
    this.settingsSelected = false,
    this.onToggleTheme,
    this.themeMode,
    this.isDarkMode,
    this.canToggle,
  });

  final List<FuncBottomNavDestination> destinations;

  /// Null while the page on screen belongs to a destination off the bar.
  final int? selectedIndex;
  final ValueChanged<int> onSelected;
  final FormFactor form;
  final bool expanded;

  /// Opens or closes the rail; shown on large touch layouts.
  final VoidCallback onToggle;
  final VoidCallback? onBookmarks;
  final VoidCallback? onDownloads;
  final VoidCallback? onSettings;
  final bool bookmarksSelected;
  final bool downloadsSelected;
  final bool settingsSelected;
  final VoidCallback? onToggleTheme;
  final AppThemeMode? themeMode;
  final bool? isDarkMode;
  final bool? canToggle;

  static const double width = 74;
  static const double expandedWidth = 204;

  static const double _headerHeight = 44;
  static const double _itemWidth = 68;
  static const double _compactHorizontalPadding = ParfaitSpacing.xxs;
  static const double _itemMinHeight = 52;
  static const double _rowHeight = ParfaitSpacing.touchMin;
  static const double _ruleWidth = 36;
  static const double _iconSize = 20;
  static const _itemShape = RoundedSuperellipseBorder(
    borderRadius: ParfaitShape.control,
  );
  static const double _panelHorizontalPadding =
      ParfaitSpacing.sm + ParfaitSpacing.xxs;
  static const double _rowStartPadding = ParfaitSpacing.md + ParfaitSpacing.xxs;
  static const double _rowEndPadding = ParfaitSpacing.md;
  static const double _panelSlotWidth =
      expandedWidth -
      2 * _panelHorizontalPadding -
      _rowStartPadding -
      _rowEndPadding -
      _iconSize -
      ParfaitSpacing.md;

  @override
  State<ShellRail> createState() => _ShellRailState();
}

class _ShellRailState extends State<ShellRail>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  late final AnimationController _modeFade = AnimationController(
    vsync: this,
    value: 1.0,
  );

  @override
  void didUpdateWidget(ShellRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    final duration = MotionTokens.resolve(context, MotionTokens.chrome);
    if (duration == Duration.zero) {
      _modeFade.value = 1.0;
    } else {
      _modeFade.duration = duration;
      unawaited(_modeFade.forward(from: 0.35));
    }
  }

  @override
  void dispose() {
    _modeFade.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textDirection = Directionality.of(context);
    final rtl = textDirection == TextDirection.rtl;
    final chrome = DesktopChromeMetrics.maybeOf(context);
    final expanded = widget.expanded;
    final targetWidth = expanded ? ShellRail.expandedWidth : ShellRail.width;
    return ParfaitDesktopSidebarSurface(
      child: SizedBox(
        width: targetWidth,
        child: ClipRect(
          child: SafeArea(
            left: !rtl,
            right: rtl,
            minimum: chrome?.topSafePadding ?? EdgeInsets.zero,
            // The labels stop growing past the bottom bar's 1.3 ceiling.
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.3,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final innerMinHeight =
                      (constraints.maxHeight - ParfaitSpacing.sm * 2).clamp(
                        0.0,
                        double.infinity,
                      );
                  return SmoothWheelScroll(
                    controller: _scrollController,
                    builder: (context, controller, physics) =>
                        SingleChildScrollView(
                          controller: controller,
                          physics: physics,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: constraints.maxWidth,
                              minHeight: constraints.maxHeight,
                            ),
                            child: OverflowBox(
                              alignment: AlignmentDirectional.topStart,
                              minWidth: targetWidth,
                              maxWidth: targetWidth,
                              fit: OverflowBoxFit.deferToChild,
                              child: FadeTransition(
                                opacity: _modeFade,
                                alwaysIncludeSemantics: true,
                                child: Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: expanded
                                        ? ShellRail._panelHorizontalPadding
                                        : 0,
                                    vertical: ParfaitSpacing.sm,
                                  ),
                                  child: _buildContent(
                                    context,
                                    minHeight: innerMinHeight,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The label style of an entry, selected or not, over the ambient one so
  /// the app's font carries through.
  TextStyle _labelStyle(BuildContext context, {required bool selected}) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    return theme.typography.labelMedium.copyWith(
      color: selected ? colors.accentText : colors.textSecondary,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
    );
  }

  TextStyle _compactLabelStyle(BuildContext context, {required bool selected}) {
    final base = _labelStyle(context, selected: selected);
    final compactSize = ParfaitTheme.of(context).typography.labelSmall.fontSize;
    if (compactSize == null) return base;
    final baseSize = base.fontSize;
    return base.copyWith(
      fontSize: baseSize == null || baseSize > compactSize
          ? compactSize
          : baseSize,
    );
  }

  TextStyle _panelLabelStyle(BuildContext context, {required bool selected}) =>
      _labelStyle(context, selected: selected).copyWith(
        fontSize: ParfaitTheme.of(context).typography.labelLarge.fontSize,
      );

  Color _iconColor(BuildContext context, {required bool selected}) {
    final colors = ParfaitTheme.colorsOf(context);
    return selected ? colors.accentGraphic : colors.textSecondary;
  }

  ({IconData icon, String label}) _themeToggleInfo(BuildContext context) {
    final l10n = context.l10n;
    final isDarkMode = widget.isDarkMode;
    final resolved =
        widget.themeMode ??
        (isDarkMode == null
            ? (ParfaitTheme.of(context).brightness == Brightness.dark
                  ? AppThemeMode.dark
                  : AppThemeMode.light)
            : (isDarkMode ? AppThemeMode.dark : AppThemeMode.light));
    final (icon, modeName) = switch (resolved) {
      AppThemeMode.light => (AppIcons.sun, l10n.light),
      AppThemeMode.dark => (AppIcons.moon, l10n.dark),
      AppThemeMode.system => (UiIcons.devices, l10n.system),
    };
    return (icon: icon, label: l10n.labelValue(l10n.themeSettings, modeName));
  }

  Widget _buildContent(BuildContext context, {required double minHeight}) {
    final l10n = context.l10n;
    final colors = ParfaitTheme.colorsOf(context);
    final expanded = widget.expanded;
    final size = MediaQuery.sizeOf(context);
    final toggleable =
        widget.canToggle ??
        widget.form.canToggleRail(size.width, height: size.height);
    final hideHeader = DesktopCommandBarScope.isActiveOf(context);
    final themeInfo = _themeToggleInfo(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final fitStyle = LabelFit.paintedStyle(
      context,
      expanded
          ? _panelLabelStyle(context, selected: true)
          : _compactLabelStyle(context, selected: true),
    );
    final slotWidth = expanded
        ? ShellRail._panelSlotWidth
        : ShellRail._itemWidth - 2 * ShellRail._compactHorizontalPadding;
    LabelFit fitFor(List<String> labels) => LabelFit.group(
      labels: labels,
      style: fitStyle,
      textScaler: textScaler,
      textDirection: textDirection,
      slotWidth: slotWidth,
      locale: locale,
    );
    final fit = fitFor([
      for (final d in widget.destinations) d.label,
      if (!expanded || widget.onBookmarks != null) l10n.railBookmarks,
      if (!expanded || widget.onDownloads != null) l10n.railDownloads,
      if (expanded && hideHeader && widget.onSettings != null)
        l10n.settingsTitle,
    ]);
    final themeFit = expanded && hideHeader && widget.onToggleTheme != null
        ? fitFor([
            for (final m in [l10n.light, l10n.dark, l10n.system])
              l10n.labelValue(l10n.themeSettings, m),
          ])
        : fit;

    Widget entry({
      Key? key,
      required IconData icon,
      required String label,
      required bool selected,
      bool? selectedSemantics,
      LabelFit? rowFit,
      Widget? trailing,
      bool downloadBadge = false,
      required VoidCallback onTap,
    }) => _RailEntry(
      key: key,
      selected: selected,
      selectedSemantics: selectedSemantics,
      onTap: onTap,
      shape: ShellRail._itemShape,
      child: expanded
          ? SizedBox(
              height: widget.form == FormFactor.pc ? 36 : ShellRail._rowHeight,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: ShellRail._rowStartPadding,
                  end: ShellRail._rowEndPadding,
                ),
                child: Row(
                  children: [
                    Icon(
                      icon,
                      size: ShellRail._iconSize,
                      color: _iconColor(context, selected: selected),
                    ),
                    const SizedBox(width: ParfaitSpacing.md),
                    Expanded(
                      child: FitLabel(
                        label,
                        fit: rowFit ?? fit,
                        textAlign: TextAlign.start,
                        style: _panelLabelStyle(context, selected: selected),
                      ),
                    ),
                    ?trailing,
                  ],
                ),
              ),
            )
          : SizedBox(
              width: ShellRail._itemWidth,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: ShellRail._itemMinHeight,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: ParfaitSpacing.sm,
                    horizontal: ShellRail._compactHorizontalPadding,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      DownloadCountBadgeIcon(
                        enabled: downloadBadge,
                        child: Icon(
                          icon,
                          size: ShellRail._iconSize,
                          color: _iconColor(context, selected: selected),
                        ),
                      ),
                      const SizedBox(height: ParfaitSpacing.xs),
                      FitLabel(
                        label,
                        fit: fit,
                        style: _compactLabelStyle(context, selected: selected),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );

    final rule = Padding(
      padding: const EdgeInsets.symmetric(vertical: ParfaitSpacing.md),
      child: expanded
          ? const ParfaitDivider(
              indent: ParfaitSpacing.sm,
              endIndent: ParfaitSpacing.sm,
            )
          : Container(
              width: ShellRail._ruleWidth,
              height: 1,
              color: colors.divider,
            ),
    );

    final itemGap = expanded ? ParfaitSpacing.xs : ParfaitSpacing.sm;
    final top = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: expanded
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.center,
      children: [
        if (hideHeader)
          const SizedBox(height: ParfaitSpacing.sm)
        else ...[
          SizedBox(
            height: ShellRail._headerHeight,
            child: Row(
              mainAxisAlignment: expanded
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: [
                if (toggleable)
                  ParfaitButton.iconCircle(
                    onPressed: widget.onToggle,
                    tooltip: expanded ? l10n.railCollapse : l10n.railExpand,
                    icon: expanded
                        ? AppIcons.sidebarCollapse
                        : AppIcons.sidebarExpand,
                  ),
                if (expanded || !toggleable) ...[
                  if (expanded)
                    SizedBox(
                      width: toggleable ? ParfaitSpacing.xs : ParfaitSpacing.sm,
                    ),
                  _appIcon(ParfaitSpacing.xl),
                ],
                if (expanded) ...[
                  const SizedBox(width: ParfaitSpacing.md),
                  Expanded(
                    child: Text(
                      'Parfait',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ParfaitTheme.of(context).typography.titleMedium
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: ParfaitSpacing.lgPlus),
        ],
        _destinations(
          (i, selected) => entry(
            icon: selected
                ? (widget.destinations[i].selectedIcon ??
                      widget.destinations[i].icon)
                : widget.destinations[i].icon,
            label: widget.destinations[i].label,
            selected: selected,
            onTap: () => widget.onSelected(i),
          ),
          gap: itemGap,
          stretch: expanded,
        ),
        if (widget.onBookmarks != null || widget.onDownloads != null) ...[
          rule,
          if (widget.onBookmarks != null)
            entry(
              key: const Key('rail-bookmarks'),
              icon: widget.bookmarksSelected
                  ? AppIcons.heartFilled
                  : AppIcons.heart,
              label: l10n.railBookmarks,
              selected: widget.bookmarksSelected,
              selectedSemantics: widget.bookmarksSelected,
              onTap: widget.onBookmarks!,
            ),
          if (widget.onDownloads != null) ...[
            SizedBox(height: itemGap),
            entry(
              key: const Key('rail-downloads'),
              icon: AppIcons.downloading,
              label: l10n.railDownloads,
              selected: widget.downloadsSelected,
              selectedSemantics: widget.downloadsSelected,
              trailing: const DownloadCountPill(),
              downloadBadge: true,
              onTap: widget.onDownloads!,
            ),
          ],
        ],
      ],
    );

    if (!hideHeader ||
        (widget.onToggleTheme == null && widget.onSettings == null)) {
      return top;
    }
    Widget footerAction({
      required Key key,
      required IconData icon,
      required String label,
      required bool selected,
      bool? selectedSemantics,
      LabelFit? rowFit,
      required VoidCallback onTap,
    }) => expanded
        ? entry(
            key: key,
            icon: icon,
            label: label,
            selected: selected,
            selectedSemantics: selectedSemantics,
            rowFit: rowFit,
            onTap: onTap,
          )
        : ParfaitButton.iconCircle(
            key: key,
            tooltip: label,
            highlighted: selected,
            onPressed: onTap,
            icon: icon,
            iconSize: ShellRail._iconSize,
            foregroundColor: selected
                ? _iconColor(context, selected: true)
                : null,
          );
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: expanded
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.center,
        children: [
          top,
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: expanded
                ? CrossAxisAlignment.stretch
                : CrossAxisAlignment.center,
            children: [
              rule,
              if (widget.onToggleTheme != null)
                footerAction(
                  key: const Key('rail-theme-toggle'),
                  icon: themeInfo.icon,
                  label: themeInfo.label,
                  selected: false,
                  rowFit: themeFit,
                  onTap: widget.onToggleTheme!,
                ),
              if (widget.onSettings != null) ...[
                if (widget.onToggleTheme != null)
                  const SizedBox(height: ParfaitSpacing.xxs),
                footerAction(
                  key: const Key('rail-settings'),
                  icon: widget.settingsSelected
                      ? AppIcons.settingsFilled
                      : AppIcons.settings,
                  label: l10n.settingsTitle,
                  selected: widget.settingsSelected,
                  selectedSemantics: widget.settingsSelected,
                  onTap: widget.onSettings!,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// The destinations as one tab group, each "label, tab i of n" to a
  /// screen reader, as on the bottom bar.
  Widget _destinations(
    Widget Function(int index, bool selected) entry, {
    required double gap,
    bool stretch = false,
  }) {
    final activeIndex =
        (widget.settingsSelected ||
            widget.bookmarksSelected ||
            widget.downloadsSelected)
        ? null
        : widget.selectedIndex;
    return Semantics(
      role: ui.SemanticsRole.tabBar,
      explicitChildNodes: true,
      container: true,
      child: Column(
        crossAxisAlignment: stretch
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.center,
        children: [
          for (var i = 0; i < widget.destinations.length; i++) ...[
            if (i > 0) SizedBox(height: gap),
            Builder(
              builder: (context) => MergeSemantics(
                child: Semantics(
                  role: ui.SemanticsRole.tab,
                  selected: i == activeIndex,
                  child: Stack(
                    children: [
                      entry(i, i == activeIndex),
                      Semantics(
                        label: context.l10n.tabLabel(
                          i + 1,
                          widget.destinations.length,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Unified rail entry across tablet and desktop: neutral floating selection
/// platter with a slim leading accent bar (`M4`, zero pink tint border box).
class _RailEntry extends StatelessWidget {
  const _RailEntry({
    super.key,
    required this.selected,
    this.selectedSemantics,
    required this.onTap,
    required this.shape,
    required this.child,
  });

  final bool selected;
  final bool? selectedSemantics;
  final VoidCallback onTap;
  final OutlinedBorder shape;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final duration = MotionTokens.resolve(context, MotionTokens.stateFade);
    final selectedBg = theme.isDark
        ? colors.surfaces.inset
        : colors.surfaces.floating;
    final content = Stack(
      alignment: AlignmentDirectional.centerStart,
      children: [
        child,
        // Keep PositionedDirectional(width: 3) scoped to the active entry to
        // match desktop_command_bar_test, while fading color directly (zero
        // OpacityLayer).
        if (selected)
          PositionedDirectional(
            start: ParfaitSpacing.xs,
            top: ParfaitSpacing.sm,
            bottom: ParfaitSpacing.sm,
            width: 3,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(
                begin: duration == Duration.zero ? 1.0 : 0.0,
                end: 1.0,
              ),
              duration: duration,
              curve: MotionTokens.stateFadeCurve,
              builder: (_, t, _) => DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.accentGraphic.withValues(
                    alpha: colors.accentGraphic.a * t,
                  ),
                  borderRadius: ParfaitShape.pill,
                ),
              ),
            ),
          ),
      ],
    );
    return AnimatedContainer(
      duration: duration,
      curve: MotionTokens.stateFadeCurve,
      decoration: ShapeDecoration(
        color: selected ? selectedBg : const Color(0x00000000),
        shape: shape,
        shadows: selected && !theme.isDark
            ? ParfaitElevation.groupLight
            : ParfaitElevation.none,
      ),
      child: ParfaitTappable(
        onTap: onTap,
        selected: selectedSemantics,
        borderRadius: ParfaitShape.control,
        hoverColor: colors.hoverOverlay,
        highlightColor: colors.pressOverlay,
        focusRingColor: colors.focusRing,
        child: content,
      ),
    );
  }
}

Widget _appIcon(double size) => Image.asset(
  'assets/branding/parfait_icon.png',
  width: size,
  height: size,
  excludeFromSemantics: true,
);
