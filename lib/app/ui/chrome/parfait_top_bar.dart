import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import '../../../l10n/context.dart';
import '../../icons/ui_icons.dart';
import '../../layout/form_factor.dart';
import '../../motion/hero_chrome.dart' show DirectFadeTransition, DirectOpacity;
import '../../motion/hero_transition.dart'
    show HeroChrome, LiftableBar, LiftableShadow;
import '../../motion/motion_tokens.dart';
import '../../navigation/route_animation.dart';
import '../../system_ui.dart';
import '../../window/desktop_command_bar_scope.dart'
    show DesktopCommandBarScope;
import '../controls/parfait_button.dart';
import '../overlays/parfait_sheet.dart';
import '../primitives/parfait_tappable.dart';
import '../primitives/parfait_tooltip.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_scaffold.dart';

export '../controls/parfait_button.dart' show ParfaitTonalButtonGroup;

/// Unified compact toolbar height shared by Android and iOS (`48dp`).
const double kParfaitToolbarHeight = 48.0;

/// Fixed height of a flat desktop or embedded workspace header bar (`NAV-20`).
const double kParfaitDesktopHeaderHeight = 52.0;

/// Smooth spring-fade presence wrapper for contextual top-bar controls.
class BarItemPresence extends StatelessWidget {
  const BarItemPresence({
    super.key,
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.effectsFast,
    );
    return AnimatedSwitcher(
      duration: duration,
      switchInCurve: curve,
      switchOutCurve: curve,
      transitionBuilder: (child, animation) => ScaleTransition(
        scale: Tween<double>(begin: 0.86, end: 1.0).animate(animation),
        child: DirectFadeTransition(opacity: animation, child: child),
      ),
      child: visible
          ? KeyedSubtree(key: const ValueKey(true), child: child)
          : const SizedBox.shrink(key: ValueKey(false)),
    );
  }
}

/// Pure-widgets non-Material back button (`0` `material_ui` imports).
class ParfaitBackButton extends StatelessWidget {
  const ParfaitBackButton({
    super.key,
    this.onPressed,
    this.tooltip,
    this.color,
    this.floating = false,
  });

  final VoidCallback? onPressed;
  final String? tooltip;
  final Color? color;
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final tip = tooltip ?? context.maybeL10n?.backButtonTooltip ?? 'Back';
    final handler = onPressed ?? () => Navigator.maybePop(context);
    if (floating) {
      return ParfaitButton.iconCircle(
        icon: UiIcons.arrowBack,
        tooltip: tip,
        floating: true,
        foregroundColor: color,
        onPressed: handler,
      );
    }
    final fg =
        color ??
        IconTheme.of(context).color ??
        ParfaitTheme.colorsOf(context).textPrimary;
    return ParfaitTappable(
      onTap: handler,
      borderRadius: ParfaitShape.pill,
      minHitSize: const Size.square(ParfaitSpacing.touchMin),
      child: ParfaitTooltip(
        message: tip,
        child: SizedBox.square(
          dimension: 40,
          child: Center(child: Icon(UiIcons.arrowBack, size: 22, color: fg)),
        ),
      ),
    );
  }
}

/// Marks top bars hosted inside an embedded desktop detail pane (such as the
/// right navigator of master-detail settings) so they render as flat,
/// left-aligned workspace headers rather than mobile bars.
class EmbeddedHeaderScope extends InheritedWidget {
  const EmbeddedHeaderScope({
    super.key,
    this.active = true,
    required super.child,
  });

  final bool active;

  static bool isActiveOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<EmbeddedHeaderScope>()
          ?.active ??
      false;

  @override
  bool updateShouldNotify(EmbeddedHeaderScope oldWidget) =>
      active != oldWidget.active;
}

