import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../layout/form_factor.dart';
import '../../motion/motion_tokens.dart';
import '../glass/liquid_glass_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_fade_scrim.dart';

/// Optional interface implemented by top bars ([ParfaitTopBar], [AppTopBar])
/// so [ParfaitScaffoldScope] can report the bar's bottom extension (tabs,
/// filter row, search row) without coupling to a concrete bar class.
abstract interface class ParfaitTopBarMetrics {
  /// Height of any extension below the primary toolbar row (`0` when absent or
  /// placed inline beside the title).
  double get topBarExtensionHeight;

  /// Resolved height of the bar excluding the status bar inset, if it differs
  /// from [PreferredSizeWidget.preferredSize].
  double resolvedBarHeight(BuildContext context);
}

/// Extra bottom clearance advertised to descendant scrollables when floating
/// bottom chrome (such as [ParfaitPageSearchBar]) sits over the viewport.
class BottomInsetScope extends InheritedWidget {
  const BottomInsetScope({
    super.key,
    required this.extraBottom,
    required super.child,
  });

  final double extraBottom;

  static double of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<BottomInsetScope>()
          ?.extraBottom ??
      0.0;

  @override
  bool updateShouldNotify(BottomInsetScope oldWidget) =>
      extraBottom != oldWidget.extraBottom;
}

/// Metrics of the enclosing [ParfaitScaffold] exposed to descendants such as
/// `FeedEmpty` / `FeedError` (`_StatusCenter`) for exact optical centering.
class ParfaitScaffoldScope extends InheritedWidget {
  const ParfaitScaffoldScope({
    super.key,
    required this.topBarHeight,
    required this.topBarExtension,
    required super.child,
  });

  final double topBarHeight;
  final double topBarExtension;

  /// Bottom extension height of the enclosing scaffold's top bar (`0` outside
  /// a [ParfaitScaffold] or when the bar carries no stacked bottom extension).
  static double topBarExtensionOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ParfaitScaffoldScope>()
          ?.topBarExtension ??
      0.0;

  /// Non-subscribing read of the enclosing scaffold's top bar extension height
  /// (safe inside `RenderObject` layout callbacks).
  static double readTopBarExtensionOf(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<ParfaitScaffoldScope>()
          ?.topBarExtension ??
      0.0;

  static double topBarHeightOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ParfaitScaffoldScope>()
          ?.topBarHeight ??
      0.0;

  @override
  bool updateShouldNotify(ParfaitScaffoldScope oldWidget) =>
      topBarHeight != oldWidget.topBarHeight ||
      topBarExtension != oldWidget.topBarExtension;
}

/// Pure-widgets non-Material page scaffold (`0` `material_ui` imports).
///
/// Preserves every structural contract Parfait relies on:
/// - Ambient [ScrollNotificationObserver] for top-bar scroll state and
///   `announceTabScroll`.
/// - [ParfaitScaffoldScope.topBarExtensionOf] for optical empty/error
///   centering.
/// - iOS status-bar tap-to-scroll-top driving `PrimaryScrollController`.
/// - Zero-`saveLayer` [ParfaitTopFadeScrim] behind floating top chrome when
///   [extendBodyBehindAppBar] and [topFadeScrim] are active.
/// - Keyboard inset handling honoring [resizeToAvoidBottomInset] (`LAYOUT-10`).
class ParfaitScaffold extends StatefulWidget {
  const ParfaitScaffold({
    super.key,
    this.appBar,
    this.body,
    this.bottomNavigationBar,
    this.floatingActionButton,
    this.floatingSearchBar,
    this.floatingSearchBarHeight = 64.0,
    this.backgroundColor,
    this.extendBody = false,
    this.extendBodyBehindAppBar = false,
    this.resizeToAvoidBottomInset = true,
    this.primary = true,
    this.topFadeScrim = false,
  });

  final PreferredSizeWidget? appBar;
  final Widget? body;
  final Widget? bottomNavigationBar;
  final Widget? floatingActionButton;

  /// Optional bottom-docked floating search bar (mobile secondary pages).
  /// Floats above safe bottom + keyboard without resizing [body] and injects
  /// [BottomInsetScope] so scrollable content travels cleanly underneath.
  final Widget? floatingSearchBar;

  /// Height reserved in [BottomInsetScope] when [floatingSearchBar] is set.
  final double floatingSearchBarHeight;

  final Color? backgroundColor;
  final bool extendBody;
  final bool extendBodyBehindAppBar;
  final bool resizeToAvoidBottomInset;
  final bool primary;

  /// When true alongside [extendBodyBehindAppBar], paints a zero-`saveLayer`
  /// [ParfaitTopFadeScrim] behind [appBar] as the body scrolls past 0.
  final bool topFadeScrim;

