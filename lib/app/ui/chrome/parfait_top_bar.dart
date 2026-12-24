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
        child: FadeTransition(opacity: animation, child: child),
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
/// - Optional collapsible **Large Display Title** (`24sp` bold, `22sp` inline
///   with actions -> `18sp` inline / `20sp` collapsing row revealing compact
///   `16sp` title) for dashboard, settings, and management pages
///   (`largeTitle: true`).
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

  /// When true on non-desktop, non-immersed pages, expands a display title
  /// (`24sp` bold, or `22sp` inline with actions) at rest and smoothly
  /// collapses into the compact toolbar title (`18sp` inline, or shrinking the
  /// second row from `24sp` to `20sp` while revealing `16sp`) on scroll.
  final bool largeTitle;

  /// Wraps leading back and 2+ trailing actions in floating circular /
  /// merged pill clusters (`ParfaitTonalButtonGroup`).
  final bool floatingActions;

  /// Marks [title] as a tab row rather than a semantic page heading.
  final bool titleIsTabs;

  static const double _largeTitleExtraHeight = 44.0;
  static const double _largeSingleRowHeight = 56.0;

  static bool _compactInlineBlocked(
    double width,
    TextScaler scaler,
    bool hasActions,
  ) => hasActions && (width < 360 || scaler.scale(22) > 26);

  static double _largeRowHeight(TextScaler scaler) => math.max(
    _largeTitleExtraHeight,
    scaler.scale(24) * 1.25 + ParfaitSpacing.xs,
  );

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
    final toolbar = flatWorkspace
        ? kParfaitDesktopHeaderHeight
        : kParfaitToolbarHeight;
    if (!showLargeTitle) return toolbar + extensionHeight;
    final implyBack = automaticallyImplyLeading && !(desktopOwned && !embedded);
    final hasLeading =
        hasLeadingWidget ||
        (implyBack &&
            (ModalRoute.of(context)?.impliesAppBarDismissal ?? false));
    final width = MediaQuery.maybeWidthOf(context) ?? 400.0;
    final scaler =
        MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    final bodyHeight =
        !hasLeading && !_compactInlineBlocked(width, scaler, hasActions)
        ? _largeSingleRowHeight
        : toolbar + _largeRowHeight(scaler);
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
    if (!widget.largeTitle || m.axis != Axis.vertical) return;
    final extent = m.axisDirection == AxisDirection.up
        ? m.extentAfter
        : m.extentBefore;
    final raw = (extent / ParfaitTopBar._largeTitleExtraHeight).clamp(0.0, 1.0);
    // Commit exact endpoints immediately and suppress sub-0.005 jitter while
    // keeping collapse continuous.
    final current = _largeTitleCollapse.value;
    if (raw == 0.0 || raw == 1.0
        ? raw != current
        : (raw - current).abs() >= 0.005) {
      _largeTitleCollapse.value = raw;
    }
  }

  static Brightness _estimateBrightness(Color color) =>
      color.computeLuminance() > 0.35 ? Brightness.light : Brightness.dark;

  @override
  Widget build(BuildContext context) => LiftableBar(
    child: AnimatedSwitcher(
      duration: MotionTokens.resolve(context, MotionTokens.chrome),
      switchInCurve: MotionTokens.chromeCurve,
      switchOutCurve: MotionTokens.chromeCurve,
      transitionBuilder: DirectFadeTransition.builder,
      child: KeyedSubtree(
        key: ValueKey(widget.backgroundColor),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final embedded = EmbeddedHeaderScope.isActiveOf(context);
            final width = widget.contentWidth;
            final free = width == null
                ? 0.0
                : math.max(0.0, constraints.maxWidth - width);
            return _buildChrome(
              context,
              maxWidth: constraints.maxWidth,
              startInset: embedded ? 0.0 : free / 2,
              endInset: embedded ? free : free / 2,
              embedded: embedded,
            );
          },
        ),
      ),
    ),
  );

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
    final textScaler = MediaQuery.textScalerOf(context);
    final inlineLargeTitle =
        showLargeTitle &&
        leading == null &&
        !ParfaitTopBar._compactInlineBlocked(maxWidth, textScaler, hasActions);
    final twoRowLargeTitle = showLargeTitle && !inlineLargeTitle;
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
    final twoRowCompactScale =
        largeTitleStyle.copyWith(fontSize: 20).fontSize! / expandedSize;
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
    // never churn the rasterizer atlas, then settle onto crisp [compact] at 1.
    Widget collapsingTitle(
      TextStyle expanded,
      TextStyle compact,
      double targetScale,
    ) => ValueListenableBuilder<double>(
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
          style: settled ? compact : expanded,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          child: c!,
        );
        return settled
            ? styled
            : Transform.scale(
                alignment: AlignmentDirectional.centerStart,
                scale: 1.0 + (targetScale - 1.0) * t,
                child: styled,
              );
      },
    );

    Widget titleSlot(Widget headerTitle) => inlineLargeTitle
        ? collapsingTitle(
            largeTitleStyle,
            inlineCompactStyle,
            inlineCompactScale,
          )
        : twoRowLargeTitle
        ? ValueListenableBuilder<double>(
            valueListenable: _largeTitleCollapse,
            child: headerTitle,
            builder: (_, collapse, c) {
              final t = collapse.clamp(0.0, 1.0);
              return DirectOpacity(
                opacity: t,
                alwaysIncludeSemantics: true,
                child: ExcludeSemantics(
                  excluding: t < 0.5,
                  child: Transform.translate(
                    offset: Offset(0, ParfaitSpacing.sm * (1.0 - t)),
                    child: c,
                  ),
                ),
              );
            },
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
        // Keep two-row large-title layout height fixed so child scroll never
        // triggers Column relayout bounce, 2x scroll jumps, or extendBody gaps.
        if (twoRowLargeTitle)
          SizedBox(
            height: ParfaitTopBar._largeRowHeight(textScaler),
            child: ValueListenableBuilder<double>(
              valueListenable: _largeTitleCollapse,
              child: Padding(
                padding: EdgeInsetsDirectional.only(
                  start: math.max(0.0, startInset) + ParfaitSpacing.lg,
                  end: endPadding + ParfaitSpacing.sm,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Semantics(
                    header: true,
                    namesRoute: namesRoute,
                    child: DefaultTextStyle.merge(
                      style: largeTitleStyle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      child: widget.title!,
                    ),
                  ),
                ),
              ),
              builder: (_, collapse, c) {
                final t = collapse.clamp(0.0, 1.0);
                final scale = 1.0 + (twoRowCompactScale - 1.0) * t;
                return DirectOpacity(
                  opacity: (1.0 - t).clamp(0.0, 1.0),
                  alwaysIncludeSemantics: true,
                  child: ExcludeSemantics(
                    excluding: t >= 0.5,
                    child: Transform(
                      alignment: AlignmentDirectional.centerStart,
                      transform: Matrix4.identity()
                        ..translateByDouble(
                          0.0,
                          -ParfaitSpacing.sm * t,
                          0.0,
                          1.0,
                        )
                        ..scaleByDouble(scale, scale, 1.0, 1.0),
                      child: c,
                    ),
                  ),
                );
              },
            ),
          ),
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