/// Soft shadow + hairline cast beneath a pinned top bar when scrolled under.
class ScrollEdgeShadow extends StatelessWidget {
  const ScrollEdgeShadow({
    super.key,
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.effectsFast,
    );
    final colors = ParfaitTheme.colorsOf(context);
    final shadows = ParfaitTheme.of(context).isDark
        ? ParfaitElevation.scrollEdgeDark
        : ParfaitElevation.groupLight;
    // Animate shadow & hairline alpha directly instead of AnimatedOpacity so
    // the first scroll pixel never allocates an offscreen OpacityLayer.
    return Stack(
      fit: StackFit.passthrough,
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: visible ? 1.0 : 0.0),
              duration: duration,
              curve: curve,
              builder: (_, t, _) => _buildEdge(colors.divider, shadows, t),
            ),
          ),
        ),
        child,
      ],
    );
  }

  Widget _buildEdge(Color divider, List<BoxShadow> shadows, double t) {
    final active = t > 0.001;
    final scaled = !active
        ? const <BoxShadow>[]
        : t >= 0.999
        ? shadows
        : [
            for (final s in shadows)
              s.copyWith(color: s.color.withValues(alpha: s.color.a * t)),
          ];
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        LiftableShadow(shadows: scaled, visible: visible && active),
        if (active)
          Positioned(
            left: 0,
            right: 0,
            bottom: -1,
            height: 1,
            child: ColoredBox(color: divider.withValues(alpha: divider.a * t)),
          ),
      ],
    );
  }
}