  /// Optional host surface wrapper registered by `material_host_adapter.dart`
  /// so legacy Material children (`IconButton`, `InkWell`, `TextField`)
  /// mounted inside [ParfaitScaffold] inherit a transparent Material canvas
  /// without [ParfaitScaffold] importing `material_ui`.
  static Widget Function(Widget child)? hostSurfaceBridge;

  @override
  State<ParfaitScaffold> createState() => _ParfaitScaffoldState();
}

class _ParfaitScaffoldState extends State<ParfaitScaffold> {
  ValueNotifier<double>? _scrollFadeProgress;

  ValueNotifier<double> _ensureScrollFade() =>
      _scrollFadeProgress ??= ValueNotifier<double>(0.0);

  @override
  void dispose() {
    _scrollFadeProgress?.dispose();
    super.dispose();
  }

  void _handleStatusBarTap() {
    final controller = PrimaryScrollController.maybeOf(context);
    if (controller == null || !controller.hasClients) return;
    final position = controller.position;
    if (position.pixels <= position.minScrollExtent) return;
    final duration = MotionTokens.resolve(context, MotionTokens.spatial);
    if (duration == Duration.zero) {
      controller.jumpTo(position.minScrollExtent);
      return;
    }
    unawaited(
      controller.animateTo(
        position.minScrollExtent,
        duration: duration,
        curve: Curves.easeOutCubic,
      ),
    );
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (!widget.topFadeScrim ||
        !widget.extendBodyBehindAppBar ||
        notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical) {
      return false;
    }
    final next = (notification.metrics.extentBefore / 28.0).clamp(0.0, 1.0);
    final progress = _ensureScrollFade();
    if ((next - progress.value).abs() > 0.01) progress.value = next;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final padding = MediaQuery.paddingOf(context);
    final rawBottomInset =
        (widget.resizeToAvoidBottomInset || widget.floatingSearchBar != null)
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final bg =
        widget.backgroundColor ??
        SurfaceScope.resolveSurface(context, level: SurfaceLevel.page);
    final appBar = widget.appBar;
    final topPadding = widget.primary ? padding.top : 0.0;
    final barContentHeight = switch (appBar) {
      final ParfaitTopBarMetrics m => m.resolvedBarHeight(context),
      final PreferredSizeWidget w => w.preferredSize.height,
      null => 0.0,
    };
    final barTotalHeight = appBar == null ? 0.0 : topPadding + barContentHeight;
    final barExtension = switch (appBar) {
      final ParfaitTopBarMetrics m => m.topBarExtensionHeight,
      _ => 0.0,
    };
    final keyboardInset = widget.resizeToAvoidBottomInset
        ? rawBottomInset
        : 0.0;
    final extraBottom = widget.floatingSearchBar != null
        ? widget.floatingSearchBarHeight +
              ParfaitSpacing.sm +
              (widget.resizeToAvoidBottomInset ? 0.0 : rawBottomInset)
        : 0.0;

    Widget? body = widget.body;
    if (body != null) {
      final removeTop = appBar != null && !widget.extendBodyBehindAppBar;
      final removeBottom =
          widget.bottomNavigationBar != null && !widget.extendBody;
      final needsBodyMediaQuery =
          removeTop || removeBottom || widget.resizeToAvoidBottomInset;
      // Keep BottomInsetScope unconditionally mounted around `body` and wrap
      // MediaQuery overrides inside an isolated leaf widget only when the
      // scaffold's static chrome/resize config consumes edges, so scaffolds
      // with `resizeToAvoidBottomInset: false` and no bars (e.g. HomePage)
      // never subscribe to `MediaQuery.of` / keyboard `viewInsets`, and
      // keyboard open/close never remounts `body`.
      if (needsBodyMediaQuery) {
        body = _ScaffoldMediaQueryOverride(
          removeTopPadding: removeTop,
          removeBottomPadding: removeBottom,
          removeBottomViewInset: keyboardInset > 0,
          child: body,
        );
      }
      body = BottomInsetScope(
        extraBottom: BottomInsetScope.of(context) + extraBottom,
        child: body,
      );
    }

    final Widget? wrappedAppBar = appBar == null
        ? null
        : _ScaffoldMediaQueryOverride(
            removeBottomPadding: true,
            zeroViewInsets: true,
            keepViewPadding: true,
            child: appBar,
          );
    final Widget? wrappedBottomBar = widget.bottomNavigationBar == null
        ? null
        : _ScaffoldMediaQueryOverride(
            removeTopPadding: true,
            removeBottomPadding: keyboardInset > 0,
            zeroViewInsets: true,
            keepViewPadding: true,
            child: widget.bottomNavigationBar!,
          );

    final bodySlot = body ?? const SizedBox.shrink();
    final showTopScrim =
        appBar != null && widget.extendBodyBehindAppBar && widget.topFadeScrim;
    final topOverlays = <Widget>[
      if (showTopScrim)
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: ValueListenableBuilder<double>(
            valueListenable: _ensureScrollFade(),
            builder: (_, progress, _) => ParfaitTopFadeScrim(
              height: barTotalHeight + 20.0,
              progress: progress,
              color: bg,
            ),
          ),
        ),
      if (wrappedAppBar != null)
        Positioned(top: 0, left: 0, right: 0, child: wrappedAppBar),
    ];
    final Widget content = widget.extendBody
        ? Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                top: widget.extendBodyBehindAppBar ? 0.0 : barTotalHeight,
                bottom: keyboardInset,
                child: bodySlot,
              ),
              ...topOverlays,
              if (wrappedBottomBar != null)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: keyboardInset,
                  child: wrappedBottomBar,
                ),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.extendBodyBehindAppBar) ?wrappedAppBar,
              Expanded(
                child: widget.extendBodyBehindAppBar
                    ? Stack(
                        fit: StackFit.expand,
                        children: [
                          Positioned.fill(child: bodySlot),
                          ...topOverlays,
                        ],
                      )
                    : bodySlot,
              ),
              ?wrappedBottomBar,
              SizedBox(height: keyboardInset),
            ],
          );

    final showIosStatusTap =
        FormFactor.targetPlatformOf(context) == TargetPlatform.iOS &&
        topPadding > 0;
    final fab = widget.floatingActionButton;
    final searchBar = widget.floatingSearchBar;

    final Widget stackWidget = Stack(
      fit: StackFit.expand,
      children: [
        content,
        if (fab != null)
          PositionedDirectional(
            end: ParfaitSpacing.lg,
            bottom:
                (widget.bottomNavigationBar == null ? padding.bottom : 0.0) +
                keyboardInset +
                ParfaitSpacing.lg,
            child: fab,
          ),
        if (searchBar != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: rawBottomInset > 0
                ? rawBottomInset + ParfaitSpacing.sm
                : padding.bottom + ParfaitSpacing.sm,
            child: searchBar,
          ),
        if (showIosStatusTap)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topPadding,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              excludeFromSemantics: true,
              onTap: _handleStatusBarTap,
            ),
          ),
      ],
    );

    // Reuse an ambient BackdropGroup (e.g., HomeBranchStack) so Home tab chrome
    // shares one host; pushed routes sit outside it and host their own.
    final Widget host =
        context.getInheritedWidgetOfExactType<BackdropGroup>() != null
        ? stackWidget
        : LiquidGlassHost(backdropBaseColor: bg, child: stackWidget);
    final Widget scaffoldContent = ParfaitScaffoldScope(
      topBarHeight: barTotalHeight,
      topBarExtension: barExtension,
      child: ScrollNotificationObserver(
        // Attach the scroll scrim listener only when topFadeScrim is enabled
        // so ordinary scaffolds pay zero 120Hz overhead while dynamic
        // extendBodyBehindAppBar toggles never remount LiquidGlassHost or body.
        child: widget.topFadeScrim
            ? NotificationListener<ScrollNotification>(
                onNotification: _onScrollNotification,
                child: host,
              )
            : host,
      ),
    );
    return DefaultTextStyle(
      style: theme.typography.bodyMedium.copyWith(
        color: theme.colors.textPrimary,
      ),
      child: ColoredBox(
        color: bg,
        child:
            ParfaitScaffold.hostSurfaceBridge?.call(scaffoldContent) ??
            scaffoldContent,
      ),
    );
  }
}

