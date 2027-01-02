import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/widgets.dart';

import '../../../core/platform/app_root_pipeline_owner.dart';
import '../../../l10n/context.dart';
import '../../motion/motion_tokens.dart';
import '../chrome/parfait_scaffold.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_color_engine.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Leak-free process-wide cover progress listenable (avoids registering an
/// undisposed global [ChangeNotifier] with `FlutterMemoryAllocations`).
class _SheetCoverProgress implements ValueListenable<double> {
  double _value = 0.0;
  final Set<VoidCallback> _listeners = <VoidCallback>{};

  @override
  double get value => _value;

  set value(double next) {
    if (_value == next) return;
    _value = next;
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }

  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);
}

/// Bridges drag-dismiss state from [ParfaitSheet] to its hosting modal route
/// for live scrim dimming and velocity-preserving exit transitions.
class ParfaitSheetRouteLink {
  final dragDismissProgress = ValueNotifier<double>(0.0);
  bool handedOffDismiss = false;

  /// Combines [routeAnimation] and [dragDismissProgress] for scrim painting.
  Listenable listenable(Animation<double> routeAnimation) =>
      Listenable.merge([routeAnimation, dragDismissProgress]);

  /// Effective `0..1` barrier/cover strength taking drag-dismiss into account.
  double mask(double routeValue) =>
      math.min(routeValue, 1.0 - dragDismissProgress.value);

  void dispose() => dragDismissProgress.dispose();
}

/// 2-detent floating-to-edge-docked modal bottom sheet (`0` `material_ui`,
/// `0` `smooth_sheets`):
///
/// * **Detent 1 (Mid / Default):** Floating superellipse island (`radius: 34`,
///   `12dp` edge & safe-bottom inset, tightening to `8dp` below `360dp`) inside
///   `SurfaceScope(elevated: true)` capped at `~9/16` viewport height when
///   `!isScrollControlled`.
/// * **Detent 2 (Expanded, `~0.90` height) / `isScrollControlled: true`:**
///   Edge-docked sheet (`margins -> 0`, top radius `28dp`, bottom flush with
///   internal `SafeArea` per `SYS-05`), handing continuous drags cleanly between
///   the sheet chrome and its inner [PrimaryScrollController] scrollable. Tall
///   interactive form sheets (`isScrollControlled: true`) start and remain
///   edge-docked with zero bottom floating gap.
/// * Respects child GestureArena winners (e.g. `ranking_category_sheet` edit
///   mode blocking sheet drag via `GestureDetector(onVerticalDragStart: ...)`),
///   absorbs taps inside the sheet surface, and lifts cleanly above the IME
///   (`LAYOUT-10`).
class ParfaitSheet extends StatefulWidget {
  const ParfaitSheet({
    super.key,
    required this.builder,
    this.backgroundColor,
    this.isScrollControlled = false,
    this.useSafeArea = false,
    this.showDragHandle = false,
    this.enableTwoDetent = true,
    this.routeLink,
  });

  /// Active modal-sheet cover progress (`0..1`) across root and nested
  /// navigators so underlying chrome can fade trailing/leading actions cleanly.
  static ValueListenable<double> get coverProgress => _coverProgress;
  static final _coverProgress = _SheetCoverProgress();
  static final List<
    (ModalRoute<dynamic>, Animation<double>, ParfaitSheetRouteLink?)
  >
  _coverSources = [];

  /// Recomputes [coverProgress] from currently active sheet routes (e.g. when
  /// a new route is pushed over or popped off an open sheet).
  static void syncCover() {
    var maxCover = 0.0;
    for (final (route, anim, link) in _coverSources) {
      if (!route.isCurrent) continue;
      final v = link == null ? anim.value : link.mask(anim.value);
      if (v > maxCover) maxCover = v;
    }
    final clamped = maxCover.clamp(0.0, 1.0);
    if (_coverProgress.value != clamped) _coverProgress.value = clamped;
  }

  /// Registers a modal sheet route animation contributing to [coverProgress].
  static void attachCover(
    ModalRoute<dynamic> route,
    Animation<double> animation, [
    ParfaitSheetRouteLink? link,
  ]) {
    _coverSources.add((route, animation, link));
    animation.addListener(syncCover);
    link?.dragDismissProgress.addListener(syncCover);
    syncCover();
  }