/// Pure-widgets non-Material top bar replacing Material `AppBar` (`0`
/// `material_ui` imports).
///
/// Supports:
/// - Unified `48dp` compact height across Android and iOS (or `52dp` flat
///   desktop/embedded workspace header).
/// - Optional **Large Display Title**:
///   - Top-level pages without leading navigation (`MeDashboardPage`) keep a
///     single-row `56dp` inline title (`22sp` with actions / `24sp` alone ->
///     `18sp` on scroll).
///   - Pushed pages with a leading button keep a single compact `48dp` row; the
///     scrollable [ParfaitLargeTitleHeader] lives inside the page scroll view
///     and the compact `16sp` toolbar title reveals with hysteresis once
///     scrolled past the threshold.
/// - Optional floating circular / merged pill action clusters
///   (`floatingActions: true`).
/// - Immersive over-artwork transparency transition ([immersion]), Hero chrome
///   hand-off ([entrance], [LiftableBar], [HeroChrome]), [contentWidth] column
///   alignment, and [tabsBesideTitle] inline tab layout.
class ParfaitTopBar extends StatefulWidget
    implements PreferredSizeWidget, ParfaitTopBarMetrics {
  const ParfaitTopBar({
    super.key,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.title,
    this.titleSpacing,
    this.actions,
    this.bottom,
    this.tabsBesideTitle = false,
    this.backgroundColor,
    this.foregroundColor,
    this.contentWidth,
    this.notificationPredicate = defaultScrollNotificationPredicate,
    this.immersion,
    this.entrance,
    this.largeTitle = false,
    this.scrollableLargeTitle = false,
    this.floatingActions = false,
    this.titleIsTabs = false,
  });

  final Widget? leading;
  final bool automaticallyImplyLeading;
  final Widget? title;
  final double? titleSpacing;
  final List<Widget>? actions;
  final PreferredSizeWidget? bottom;
  final bool tabsBesideTitle;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final double? contentWidth;
  final ScrollNotificationPredicate notificationPredicate;
  final ValueListenable<double>? immersion;
  final Animation<double>? entrance;

  /// When true on non-desktop, non-immersed pages, top-level pages without a
  /// leading button expand a single-row inline display title (`56dp`), while
  /// pushed pages (or [scrollableLargeTitle] pages) stay a compact `48dp` row
  /// and reveal their toolbar title with hysteresis after scrolling past their
  /// scrollable page header.
  final bool largeTitle;

  /// Marks a [largeTitle] page as owning a scrollable header inside its body,
  /// forcing the compact `48dp` collapsing toolbar even without a leading back
  /// button (e.g. standalone tests or root deep links).
  final bool scrollableLargeTitle;

  /// Wraps leading back and 2+ trailing actions in floating circular /
  /// merged pill clusters (`ParfaitTonalButtonGroup`).
  final bool floatingActions;

  /// Marks [title] as a tab row rather than a semantic page heading.
  final bool titleIsTabs;

  static const double _inlineCollapseDistance = 44.0;
  static const double _largeTitleRevealExtent = 32.0;
  static const double _largeTitleHideExtent = 20.0;
  static const double _largeSingleRowHeight = 56.0;

  /// Resolves [ModalRoute.impliesAppBarDismissal] while subscribing only to
  /// [ModalRoute.canPopOf] so push/pop `isCurrent` changes never rebuild
  /// covered or leaving scaffolds and top bars on frame 0.
  static bool impliesDismissalOf(BuildContext context) {
    if (!(ModalRoute.canPopOf(context) ?? false)) return false;
    final scopeElement = context
        .getElementForInheritedWidgetOfExactType<RouteAnimationScope>();
    if (scopeElement != null &&
        identical(
          scopeElement.findAncestorStateOfType<NavigatorState>(),
          context.findAncestorStateOfType<NavigatorState>(),
        )) {
      final route = (scopeElement.widget as RouteAnimationScope).route;
      if (route is ModalRoute) return route.impliesAppBarDismissal;
    }
    return true;
  }

  /// Computes the rendered chrome height (excluding status bar inset) matching
  /// [_ParfaitTopBarState._buildChrome]'s single-row compact vs inline
  /// large-title layout.
  static double computeBarHeight(
    BuildContext context, {
    required bool largeTitle,
    bool scrollableLargeTitle = false,
    required bool hasTitle,
    required bool hasLeadingWidget,
    required bool automaticallyImplyLeading,
    required bool hasActions,
    required bool hasImmersion,
    required double extensionHeight,
  }) {
    final embedded = EmbeddedHeaderScope.isActiveOf(context);
    final desktopOwned = DesktopCommandBarScope.isActiveOf(context);
    final flatWorkspace = (embedded || desktopOwned) && !hasImmersion;
    final showLargeTitle =
        largeTitle && !flatWorkspace && !hasImmersion && hasTitle;
    final toolbar = flatWorkspace
        ? kParfaitDesktopHeaderHeight
        : kParfaitToolbarHeight;
    if (!showLargeTitle) return toolbar + extensionHeight;
    final implyBack = automaticallyImplyLeading && !(desktopOwned && !embedded);
    final hasLeading =
        hasLeadingWidget || (implyBack && impliesDismissalOf(context));
    final bodyHeight = !hasLeading && !scrollableLargeTitle
        ? _largeSingleRowHeight
        : toolbar;
    return bodyHeight + extensionHeight;
  }

  bool get occludesContent => (immersion?.value ?? 1) > 0;

  @override
  double get topBarExtensionHeight =>
      tabsBesideTitle ? 0.0 : (bottom?.preferredSize.height ?? 0.0);

  @override
  double resolvedBarHeight(BuildContext context) => computeBarHeight(
    context,
    largeTitle: largeTitle,
    scrollableLargeTitle: scrollableLargeTitle,
    hasTitle: title != null,
    hasLeadingWidget: leading != null,
    automaticallyImplyLeading: automaticallyImplyLeading,
    hasActions: actions != null && actions!.isNotEmpty,
    hasImmersion: immersion != null,
    extensionHeight: topBarExtensionHeight,
  );

  @override
  Size get preferredSize =>
      Size.fromHeight(kParfaitToolbarHeight + topBarExtensionHeight);

  @override
  State<ParfaitTopBar> createState() => _ParfaitTopBarState();
}