/// Leaf wrapper isolating `MediaQuery.of` overrides so [ParfaitScaffold]
/// itself subscribes only to narrow `MediaQuery.*Of` aspects and never
/// rebuilds its scaffold chrome on unrelated `MediaQuery` / keyboard ticks.
class _ScaffoldMediaQueryOverride extends StatelessWidget {
  const _ScaffoldMediaQueryOverride({
    this.removeTopPadding = false,
    this.removeBottomPadding = false,
    this.removeBottomViewInset = false,
    this.zeroViewInsets = false,
    this.keepViewPadding = false,
    required this.child,
  });

  final bool removeTopPadding;
  final bool removeBottomPadding;
  final bool removeBottomViewInset;
  final bool zeroViewInsets;
  final bool keepViewPadding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    EdgeInsets? strip(EdgeInsets e) => removeTopPadding || removeBottomPadding
        ? e.copyWith(
            top: removeTopPadding ? 0.0 : null,
            bottom: removeBottomPadding ? 0.0 : null,
          )
        : null;
    return MediaQuery(
      data: mq.copyWith(
        padding: strip(mq.padding),
        viewPadding: keepViewPadding ? null : strip(mq.viewPadding),
        viewInsets: zeroViewInsets
            ? EdgeInsets.zero
            : removeBottomViewInset
            ? mq.viewInsets.copyWith(bottom: 0.0)
            : null,
      ),
      child: child,
    );
  }
}