  /// Removes a modal sheet route from [coverProgress].
  static void detachCover(ModalRoute<dynamic> route) {
    for (var i = _coverSources.length - 1; i >= 0; i--) {
      final (r, anim, link) = _coverSources[i];
      if (identical(r, route)) {
        anim.removeListener(syncCover);
        link?.dragDismissProgress.removeListener(syncCover);
        _coverSources.removeAt(i);
      }
    }
    syncCover();
  }

  final WidgetBuilder builder;
  final Color? backgroundColor;
  final bool isScrollControlled;
  final bool useSafeArea;
  final bool showDragHandle;
  final bool enableTwoDetent;
  final ParfaitSheetRouteLink? routeLink;

  @override
  State<ParfaitSheet> createState() => ParfaitSheetState();
}

/// Public state exposed for widget tests inspecting detent progress.
class ParfaitSheetState extends State<ParfaitSheet>
    with TickerProviderStateMixin {
  final _scrollController = ScrollController();
  late final AnimationController _expandController = AnimationController(
    vsync: this,
    value: 0.0,
  );
  late final AnimationController _dismissController =
      AnimationController.unbounded(vsync: this, value: 0.0);

  final _sheetKey = GlobalKey();
  final _expanded = ValueNotifier<bool>(false);
  final _handleFocused = ValueNotifier<bool>(false);
  bool _popping = false;
  bool _scrollDraggingSheet = false;
  VoidCallback? _semanticsHold;

  static const double _overpullLimit = 28.0;

  static double _rubberBand(double raw) =>
      (1.0 - 1.0 / (0.55 * raw / _overpullLimit + 1.0)) * _overpullLimit;

  /// Current `0..1` detent morph (`0` = floating island, `1` = edge-docked).
  double get expandProgress =>
      widget.isScrollControlled ? 1.0 : _expandController.value;

  bool get _canExpand => widget.enableTwoDetent && !widget.isScrollControlled;

  double get _sheetHeight {
    final box = _sheetKey.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize && box.size.height > 0
        ? box.size.height
        : 320.0;
  }

  @override
  void initState() {
    super.initState();
    _expandController.addListener(_syncExpanded);
    _dismissController.addListener(_syncDismissProgress);
  }

  void _syncDismissProgress() {
    final link = widget.routeLink;
    if (link == null) return;
    final raw = _dismissController.value;
    final p = raw <= 0 ? 0.0 : (raw / _sheetHeight).clamp(0.0, 1.0);
    if (link.dragDismissProgress.value != p) {
      link.dragDismissProgress.value = p;
    }
  }

  void _syncExpanded() {
    final next = _expandController.value >= 0.5;
    if (_expanded.value != next) _expanded.value = next;
  }

  void _toggleExpanded() {
    if (!_popping) setExpanded(_expandController.value < 0.5);
  }

  void _releaseSemantics() {
    final release = _semanticsHold;
    _semanticsHold = null;
    release?.call();
  }

  @override
  void dispose() {
    _releaseSemantics();
    _expandController.removeListener(_syncExpanded);
    _dismissController.removeListener(_syncDismissProgress);
    _expanded.dispose();
    _handleFocused.dispose();
    _scrollController.dispose();
    _expandController.dispose();
    _dismissController.dispose();
    super.dispose();
  }

  void _stopAnimations() {
    if (_expandController.isAnimating) _expandController.stop();
    if (_dismissController.isAnimating) _dismissController.stop();
  }

  void _applyDragDelta(double dy) {
    final travel = math.max(120.0, MediaQuery.sizeOf(context).height * 0.3);
    if (dy > 0) {
      // Moving downward: retract upward over-pull, collapse Detent 2 -> 1,
      // then drag to dismiss.
      var rem = dy;
      if (_dismissController.value < 0) {
        final next = math.min(0.0, _dismissController.value + rem);
        rem -= next - _dismissController.value;
        _dismissController.value = next;
      }
      if (rem > 0 && _canExpand && _expandController.value > 0) {
        final next = (_expandController.value - rem / travel).clamp(0.0, 1.0);
        rem -= (_expandController.value - next) * travel;
        _expandController.value = next;
      }
      if (rem > 0) {
        _dismissController.value += rem;
      }
    } else if (dy < 0) {
      // Moving upward: retract dismiss offset, expand Detent 1 -> 2, then
      // pull into the asymptotic upward rubber-band.
      var up = -dy;
      if (_dismissController.value > 0) {
        final next = math.max(0.0, _dismissController.value - up);
        up -= _dismissController.value - next;
        _dismissController.value = next;
      }
      if (up > 0 && _canExpand && _expandController.value < 1.0) {
        final next = (_expandController.value + up / travel).clamp(0.0, 1.0);
        up -= (next - _expandController.value) * travel;
        _expandController.value = next;
      }
      if (up > 0) {
        _dismissController.value -= up;
      }
    }
  }

  void _handleDragStart(DragStartDetails _) {
    if (_popping) return;
    _semanticsHold ??= AppRootPipelineOwner.holdSemantics();
    _stopAnimations();
  }

  void _handleDragUpdate(DragUpdateDetails d) {
    if (!_popping) _applyDragDelta(d.delta.dy);
  }

  void _handleDragEnd(DragEndDetails d) {
    _releaseSemantics();
    if (!_popping) _settleAfterDrag(d.velocity.pixelsPerSecond.dy);
  }

  void _handleDragCancel() {
    _releaseSemantics();
    if (!_popping) _settleAfterDrag(0.0);
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (_popping || notification.metrics.axis != Axis.vertical) return false;
    // Only synchronize with scrollables attached to this sheet's primary
    // controller (never hijack a nested non-primary editor scrollable, and
    // never call `_scrollController.position` when multiple positions attach).
    final matched = _scrollController.positions
        .where(
          (p) => identical(p.context.notificationContext, notification.context),
        )
        .firstOrNull;
    if (matched == null) return false;

    if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      // Route top downward and bottom upward overscrolls to the sheet chrome
      // (keeping ClampingScrollPhysics avoids dual-bounce gesture conflicts).
      _stopAnimations();
      _scrollDraggingSheet = true;
      _applyDragDelta(-notification.overscroll);
    } else if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      final dy = notification.dragDetails!.delta.dy;
      final canReExpand =
          _scrollDraggingSheet && _canExpand && _expandController.value < 1.0;
      if ((_dismissController.value > 0 || canReExpand) && dy < 0) {
        _scrollDraggingSheet = true;
        _applyDragDelta(dy);
        // Keep DragScrollActivity alive (jumpTo calls goIdle and aborts drag).
        if (matched.pixels > 0) matched.correctPixels(0.0);
      } else if (_dismissController.value < 0 && dy > 0) {
        _scrollDraggingSheet = true;
        _applyDragDelta(math.min(dy, -_dismissController.value));
        if (matched.pixels < matched.maxScrollExtent) {
          matched.correctPixels(matched.maxScrollExtent);
        }
      }
    } else if (notification is ScrollEndNotification && _scrollDraggingSheet) {
      _scrollDraggingSheet = false;
      _settleAfterDrag(
        notification.dragDetails?.velocity.pixelsPerSecond.dy ?? 0.0,
      );
    }
    return false;
  }

  void _springTo(
    AnimationController controller,
    double target, [
    double velocity = 0.0,
  ]) {
    final spring = MotionTokens.spring(context, MotionSpring.spatialDefault);
    if (spring == null) {
      controller.value = target;
      return;
    }
    unawaited(
      controller.animateWith(
        SpringSimulation(
          spring,
          controller.value,
          target,
          velocity,
          snapToEnd: true,
        ),
      ),
    );
  }

  void _animateDismissExit(double velocityY) {
    final base = MotionTokens.spring(context, MotionSpring.spatialDefault);
    if (base == null) return;
    final exitTarget =
        _sheetHeight +
        math.max(MediaQuery.viewPaddingOf(context).bottom, ParfaitSpacing.md) +
        MediaQuery.viewInsetsOf(context).bottom +
        24.0;
    final spring = SpringDescription.withDampingRatio(
      mass: base.mass,
      stiffness: base.stiffness,
      ratio: 1.0,
    );
    unawaited(
      _dismissController.animateWith(
        SpringSimulation(
          spring,
          _dismissController.value,
          exitTarget,
          math.max(velocityY, 0.0).clamp(0.0, 4000.0),
          snapToEnd: true,
        ),
      ),
    );
  }

  void _settleAfterDrag(double velocityY, {bool allowDismiss = true}) {
    final dismiss = _dismissController.value;
    final shouldDismiss =
        allowDismiss &&
        (dismiss > _sheetHeight * 0.32 ||
            (velocityY > 650.0 && dismiss > 12.0));
    if (shouldDismiss) {
      _popping = true;
      final route = ModalRoute.of(context);
      final routeAnim = route?.animation;
      final link = widget.routeLink;
      unawaited(
        Navigator.of(context).maybePop().then((_) {
          if (!mounted) return;
          // `maybePop()` returns `true` even when a `PopScope(canPop: false)`
          // vetoes dismissal; check whether this sheet's route is still active.
          if (route == null || route.isCurrent) {
            _popping = false;
            link?.handedOffDismiss = false;
            _settleAfterDrag(0.0, allowDismiss: false);
          } else if (link != null &&
              routeAnim?.status == AnimationStatus.reverse &&
              MotionTokens.enabled(context)) {
            link.handedOffDismiss = true;
            _animateDismissExit(velocityY);
          }
        }),
      );
      return;
    }

    final targetExpand = !_canExpand
        ? 0.0
        : velocityY < -420.0
        ? 1.0
        : velocityY > 420.0
        ? 0.0
        : (_expandController.value >= 0.45 ? 1.0 : 0.0);

    if (dismiss != 0.0) {
      _springTo(_dismissController, 0.0, velocityY.clamp(-1800.0, 1800.0));
    }
    if ((_expandController.value - targetExpand).abs() > 0.001) {
      final travel = math.max(120.0, MediaQuery.sizeOf(context).height * 0.3);
      _springTo(
        _expandController,
        targetExpand,
        (-velocityY / travel).clamp(-8.0, 8.0),
      );
    }
  }

  /// Programmatically moves the sheet between floating (`false`) and
  /// edge-docked (`true`) detents.
  void setExpanded(bool expanded) {
    if (!_popping) {
      _springTo(_expandController, expanded && _canExpand ? 1.0 : 0.0);
    }
  }

  Widget _buildDragHandle(ParfaitColorTokens colors) {
    final pill = ValueListenableBuilder<bool>(
      valueListenable: _handleFocused,
      builder: (_, focused, _) => DecoratedBox(
        decoration: BoxDecoration(
          color: colors.textTertiary.withValues(alpha: focused ? 0.8 : 0.45),
          borderRadius: ParfaitShape.pill,
          border: focused
              ? Border.all(color: colors.focusRing, width: 1.5)
              : null,
        ),
        child: const SizedBox(width: 34, height: 4),
      ),
    );
    final gesture = GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: _canExpand,
      onTap: _canExpand ? _toggleExpanded : null,
      onVerticalDragStart: _handleDragStart,
      onVerticalDragUpdate: _handleDragUpdate,
      onVerticalDragEnd: _handleDragEnd,
      onVerticalDragCancel: _handleDragCancel,
      child: SizedBox(
        height: ParfaitSpacing.touchMin,
        child: Center(child: pill),
      ),
    );
    if (!_canExpand) return gesture;
    return FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowFocusHighlight: (v) => _handleFocused.value = v,
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _toggleExpanded();
            return null;
          },
        ),
      },
      child: ValueListenableBuilder<bool>(
        valueListenable: _expanded,
        child: gesture,
        builder: (context, expanded, child) => Semantics(
          container: true,
          button: true,
          label: expanded
              ? (context.maybeL10n?.expandedIconTapHint ?? 'Collapse')
              : (context.maybeL10n?.collapsedIconTapHint ?? 'Expand'),
          onTap: _toggleExpanded,
          child: child,
        ),
      ),
    );
  }

  Widget _buildSurface(
    ParfaitThemeData theme,
    Widget constrainedBody,
    BorderRadius borderRadius,
    Color fill,
    bool transparentHost,
  ) {
    final bridged =
        ParfaitScaffold.hostSurfaceBridge?.call(constrainedBody) ??
        constrainedBody;
    if (transparentHost) return bridged;
    final colors = theme.colors;
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: ParfaitShape.superellipse(
          borderRadius,
          side: BorderSide(color: colors.specularBorder),
        ),
      ),
      child: ParfaitSurface(
        color: fill,
        borderRadius: borderRadius,
        shadows: theme.isDark
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.floatingLight,
        clipContent: true,
        child: DefaultTextStyle(
          style: theme.typography.bodyMedium.copyWith(
            color: colors.textPrimary,
          ),
          child: bridged,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final viewport = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final topSafe = widget.useSafeArea ? viewPadding.top : 0.0;

    final transparentHost =
        widget.backgroundColor != null && widget.backgroundColor!.a == 0;
    final baseSideInset = viewport.width < 360
        ? ParfaitSpacing.sm
        : ParfaitSpacing.md;
    final floatingBottom = keyboardInset > 0
        ? ParfaitSpacing.sm
        : math.max(viewPadding.bottom, baseSideInset);

    final Widget builtChild = NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context)
            .copyWith(physics: const ClampingScrollPhysics()),
        child: PrimaryScrollController(
          controller: _scrollController,
          child: Builder(builder: widget.builder),
        ),
      ),
    );

    final handle = widget.showDragHandle ? _buildDragHandle(colors) : null;

    Widget staticBody = MediaQuery.removeViewInsets(
      context: context,
      removeBottom: true,
      child: builtChild,
    );
    if (!transparentHost) {
      staticBody = MediaQuery.removePadding(
        context: context,
        removeBottom: true,
        child: staticBody,
      );
    }
    if (handle != null) {
      staticBody = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          handle,
          Flexible(child: staticBody),
        ],
      );
    }

    return AnimatedBuilder(
      animation: _expandController,
      child: staticBody,
      builder: (context, child) {
        final effectiveExpand = widget.isScrollControlled
            ? 1.0
            : _expandController.value.clamp(0.0, 1.0);
        final chrome = transparentHost ? 0.0 : 1.0;
        final sideMargin = baseSideInset * (1 - effectiveExpand) * chrome;
        final bottomMargin = floatingBottom * (1 - effectiveExpand) * chrome;
        final internalBottomSafe =
            math.max(0.0, viewPadding.bottom - keyboardInset) *
            effectiveExpand *
            chrome;
        final borderRadius = BorderRadius.lerp(
          ParfaitShape.sheetFloating,
          ParfaitShape.sheetDocked,
          effectiveExpand,
        )!;
        final midMax = viewport.height * 9 / 16;
        final expandedMax = math.max(midMax, (viewport.height - topSafe) * 0.9);
        final maxHeight = widget.isScrollControlled
            ? math.max(0.0, viewport.height - topSafe - keyboardInset)
            : midMax + (expandedMax - midMax) * effectiveExpand;

        // Keep Padding mounted unconditionally so transitioning expand 0 <-> >0
        // on devices with bottom safe insets never remounts `handle` or `body`.
        final constrainedBody = ConstrainedBox(
          key: _sheetKey,
          constraints: BoxConstraints(
            minWidth: double.infinity,
            maxHeight: math.max(120.0, maxHeight),
          ),
          child: Padding(
            padding: EdgeInsets.only(bottom: internalBottomSafe),
            child: child,
          ),
        );

        Widget buildSheetBody(Color fill) {
          final surfaceContent = _buildSurface(
            theme,
            constrainedBody,
            borderRadius,
            fill,
            transparentHost,
          );
          final isDocked = effectiveExpand >= 0.999 && !transparentHost;
          // Isolate 120Hz dismiss drags and upward rubber-band pulls to
          // Transform.translate so sheet chrome, MediaQuery overrides, and
          // ClipRSuperellipse do not rebuild per frame.
          return AnimatedBuilder(
            animation: _dismissController,
            child: GestureDetector(
              // Opaque hit-test absorbs taps over empty regions of the sheet
              // so they never leak to the modal barrier beneath, while still
              // yielding vertical drags to child GestureArena winners (e.g.
              // ranking category drag-reorder edit mode).
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: () {},
              onVerticalDragStart: _handleDragStart,
              onVerticalDragUpdate: _handleDragUpdate,
              onVerticalDragEnd: _handleDragEnd,
              onVerticalDragCancel: _handleDragCancel,
              child: surfaceContent,
            ),
            builder: (_, draggableSheet) {
              final raw = _dismissController.value;
              final rawDy = raw >= 0 ? raw : -_rubberBand(-raw);
              final dy = dpr > 0 ? (rawDy * dpr).floorToDouble() / dpr : rawDy;
              final translated = Transform.translate(
                offset: Offset(0, dy),
                child: draggableSheet,
              );
              // Keep the Stack structure unconditional so crossing dy < 0 or
              // reaching the docked detent never remounts GestureDetector mid-drag.
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: -1.0,
                    height: isDocked && dy < 0 ? -dy + 1.0 : 0.0,
                    child: ColoredBox(color: fill),
                  ),
                  translated,
                ],
              );
            },
          );
        }

        final inner = transparentHost
            ? buildSheetBody(const Color(0x00000000))
            : SurfaceScope(
                level: SurfaceLevel.floating,
                elevated: true,
                child: Builder(
                  builder: (ctx) => buildSheetBody(
                    widget.backgroundColor ??
                        SurfaceScope.resolveSurface(
                          ctx,
                          level: SurfaceLevel.floating,
                        ),
                  ),
                ),
              );

        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              sideMargin,
              topSafe,
              sideMargin,
              keyboardInset + bottomMargin,
            ),
            child: inner,
          ),
        );
      },
    );
  }
}
