import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show lerpDouble;

import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../chrome/parfait_scaffold.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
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
  bool _popping = false;
  bool _scrollDraggingSheet = false;

  /// Current `0..1` detent morph (`0` = floating island, `1` = edge-docked).
  double get expandProgress => _expandController.value;

  /// Current downward dismiss translation in logical pixels (`>= 0`).
  double get dismissOffset => _dismissController.value;

  bool get _canExpand => widget.enableTwoDetent && !widget.isScrollControlled;

  double get _sheetHeight {
    final box = _sheetKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize && box.size.height > 0) {
      return box.size.height;
    }
    return 320.0;
  }

  @override
  void dispose() {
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
    final expandTravel = math.max(
      120.0,
      MediaQuery.sizeOf(context).height * 0.3,
    );
    if (dy > 0) {
      // Moving downward: first collapse Detent 2 -> 1, then drag to dismiss.
      if (_expandController.value > 0.0) {
        final nextExpand = (_expandController.value - dy / expandTravel).clamp(
          0.0,
          1.0,
        );
        final consumed = (_expandController.value - nextExpand) * expandTravel;
        _expandController.value = nextExpand;
        final leftover = dy - consumed;
        if (leftover > 0) {
          _dismissController.value = math.max(
            0.0,
            _dismissController.value + leftover,
          );
        }
      } else {
        _dismissController.value = math.max(0.0, _dismissController.value + dy);
      }
    } else if (dy < 0) {
      // Moving upward: first retract dismiss offset, then expand Detent 1 -> 2.
      final up = -dy;
      if (_dismissController.value > 0.0) {
        final nextDismiss = math.max(0.0, _dismissController.value - up);
        final consumed = _dismissController.value - nextDismiss;
        _dismissController.value = nextDismiss;
        final leftover = up - consumed;
        if (leftover > 0 && _canExpand) {
          _expandController.value =
              (_expandController.value + leftover / expandTravel).clamp(
                0.0,
                1.0,
              );
        }
      } else if (_canExpand) {
        _expandController.value = (_expandController.value + up / expandTravel)
            .clamp(0.0, 1.0);
      }
    }
  }

  void _handleDragStart(DragStartDetails details) {
    if (_popping) return;
    _stopAnimations();
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (_popping) return;
    _applyDragDelta(details.delta.dy);
  }

  void _handleDragEnd(DragEndDetails details) {
    if (_popping) return;
    _settleAfterDrag(details.velocity.pixelsPerSecond.dy);
  }

  void _handleDragCancel() {
    if (_popping) return;
    _settleAfterDrag(0.0);
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (_popping || notification.metrics.axis != Axis.vertical) return false;
    // Only synchronize with scrollables attached to this sheet's primary
    // controller (never hijack a nested non-primary editor scrollable, and
    // never call `_scrollController.position` when multiple positions attach).
    ScrollPosition? matched;
    for (final pos in _scrollController.positions) {
      if (identical(pos.context.notificationContext, notification.context)) {
        matched = pos;
        break;
      }
    }
    if (matched == null) return false;

    if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      if (notification.overscroll < 0) {
        // User pulled downward past the top of the sheet's scrollable.
        _stopAnimations();
        _scrollDraggingSheet = true;
        _applyDragDelta(-notification.overscroll);
      }
    } else if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      final dy = notification.dragDetails!.delta.dy;
      final canReExpand =
          _scrollDraggingSheet && _canExpand && _expandController.value < 1.0;
      if ((_dismissController.value > 0 || canReExpand) && dy < 0) {
        _scrollDraggingSheet = true;
        _applyDragDelta(dy);
        if (matched.pixels > 0) {
          // Keep DragScrollActivity alive (jumpTo calls goIdle and aborts drag).
          matched.correctPixels(0.0);
        }
      }
    } else if (notification is ScrollEndNotification && _scrollDraggingSheet) {
      _scrollDraggingSheet = false;
      final vy = notification.dragDetails?.velocity.pixelsPerSecond.dy ?? 0.0;
      _settleAfterDrag(vy);
    }
    return false;
  }

  void _settleAfterDrag(double velocityY, {bool allowDismiss = true}) {
    final dismiss = _dismissController.value;
    final height = _sheetHeight;
    final shouldDismiss =
        allowDismiss &&
        (dismiss > height * 0.32 || (velocityY > 650.0 && dismiss > 12.0));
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

    final spring = MotionTokens.spring(context, MotionSpring.spatialDefault);
    if (spring == null) {
      _dismissController.value = 0.0;
      _expandController.value = targetExpand;
      return;
    }
    if (dismiss > 0.0) {
      unawaited(
        _dismissController.animateWith(
          SpringSimulation(spring, dismiss, 0.0, velocityY),
        ),
      );
    }
    if ((_expandController.value - targetExpand).abs() > 0.001) {
      final expandTravel = math.max(
        120.0,
        MediaQuery.sizeOf(context).height * 0.3,
      );
      unawaited(
        _expandController.animateWith(
          SpringSimulation(
            spring,
            _expandController.value,
            targetExpand,
            (-velocityY / expandTravel).clamp(-8.0, 8.0),
          ),
        ),
      );
    }
  }

  /// Programmatically moves the sheet between floating (`false`) and
  /// edge-docked (`true`) detents.
  void setExpanded(bool expanded) {
    final target = expanded && _canExpand ? 1.0 : 0.0;
    final spring = MotionTokens.spring(context, MotionSpring.spatialDefault);
    if (spring == null) {
      _expandController.value = target;
      return;
    }
    unawaited(
      _expandController.animateWith(
        SpringSimulation(spring, _expandController.value, target, 0.0),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final isDark = theme.isDark;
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

    final handle = widget.showDragHandle
        ? GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: _handleDragStart,
            onVerticalDragUpdate: _handleDragUpdate,
            onVerticalDragEnd: _handleDragEnd,
            onVerticalDragCancel: _handleDragCancel,
            child: Padding(
              padding: const EdgeInsets.only(
                top: ParfaitSpacing.md,
                bottom: ParfaitSpacing.xs,
              ),
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.textTertiary.withValues(alpha: 0.45),
                    borderRadius: ParfaitShape.pill,
                  ),
                  child: const SizedBox(width: 34, height: 4),
                ),
              ),
            ),
          )
        : null;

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

        final sideMargin = transparentHost
            ? 0.0
            : ui.lerpDouble(baseSideInset, 0.0, expand)!;
        final bottomMargin = transparentHost
            ? 0.0
            : ui.lerpDouble(floatingBottom, 0.0, expand)!;
        final internalBottomSafe = transparentHost
            ? 0.0
            : ui.lerpDouble(0.0, viewPadding.bottom, expand)!;
        final borderRadius = BorderRadius.lerp(
          ParfaitShape.sheetFloating,
          ParfaitShape.sheetDocked,
          expand,
        )!;

        final midMaxHeight = viewport.height * 9 / 16;
        final expandedMaxHeight = math.max(
          midMaxHeight,
          (viewport.height - topSafe) * 0.90,
        );
        final maxHeight = widget.isScrollControlled
            ? math.max(0.0, viewport.height - topSafe - keyboardInset)
            : ui.lerpDouble(midMaxHeight, expandedMaxHeight, expand)!;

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

        final Widget surfaceContent;
        if (!transparentHost) {
          surfaceContent = SurfaceScope(
            elevated: true,
            child: Builder(
              builder: (elevatedContext) {
                final bg =
                    widget.backgroundColor ??
                    SurfaceScope.resolveSurface(
                      elevatedContext,
                      level: SurfaceLevel.floating,
                    );
                return DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: borderRadius,
                    boxShadow: isDark
                        ? ParfaitElevation.floatingDark
                        : ParfaitElevation.floatingLight,
                  ),
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: bg,
                      shape: ParfaitShape.superellipse(borderRadius),
                    ),
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: ShapeDecoration(
                        shape: ParfaitShape.superellipse(
                          borderRadius,
                          side: BorderSide(color: colors.specularBorder),
                        ),
                      ),
                      child: ClipRSuperellipse(
                        borderRadius: borderRadius,
                        child: DefaultTextStyle(
                          style: theme.typography.bodyMedium.copyWith(
                            color: colors.textPrimary,
                          ),
                          child:
                              ParfaitScaffold.hostSurfaceBridge?.call(
                                constrainedBody,
                              ) ??
                              constrainedBody,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        } else {
          surfaceContent =
              ParfaitScaffold.hostSurfaceBridge?.call(constrainedBody) ??
              constrainedBody;
        }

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
