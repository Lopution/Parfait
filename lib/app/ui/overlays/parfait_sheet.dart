import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/widgets.dart';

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

/// 2-detent floating-to-edge-docked modal bottom sheet (`0` `material_ui`,
/// `0` `smooth_sheets`):
///
/// * **Detent 1 (Mid / Default):** Floating superellipse island (`radius: 34`,
///   `12dp` edge & safe-bottom inset, tightening to `8dp` below `360dp`) inside
///   `SurfaceScope(elevated: true)` capped at `~9/16` viewport height when
///   `!isScrollControlled`.
/// * **Detent 2 (Expanded, `~0.90` height):** Spring morph to an edge-docked
///   sheet (`margins -> 0`, top radius `28dp`, bottom flush with internal
///   `SafeArea` per `SYS-05`), handing continuous drags cleanly between the
///   sheet chrome and its inner [PrimaryScrollController] scrollable.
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
  });

  final WidgetBuilder builder;
  final Color? backgroundColor;
  final bool isScrollControlled;
  final bool useSafeArea;
  final bool showDragHandle;
  final bool enableTwoDetent;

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

  /// Current `0..1` detent morph (`0` = floating island, `1` = edge-docked).
  double get expandProgress => _expandController.value;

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
  }

  void _syncExpanded() {
    final next = _expandController.value >= 0.5;
    if (_expanded.value != next) _expanded.value = next;
  }

  void _toggleExpanded() {
    if (!_popping) setExpanded(_expandController.value < 0.5);
  }

  @override
  void dispose() {
    _expandController.removeListener(_syncExpanded);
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
      // Moving downward: first collapse Detent 2 -> 1, then drag to dismiss.
      var rem = dy;
      if (_expandController.value > 0) {
        final next = (_expandController.value - rem / travel).clamp(0.0, 1.0);
        rem -= (_expandController.value - next) * travel;
        _expandController.value = next;
      }
      if (rem > 0) {
        _dismissController.value =
            math.max(0.0, _dismissController.value) + rem;
      }
    } else if (dy < 0) {
      // Moving upward: first retract dismiss offset, then expand Detent 1 -> 2.
      var up = -dy;
      if (_dismissController.value > 0) {
        final next = math.max(0.0, _dismissController.value - up);
        up -= _dismissController.value - next;
        _dismissController.value = next;
      }
      if (up > 0 && _canExpand) {
        _expandController.value = (_expandController.value + up / travel).clamp(
          0.0,
          1.0,
        );
      }
    }
  }

  void _handleDragStart(DragStartDetails _) {
    if (!_popping) _stopAnimations();
  }

  void _handleDragUpdate(DragUpdateDetails d) {
    if (!_popping) _applyDragDelta(d.delta.dy);
  }

  void _handleDragEnd(DragEndDetails d) {
    if (!_popping) _settleAfterDrag(d.velocity.pixelsPerSecond.dy);
  }

  void _handleDragCancel() {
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
        notification.dragDetails != null &&
        notification.overscroll < 0) {
      // User pulled downward past the top of the sheet's scrollable.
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

  void _settleAfterDrag(double velocityY, {bool allowDismiss = true}) {
    final dismiss = _dismissController.value;
    final shouldDismiss =
        allowDismiss &&
        (dismiss > _sheetHeight * 0.32 ||
            (velocityY > 650.0 && dismiss > 12.0));
    if (shouldDismiss) {
      _popping = true;
      final route = ModalRoute.of(context);
      unawaited(
        Navigator.of(context).maybePop().then((_) {
          if (!mounted) return;
          // `maybePop()` returns `true` even when a `PopScope(canPop: false)`
          // vetoes dismissal; check whether this sheet's route is still active.
          if (route == null || route.isCurrent) {
            _popping = false;
            _settleAfterDrag(0.0, allowDismiss: false);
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

    if (dismiss > 0.0) _springTo(_dismissController, 0.0, velocityY);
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
    bool transparentHost,
  ) {
    final bridged =
        ParfaitScaffold.hostSurfaceBridge?.call(constrainedBody) ??
        constrainedBody;
    if (transparentHost) return bridged;
    final colors = theme.colors;
    return SurfaceScope(
      level: SurfaceLevel.floating,
      elevated: true,
      child: Builder(
        builder: (ctx) => DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: ParfaitShape.superellipse(
              borderRadius,
              side: BorderSide(color: colors.specularBorder),
            ),
          ),
          child: ParfaitSurface(
            color:
                widget.backgroundColor ??
                SurfaceScope.resolveSurface(ctx, level: SurfaceLevel.floating),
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
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final viewport = MediaQuery.sizeOf(context);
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
        behavior: ScrollConfiguration.of(
          context,
        ).copyWith(physics: const ClampingScrollPhysics()),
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
        final expand = _expandController.value.clamp(0.0, 1.0);
        final chrome = transparentHost ? 0.0 : 1.0;
        final sideMargin = baseSideInset * (1 - expand) * chrome;
        final bottomMargin = floatingBottom * (1 - expand) * chrome;
        final internalBottomSafe = viewPadding.bottom * expand * chrome;
        final borderRadius = BorderRadius.lerp(
          ParfaitShape.sheetFloating,
          ParfaitShape.sheetDocked,
          expand,
        )!;
        final midMax = viewport.height * 9 / 16;
        final expandedMax = math.max(midMax, (viewport.height - topSafe) * 0.9);
        final maxHeight = widget.isScrollControlled
            ? math.max(0.0, viewport.height - topSafe - keyboardInset)
            : midMax + (expandedMax - midMax) * expand;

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

        final surfaceContent = _buildSurface(
          theme,
          constrainedBody,
          borderRadius,
          transparentHost,
        );

        // Isolate 120Hz dismiss drags to Transform.translate so sheet chrome,
        // MediaQuery overrides, and ClipRSuperellipse do not rebuild per frame.
        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              sideMargin,
              topSafe,
              sideMargin,
              keyboardInset + bottomMargin,
            ),
            child: AnimatedBuilder(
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
              builder: (_, draggableSheet) => Transform.translate(
                offset: Offset(0, math.max(0.0, _dismissController.value)),
                child: draggableSheet,
              ),
            ),
          ),
        );
      },
    );
  }
}