class _ParfaitTopBarState extends State<ParfaitTopBar> {
  ScrollNotificationObserverState? _observer;
  final _scrolledUnder = ValueNotifier<bool>(false);
  final _largeTitleCollapse = ValueNotifier<double>(0.0);
  final _titleCollapsed = ValueNotifier<bool>(false);
  double _lastVerticalExtent = 0.0;
  double _lastVerticalMaxExtent = 0.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _observer?.removeListener(_handleScrollNotification);
    _observer = ScrollNotificationObserver.maybeOf(context);
    _observer?.addListener(_handleScrollNotification);
  }

  @override
  void didUpdateWidget(ParfaitTopBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.largeTitle != oldWidget.largeTitle) {
      if (widget.largeTitle) {
        _syncLargeTitleCollapse(_lastVerticalExtent, _lastVerticalMaxExtent);
      } else {
        _titleCollapsed.value = false;
        _largeTitleCollapse.value = 0.0;
      }
    }
  }

  @override
  void dispose() {
    _observer?.removeListener(_handleScrollNotification);
    _scrolledUnder.dispose();
    _largeTitleCollapse.dispose();
    _titleCollapsed.dispose();
    super.dispose();
  }

  void _syncLargeTitleCollapse(double extent, double maxScrollExtent) {
    final raw = (extent / ParfaitTopBar._inlineCollapseDistance).clamp(
      0.0,
      1.0,
    );
    // Commit exact endpoints immediately and suppress sub-0.005 jitter while
    // keeping inline collapse continuous.
    final current = _largeTitleCollapse.value;
    if (raw == 0.0 || raw == 1.0
        ? raw != current
        : (raw - current).abs() >= 0.005) {
      _largeTitleCollapse.value = raw;
    }
    if (maxScrollExtent <= 0 || extent <= ParfaitTopBar._largeTitleHideExtent) {
      if (_titleCollapsed.value) _titleCollapsed.value = false;
    } else if (extent >= ParfaitTopBar._largeTitleRevealExtent) {
      if (!_titleCollapsed.value) _titleCollapsed.value = true;
    }
  }

  void _handleScrollNotification(ScrollNotification notification) {
    if ((notification is! ScrollUpdateNotification &&
            notification is! ScrollMetricsNotification) ||
        !widget.notificationPredicate(notification)) {
      return;
    }
    final m = notification.metrics;
    _scrolledUnder.value = switch (m.axisDirection) {
      AxisDirection.down => m.extentBefore > 0,
      AxisDirection.up => m.extentAfter > 0,
      AxisDirection.left || AxisDirection.right => _scrolledUnder.value,
    };
    if (m.axis != Axis.vertical) return;
    final extent = m.axisDirection == AxisDirection.up
        ? m.extentAfter
        : m.extentBefore;
    _lastVerticalExtent = extent;
    _lastVerticalMaxExtent = m.maxScrollExtent;
    if (!widget.largeTitle) return;
    _syncLargeTitleCollapse(extent, m.maxScrollExtent);
  }

  static Brightness _estimateBrightness(Color color) =>
      color.computeLuminance() > 0.35 ? Brightness.light : Brightness.dark;

  @override
  Widget build(BuildContext context) => LiftableBar(
    child: widget.contentWidth != null
        ? LayoutBuilder(builder: (_, c) => _buildChrome(context, c.maxWidth))
        : _buildChrome(context, double.infinity),
  );

  Widget _buildChrome(BuildContext context, double maxWidth) {
    final embedded = EmbeddedHeaderScope.isActiveOf(context);
    final width = widget.contentWidth;
    final free = width == null ? 0.0 : math.max(0.0, maxWidth - width);
    final startInset = embedded ? 0.0 : free / 2;
    final endInset = embedded ? free : free / 2;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final desktopOwned = DesktopCommandBarScope.isActiveOf(context);
    final flatWorkspace =
        (embedded || desktopOwned) && widget.immersion == null;
    final surface =
        widget.backgroundColor ??
        SurfaceScope.resolveSurface(context, level: SurfaceLevel.page);
    final foreground = widget.foregroundColor ?? colors.textPrimary;
    final toolbarHeight = flatWorkspace
        ? kParfaitDesktopHeaderHeight
        : kParfaitToolbarHeight;
    final topPadding = MediaQuery.paddingOf(context).top;
    final showLargeTitle =
        widget.largeTitle &&
        !flatWorkspace &&
        widget.immersion == null &&
        !widget.tabsBesideTitle &&
        widget.title != null;

    Widget? leading = widget.leading;
    final implyBack =
        widget.automaticallyImplyLeading && !(desktopOwned && !embedded);
    if (leading == null &&
        implyBack &&
        ParfaitTopBar.impliesDismissalOf(context)) {
      leading = ParfaitBackButton(
        color: foreground,
        floating: widget.floatingActions,
      );
    }
    final rawActions = widget.actions;
    final hasActions = rawActions != null && rawActions.isNotEmpty;
    final inlineLargeTitle =
        showLargeTitle && !widget.scrollableLargeTitle && leading == null;
    final collapsedLargeTitle = showLargeTitle && !inlineLargeTitle;
    final effectiveToolbarHeight = inlineLargeTitle
        ? ParfaitTopBar._largeSingleRowHeight
        : toolbarHeight;

    final trailingWidget = !hasActions
        ? null
        : widget.floatingActions && rawActions.length >= 2
        ? ParfaitTonalButtonGroup(floating: true, children: rawActions)
        : Row(mainAxisSize: MainAxisSize.min, children: rawActions);
    final titleStyle = flatWorkspace && widget.backgroundColor == null
        ? theme.typography.titleLarge.copyWith(
            fontWeight: FontWeight.w700,
            color: foreground,
          )
        : theme.typography.titleMedium.copyWith(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: foreground,
          );
    final largeTitleStyle = theme.typography.displayLarge.copyWith(
      fontSize: inlineLargeTitle && hasActions ? 22 : 24,
      fontWeight: FontWeight.w700,
      color: foreground,
    );
    final expandedSize = largeTitleStyle.fontSize!;
    final inlineCompactStyle = titleStyle.copyWith(fontSize: 18);
    final inlineCompactScale = inlineCompactStyle.fontSize! / expandedSize;
    final (revealDuration, revealCurve) = MotionTokens.springCurve(
      context,
      MotionSpring.effectsFast,
    );
    final namesRoute = switch (FormFactor.targetPlatformOf(context)) {
      TargetPlatform.iOS || TargetPlatform.macOS => null,
      _ => true,
    };

    Widget? headerTitle;
    if (widget.title case final title?) {
      final styled = DefaultTextStyle.merge(
        style: titleStyle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: title,
      );
      final semantic = Semantics(
        header: true,
        namesRoute: namesRoute,
        child: styled,
      );
      headerTitle = widget.tabsBesideTitle && widget.bottom != null
          ? Row(
              spacing: ParfaitSpacing.lgPlus,
              children: [
                Flexible(child: semantic),
                Expanded(child: widget.bottom!),
              ],
            )
          : widget.titleIsTabs
          ? styled
          : semantic;
    }

    final startGap =
        widget.titleSpacing ??
        (leading != null
            ? ParfaitSpacing.xs
            : embedded
            ? ParfaitSpacing.lgPlus
            : ParfaitSpacing.lg);
    final endPadding = endInset > 0
        ? endInset
        : (hasActions && !widget.floatingActions
              ? ParfaitSpacing.xs
              : ParfaitSpacing.sm);
    final startPadding = startInset > 0
        ? startInset
        : (leading != null ? ParfaitSpacing.xs : 0.0);

    // Scale a fixed base TextStyle while scrolling so fractional CJK sizes
    // never churn the rasterizer atlas, then settle onto crisp [inlineCompactStyle] at 1.
    Widget titleSlot(Widget headerTitle) => inlineLargeTitle
        ? ValueListenableBuilder<double>(
            valueListenable: _largeTitleCollapse,
            child: Semantics(
              header: true,
              namesRoute: namesRoute,
              child: widget.title!,
            ),
            builder: (_, collapse, c) {
              final t = collapse.clamp(0.0, 1.0);
              final settled = t >= 1.0;
              final styled = DefaultTextStyle.merge(
                style: settled ? inlineCompactStyle : largeTitleStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: c!,
              );
              return settled
                  ? styled
                  : Transform.scale(
                      alignment: AlignmentDirectional.centerStart,
                      scale: 1.0 + (inlineCompactScale - 1.0) * t,
                      child: styled,
                    );
            },
          )
        : collapsedLargeTitle
        ? ValueListenableBuilder<bool>(
            valueListenable: _titleCollapsed,
            child: headerTitle,
            builder: (_, collapsed, c) => DirectAnimatedOpacity(
              opacity: collapsed ? 1.0 : 0.0,
              duration: revealDuration,
              curve: revealCurve,
              alwaysIncludeSemantics: true,
              child: ExcludeSemantics(
                excluding: !collapsed,
                child: AnimatedSlide(
                  offset: collapsed ? Offset.zero : const Offset(0, 0.2),
                  duration: revealDuration,
                  curve: revealCurve,
                  child: c,
                ),
              ),
            ),
          )
        : widget.immersion == null
        ? headerTitle
        : ValueListenableBuilder<double>(
            valueListenable: widget.immersion!,
            child: headerTitle,
            builder: (_, v, c) =>
                DirectOpacity(opacity: v.clamp(0.0, 1.0), child: c!),
          );

    final reduceMotion = !MotionTokens.enabled(context);
    final fadeUnderSheet =
        !reduceMotion &&
        !embedded &&
        context.findAncestorWidgetOfExactType<ParfaitSheet>() == null;
    Widget coverFade(Widget child) => !fadeUnderSheet
        ? child
        : ValueListenableBuilder<double>(
            valueListenable: ParfaitSheet.coverProgress,
            child: child,
            builder: (_, cover, c) => DirectOpacity(
              opacity: (1.0 - cover).clamp(0.0, 1.0),
              alwaysIncludeSemantics: true,
              child: c!,
            ),
          );

    final toolbarRow = ConstrainedBox(
      constraints: BoxConstraints(minHeight: effectiveToolbarHeight),
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: startPadding,
          end: endPadding,
        ),
        child: IconTheme.merge(
          data: IconThemeData(color: foreground),
          child: Row(
            children: [
              if (leading != null) coverFade(leading),
              if (headerTitle != null)
                Expanded(
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(start: startGap),
                    child: titleSlot(headerTitle),
                  ),
                )
              else
                const Spacer(),
              if (trailingWidget != null) ...[
                if (widget.floatingActions)
                  const SizedBox(width: ParfaitSpacing.xs),
                coverFade(trailingWidget),
              ],
            ],
          ),
        ),
      ),
    );

    final barColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: topPadding),
        toolbarRow,
        if (!widget.tabsBesideTitle && widget.bottom != null) widget.bottom!,
      ],
    );

    Widget wrapBackdrop(double drawn, Widget content) {
      final immersed = drawn < 1.0;
      Widget body = ValueListenableBuilder<bool>(
        valueListenable: _scrolledUnder,
        builder: (_, scrolled, child) => ScrollEdgeShadow(
          visible: scrolled && !immersed && !flatWorkspace,
          child: child!,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: immersed
                ? surface.withValues(alpha: surface.a * drawn)
                : surface,
            border: flatWorkspace
                ? Border(bottom: BorderSide(color: colors.divider))
                : null,
          ),
          child: content,
        ),
      );
      if (widget.immersion != null || widget.backgroundColor != null) {
        body = FuncSystemBars(
          background: immersed
              ? theme.brightness
              : _estimateBrightness(surface),
          navBarBackground: theme.brightness,
          child: body,
        );
      }
      return body;
    }

    final barBody = widget.immersion == null
        ? wrapBackdrop(1.0, barColumn)
        : ValueListenableBuilder<double>(
            valueListenable: widget.immersion!,
            child: barColumn,
            builder: (_, v, c) => wrapBackdrop(v.clamp(0.0, 1.0), c!),
          );
    return widget.entrance == null
        ? barBody
        : HeroChrome(
            holdable: () => !widget.occludesContent,
            child: DirectFadeTransition(
              opacity: widget.entrance!,
              child: barBody,
            ),
          );
  }
}
