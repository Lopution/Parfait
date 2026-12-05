import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import '../../../l10n/context.dart';
import '../../icons/ui_icons.dart';
import '../../layout/form_factor.dart';
import '../../motion/hero_transition.dart'
    show HeroChrome, LiftableBar, LiftableShadow;
import '../../motion/motion_tokens.dart';
import '../../system_ui.dart';
import '../../window/desktop_command_bar_scope.dart'
    show DesktopCommandBarScope;
import '../controls/parfait_button.dart';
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
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.86, end: 1.0).animate(animation),
          child: child,
        ),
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
    final colors = ParfaitTheme.colorsOf(context);
    final fg = color ?? IconTheme.of(context).color ?? colors.textPrimary;
    return ParfaitTappable(
      onTap: handler,
      semanticLabel: tip,
      borderRadius: ParfaitShape.pill,
      hoverColor: colors.hoverOverlay,
      highlightColor: colors.pressOverlay,
      focusRingColor: colors.focusRing,
      minSize: const Size(ParfaitSpacing.touchMin, ParfaitSpacing.touchMin),
      child: ParfaitTooltip(
        message: tip,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: ParfaitSpacing.touchMin,
            minHeight: ParfaitSpacing.touchMin,
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Icon(UiIcons.arrowBack, size: 22, color: fg),
          ),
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
              builder: (context, t, _) {
                final active = t > 0.001;
                final scaledShadows = !active
                    ? const <BoxShadow>[]
                    : t >= 0.999
                    ? shadows
                    : [
                        for (final s in shadows)
                          s.copyWith(
                            color: s.color.withValues(alpha: s.color.a * t),
                          ),
                      ];
                return Stack(
                  fit: StackFit.expand,
                  clipBehavior: Clip.none,
                  children: [
                    LiftableShadow(
                      shadows: scaledShadows,
                      visible: visible && active,
                    ),
                    if (active)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: -1,
                        height: 1,
                        child: ColoredBox(
                          color: colors.divider.withValues(
                            alpha: colors.divider.a * t,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
        child,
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
/// - Optional collapsible **Large Display Title** (`26sp` bold -> `17sp`) for
///   dashboard, settings, and management pages (`largeTitle: true`).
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
    this.overArtwork = true,
    this.entrance,
    this.largeTitle = false,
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
  final bool overArtwork;
  final Animation<double>? entrance;

  /// When true on non-desktop, non-immersed pages, expands an extra display
  /// title row (`26sp` bold) at rest and smoothly collapses into the compact
  /// `17sp` toolbar title as the page scrolls.
  final bool largeTitle;

  /// Wraps leading back and 2+ trailing actions in floating circular /
  /// merged pill clusters (`ParfaitTonalButtonGroup`).
  final bool floatingActions;

  /// Marks [title] as a tab row rather than a semantic page heading.
  final bool titleIsTabs;

  static const double _largeTitleExtraHeight = 44.0;
  static const double _largeSingleRowHeight = 56.0;

  /// Computes the rendered chrome height (excluding status bar inset) matching
  /// [_ParfaitTopBarState._buildChrome]'s inline vs two-row large-title layout.
  static double computeBarHeight(
    BuildContext context, {
    required bool largeTitle,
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
    final implyBack = automaticallyImplyLeading && !(desktopOwned && !embedded);
    final hasLeading =
        hasLeadingWidget ||
        (implyBack &&
            (ModalRoute.of(context)?.impliesAppBarDismissal ?? false));
    final width = MediaQuery.maybeWidthOf(context) ?? 400.0;
    final textScaler =
        MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    final compactInlineBlocked =
        hasActions && (width < 360 || textScaler.scale(22) > 26);
    final inlineLargeTitle =
        showLargeTitle && !hasLeading && !compactInlineBlocked;
    if (inlineLargeTitle) {
      return _largeSingleRowHeight + extensionHeight;
    }
    final toolbar = flatWorkspace
        ? kParfaitDesktopHeaderHeight
        : kParfaitToolbarHeight;
    if (!showLargeTitle) {
      return toolbar + extensionHeight;
    }
    final scaledLargeHeight = textScaler.scale(24) * 1.25 + ParfaitSpacing.xs;
    final largeRowHeight = scaledLargeHeight > _largeTitleExtraHeight
        ? scaledLargeHeight
        : _largeTitleExtraHeight;
    return toolbar + largeRowHeight + extensionHeight;
  }

  bool get occludesContent => (immersion?.value ?? 1) > 0;

  @override
  double get topBarExtensionHeight =>
      tabsBesideTitle ? 0.0 : (bottom?.preferredSize.height ?? 0.0);

  @override
  double resolvedBarHeight(BuildContext context) => computeBarHeight(
    context,
    largeTitle: largeTitle,
    hasTitle: title != null,
    hasLeadingWidget: leading != null,
    automaticallyImplyLeading: automaticallyImplyLeading,
    hasActions: actions != null && actions!.isNotEmpty,
    hasImmersion: immersion != null,
    extensionHeight: topBarExtensionHeight,
  );

  @override
  Size get preferredSize => Size.fromHeight(
    kParfaitToolbarHeight +
        (largeTitle ? _largeTitleExtraHeight : 0.0) +
        topBarExtensionHeight,
  );

  @override
  State<ParfaitTopBar> createState() => _ParfaitTopBarState();
}

class _ParfaitTopBarState extends State<ParfaitTopBar> {
  ScrollNotificationObserverState? _observer;
  final _scrolledUnder = ValueNotifier<bool>(false);
  final _largeTitleCollapse = ValueNotifier<double>(0.0);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _observer?.removeListener(_handleScrollNotification);
    _observer = ScrollNotificationObserver.maybeOf(context);
    _observer?.addListener(_handleScrollNotification);
  }

  @override
  void dispose() {
    _observer?.removeListener(_handleScrollNotification);
    _scrolledUnder.dispose();
    _largeTitleCollapse.dispose();
    super.dispose();
  }

  void _handleScrollNotification(ScrollNotification notification) {
    if (notification is! ScrollUpdateNotification ||
        !widget.notificationPredicate(notification)) {
      return;
    }
    final metrics = notification.metrics;
    final scrolled = switch (metrics.axisDirection) {
      AxisDirection.down => metrics.extentBefore > 0,
      AxisDirection.up => metrics.extentAfter > 0,
      AxisDirection.left || AxisDirection.right => _scrolledUnder.value,
    };
    _scrolledUnder.value = scrolled;
    if (widget.largeTitle && metrics.axis == Axis.vertical) {
      final extent = metrics.axisDirection == AxisDirection.up
          ? metrics.extentAfter
          : metrics.extentBefore;
      final t = (extent / ParfaitTopBar._largeTitleExtraHeight).clamp(0.0, 1.0);
      if ((t - _largeTitleCollapse.value).abs() > 0.01) {
        _largeTitleCollapse.value = t;
      }
    }
  }

  static Brightness _estimateBrightness(Color color) {
    return color.computeLuminance() > 0.35 ? Brightness.light : Brightness.dark;
  }

  @override
  Widget build(BuildContext context) {
    return LiftableBar(
      child: AnimatedSwitcher(
        duration: MotionTokens.resolve(context, MotionTokens.chrome),
        switchInCurve: MotionTokens.chromeCurve,
        switchOutCurve: MotionTokens.chromeCurve,
        child: KeyedSubtree(
          key: ValueKey(widget.backgroundColor),
          child: _buildLayout(context),
        ),
      ),
    );
  }

  Widget _buildLayout(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final embedded = EmbeddedHeaderScope.isActiveOf(context);
        final width = widget.contentWidth;
        final free = width == null
            ? 0.0
            : (constraints.maxWidth - width).clamp(0.0, double.infinity);
        final startInset = embedded ? 0.0 : free / 2;
        final endInset = embedded ? free : free / 2;
        return _buildChrome(
          context,
          maxWidth: constraints.maxWidth,
          startInset: startInset,
          endInset: endInset,
          embedded: embedded,
        );
      },
    );
  }

  Widget _buildChrome(
    BuildContext context, {
    required double maxWidth,
    required double startInset,
    required double endInset,
    required bool embedded,
  }) {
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
        (ModalRoute.of(context)?.impliesAppBarDismissal ?? false)) {
      leading = ParfaitBackButton(
        color: foreground,
        floating: widget.floatingActions,
      );
    }
    final rawActions = widget.actions;
    final hasActions = rawActions != null && rawActions.isNotEmpty;
    final compactInlineBlocked =
        hasActions &&
        (maxWidth < 360 || MediaQuery.textScalerOf(context).scale(22) > 26);
    final inlineLargeTitle =
        showLargeTitle && leading == null && !compactInlineBlocked;
    final twoRowLargeTitle = showLargeTitle && !inlineLargeTitle;
    final effectiveToolbarHeight = inlineLargeTitle
        ? ParfaitTopBar._largeSingleRowHeight
        : toolbarHeight;

    Widget? trailingWidget;
    if (hasActions) {
      if (widget.floatingActions && rawActions.length >= 2) {
        trailingWidget = ParfaitTonalButtonGroup(
          floating: true,
          children: rawActions,
        );
      } else {
        trailingWidget = Row(
          mainAxisSize: MainAxisSize.min,
          children: rawActions,
        );
      }
    }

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
      fontSize: inlineLargeTitle && rawActions != null && rawActions.isNotEmpty
          ? 22
          : 24,
      fontWeight: FontWeight.w700,
      color: foreground,
    );

    final Widget? headerTitle;
    if (widget.tabsBesideTitle &&
        widget.title != null &&
        widget.bottom != null) {
      headerTitle = Row(
        children: [
          Flexible(
            child: Semantics(
              header: true,
              namesRoute: switch (FormFactor.targetPlatformOf(context)) {
                TargetPlatform.iOS || TargetPlatform.macOS => null,
                _ => true,
              },
              child: DefaultTextStyle.merge(
                style: titleStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: widget.title!,
              ),
            ),
          ),
          const SizedBox(width: ParfaitSpacing.xl),
          Expanded(child: widget.bottom!),
        ],
      );
    } else if (widget.title != null) {
      final styledTitle = DefaultTextStyle.merge(
        style: titleStyle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: widget.title!,
      );
      headerTitle = widget.titleIsTabs
          ? styledTitle
          : Semantics(
              header: true,
              namesRoute: switch (FormFactor.targetPlatformOf(context)) {
                TargetPlatform.iOS || TargetPlatform.macOS => null,
                _ => true,
              },
              child: styledTitle,
            );
    } else {
      headerTitle = null;
    }

    final startGap = leading != null
        ? (widget.titleSpacing ?? ParfaitSpacing.xs)
        : embedded
        ? (widget.titleSpacing ?? ParfaitSpacing.xl)
        : (widget.titleSpacing ?? ParfaitSpacing.lg);
    final endPadding = endInset > 0
        ? endInset
        : (hasActions && !widget.floatingActions
              ? ParfaitSpacing.xs
              : ParfaitSpacing.sm);
    final startPadding = startInset > 0
        ? startInset
        : (leading != null ? ParfaitSpacing.xs : 0.0);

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
              ?leading,
              if (headerTitle != null)
                Expanded(
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(start: startGap),
                    child: inlineLargeTitle
                        ? ValueListenableBuilder<double>(
                            valueListenable: _largeTitleCollapse,
                            builder: (context, collapse, _) => Semantics(
                              header: true,
                              namesRoute: switch (FormFactor.targetPlatformOf(
                                context,
                              )) {
                                TargetPlatform.iOS ||
                                TargetPlatform.macOS => null,
                                _ => true,
                              },
                              child: DefaultTextStyle.merge(
                                style: TextStyle.lerp(
                                  largeTitleStyle,
                                  titleStyle.copyWith(fontSize: 18),
                                  collapse,
                                )!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                child: widget.title!,
                              ),
                            ),
                          )
                        : twoRowLargeTitle
                        ? const SizedBox.shrink()
                        : widget.immersion != null
                        ? ValueListenableBuilder<double>(
                            valueListenable: widget.immersion!,
                            child: headerTitle,
                            builder: (_, value, child) => Opacity(
                              opacity: value.clamp(0.0, 1.0),
                              child: child,
                            ),
                          )
                        : headerTitle,
                  ),
                )
              else
                const Spacer(),
              if (trailingWidget != null) ...[
                if (widget.floatingActions)
                  const SizedBox(width: ParfaitSpacing.xs),
                trailingWidget,
              ],
            ],
          ),
        ),
      ),
    );

    final largeRow = !twoRowLargeTitle
        ? null
        : ValueListenableBuilder<double>(
            valueListenable: _largeTitleCollapse,
            builder: (context, collapse, _) {
              // Keep layout height constant so scrolling a Column-hosted
              // ScrollView never changes its viewportDimension or oscillates
              // maxScrollExtent; instead smoothly refine display scale in place.
              final style = TextStyle.lerp(
                largeTitleStyle,
                largeTitleStyle.copyWith(fontSize: 20),
                collapse,
              )!;
              final scaledLargeHeight =
                  MediaQuery.textScalerOf(context).scale(24) * 1.25 +
                  ParfaitSpacing.xs;
              final largeRowHeight =
                  scaledLargeHeight > ParfaitTopBar._largeTitleExtraHeight
                  ? scaledLargeHeight
                  : ParfaitTopBar._largeTitleExtraHeight;
              return SizedBox(
                height: largeRowHeight,
                child: Padding(
                  padding: EdgeInsetsDirectional.only(
                    start:
                        (startInset > 0 ? startInset : 0.0) + ParfaitSpacing.lg,
                    end: endPadding + ParfaitSpacing.sm,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Semantics(
                      header: true,
                      namesRoute: switch (FormFactor.targetPlatformOf(
                        context,
                      )) {
                        TargetPlatform.iOS || TargetPlatform.macOS => null,
                        _ => true,
                      },
                      child: DefaultTextStyle.merge(
                        style: style,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        child: widget.title!,
                      ),
                    ),
                  ),
                ),
              );
            },
          );

    final barColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: topPadding),
        toolbarRow,
        ?largeRow,
        if (!widget.tabsBesideTitle && widget.bottom != null) widget.bottom!,
      ],
    );

    Widget wrapBackdrop(double drawn, Widget content) {
      final immersed = drawn < 1.0;
      final bgColor = immersed
          ? surface.withValues(alpha: surface.a * drawn)
          : surface;
      Widget body = DecoratedBox(
        decoration: BoxDecoration(
          color: bgColor,
          border: flatWorkspace
              ? Border(bottom: BorderSide(color: colors.divider))
              : null,
        ),
        child: content,
      );
      body = ValueListenableBuilder<bool>(
        valueListenable: _scrolledUnder,
        builder: (context, scrolledUnder, child) => ScrollEdgeShadow(
          visible: scrolledUnder && !immersed && !flatWorkspace,
          child: child!,
        ),
        child: body,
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

    final Widget barBody = widget.immersion == null
        ? wrapBackdrop(1.0, barColumn)
        : ValueListenableBuilder<double>(
            valueListenable: widget.immersion!,
            child: barColumn,
            builder: (_, value, child) =>
                wrapBackdrop(value.clamp(0.0, 1.0), child!),
          );

    if (widget.entrance == null) return barBody;
    return HeroChrome(
      holdable: () => !widget.occludesContent,
      child: FadeTransition(opacity: widget.entrance!, child: barBody),
    );
  }
}
