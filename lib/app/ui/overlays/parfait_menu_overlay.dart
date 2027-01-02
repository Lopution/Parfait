import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../haptics/app_haptics.dart';
import '../../icons/ui_icons.dart';
import '../../layout/form_factor.dart';
import '../../motion/hero_chrome.dart' show DirectFadeTransition;
import '../../motion/page_transitions.dart' show TurnCurve;
import '../glass/liquid_glass_surface.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_menu.dart'
    show MenuTouchSlideArbitrator, ParfaitMenuEdge, ParfaitMenuItem;

const double _menuStartScale = 0.42;
const double _menuSlideShare = 0.08;
const double _menuOvershootShare = 0.06;

/// Live touch press-and-slide bridge between `ParfaitMenuAnchor` and its open
/// menu route so a single press-drag-release gesture highlights rows with
/// haptic ticks and commits after the droplet retracts.
class ParfaitMenuSlideBridge {
  ParfaitMenuSlideBridge({this.lastPosition});

  Offset? lastPosition;
  bool released = false;
  bool cancelled = false;
  void Function(Offset globalPosition)? onPointerMove;
  void Function(Offset globalPosition)? onPointerUp;
  VoidCallback? onPointerCancel;
}

/// Public row marker widget so widget tests can target droplet menu rows
/// cleanly without importing Material `PopupMenuItem`.
class ParfaitMenuRow extends StatelessWidget {
  const ParfaitMenuRow({super.key, required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// Internal popup route driving the spring droplet expansion and retract.
class ParfaitMenuRoute<T> extends PopupRoute<T> {
  ParfaitMenuRoute({
    required this.anchorRect,
    required this.items,
    required this.edge,
    required this.minWidth,
    required this.maxWidth,
    required this.themes,
    required this.textDirection,
    required this.enterDuration,
    required this.exitDuration,
    required this.enterCurve,
    required this.reduceMotion,
    required this._barrierLabel,
  });

  final Rect anchorRect;
  final List<ParfaitMenuItem<T>> items;
  final ParfaitMenuEdge edge;
  final double minWidth;
  final double maxWidth;
  final CapturedThemes themes;
  final TextDirection textDirection;
  final Duration enterDuration;
  final Duration exitDuration;
  final Curve enterCurve;
  final bool reduceMotion;
  final String _barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => false;

  @override
  String? get barrierLabel => _barrierLabel;

  @override
  Duration get transitionDuration => enterDuration;

  @override
  Duration get reverseTransitionDuration => exitDuration;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return themes.wrap(
      Directionality(
        textDirection: textDirection,
        child: _ParfaitMenuSurface<T>(
          route: this,
          anchorRect: anchorRect,
          items: items,
          edge: edge,
          minWidth: minWidth,
          maxWidth: maxWidth,
          animation: animation,
          enterCurve: enterCurve,
          reduceMotion: reduceMotion,
          barrierLabel: _barrierLabel,
        ),
      ),
    );
  }
}

/// Overlay-entry surface for contexts mounted above a [Navigator] or opened
/// mid-touch via [ParfaitMenuSlideBridge].
class ParfaitOverlayMenuSurface<T> extends StatelessWidget {
  const ParfaitOverlayMenuSurface({
    super.key,
    required this.anchorRect,
    required this.items,
    required this.edge,
    required this.minWidth,
    required this.maxWidth,
    required this.barrierLabel,
    required this.onDismiss,
    required this.onSelected,
    this.animation = kAlwaysCompleteAnimation,
    this.enterCurve = Curves.linear,
    this.reduceMotion = true,
    this.slideBridge,
  });

  final Rect anchorRect;
  final List<ParfaitMenuItem<T>> items;
  final ParfaitMenuEdge edge;
  final double minWidth;
  final double maxWidth;
  final String barrierLabel;
  final VoidCallback onDismiss;
  final ValueChanged<T> onSelected;
  final Animation<double> animation;
  final Curve enterCurve;
  final bool reduceMotion;
  final ParfaitMenuSlideBridge? slideBridge;

  @override
  Widget build(BuildContext context) {
    return _ParfaitMenuSurface<T>(
      route: null,
      anchorRect: anchorRect,
      items: items,
      edge: edge,
      minWidth: minWidth,
      maxWidth: maxWidth,
      animation: animation,
      enterCurve: enterCurve,
      reduceMotion: reduceMotion,
      barrierLabel: barrierLabel,
      slideBridge: slideBridge,
      onOverlayDismiss: onDismiss,
      onOverlaySelected: onSelected,
    );
  }
}

class _ParfaitMenuSurface<T> extends StatefulWidget {
  const _ParfaitMenuSurface({
    required this.route,
    required this.anchorRect,
    required this.items,
    required this.edge,
    required this.minWidth,
    required this.maxWidth,
    required this.animation,
    required this.enterCurve,
    required this.reduceMotion,
    required this.barrierLabel,
    this.slideBridge,
    this.onOverlayDismiss,
    this.onOverlaySelected,
  });

  final ParfaitMenuRoute<T>? route;
  final Rect anchorRect;
  final List<ParfaitMenuItem<T>> items;
  final ParfaitMenuEdge edge;
  final double minWidth;
  final double maxWidth;
  final Animation<double> animation;
  final Curve enterCurve;
  final bool reduceMotion;
  final String barrierLabel;
  final ParfaitMenuSlideBridge? slideBridge;
  final VoidCallback? onOverlayDismiss;
  final ValueChanged<T>? onOverlaySelected;

  @override
  State<_ParfaitMenuSurface<T>> createState() => _ParfaitMenuSurfaceState<T>();
}

class _ParfaitMenuSurfaceState<T> extends State<_ParfaitMenuSurface<T>> {
  final _focusNode = FocusNode(debugLabel: 'ParfaitMenu');
  final _scrollController = ScrollController();
  final _cardKey = GlobalKey();
  late final List<GlobalKey> _rowKeys = List.generate(
    widget.items.length,
    (_) => GlobalKey(),
  );
  int? _highlightedIndex;
  bool _keyboardHighlight = false;
  bool _touchHighlight = false;
  bool _closing = false;
  final _arbitrator = MenuTouchSlideArbitrator();
  late Animation<double> _curved = _buildCurved();

  Animation<double> _buildCurved() => TurnCurve.drive(
    widget.animation,
    curve: widget.enterCurve,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void didUpdateWidget(_ParfaitMenuSurface<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation ||
        oldWidget.enterCurve != widget.enterCurve) {
      _curved = _buildCurved();
    }
  }

  bool get _isScrollable =>
      _scrollController.hasClients &&
      _scrollController.position.maxScrollExtent > 0.5;

  @override
  void initState() {
    super.initState();
    final bridge = widget.slideBridge;
    if (bridge != null) {
      bridge
        ..onPointerMove = _handleSlideMove
        ..onPointerUp = ((pos) => _handleSlideUp(pos, dismissOnMiss: true))
        ..onPointerCancel = _dismiss;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusNode.requestFocus();
      if (bridge == null || _closing) return;
      if (bridge.cancelled) {
        _dismiss();
      } else if (bridge.released && bridge.lastPosition != null) {
        _handleSlideUp(bridge.lastPosition!, dismissOnMiss: true);
      } else if (bridge.lastPosition != null) {
        _handleSlideMove(bridge.lastPosition!);
      }
    });
  }

  @override
  void dispose() {
    final bridge = widget.slideBridge;
    if (bridge != null) {
      bridge
        ..onPointerMove = null
        ..onPointerUp = null
        ..onPointerCancel = null;
    }
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _dismiss() {
    if (_closing || !mounted) return;
    final route = widget.route;
    if (route == null) {
      _closing = true;
      widget.onOverlayDismiss?.call();
      return;
    }
    if (!route.isCurrent) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  void _selectIndex(int index) {
    if (_closing || !mounted) return;
    if (index < 0 || index >= widget.items.length) return;
    final item = widget.items[index];
    if (!item.enabled) return;
    final route = widget.route;
    if (route == null) {
      _closing = true;
      widget.onOverlaySelected?.call(item.value);
      return;
    }
    if (!route.isCurrent) return;
    _closing = true;
    Navigator.of(context).pop<T>(item.value);
  }

  int? _hitRowAt(Offset globalPosition) {
    for (var i = 0; i < _rowKeys.length; i++) {
      final ctx = _rowKeys[i].currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final local = box.globalToLocal(globalPosition);
      if (Offset.zero <= local &&
          local.dx <= box.size.width &&
          local.dy <= box.size.height) {
        return widget.items[i].enabled ? i : null;
      }
    }
    return null;
  }

  void _setHighlight(
    int? next, {
    bool haptic = false,
    bool fromKeyboard = false,
    bool fromTouch = false,
  }) {
    final prev = _highlightedIndex;
    if (prev == next &&
        _keyboardHighlight == fromKeyboard &&
        _touchHighlight == fromTouch) {
      return;
    }
    if (haptic && next != null && next != prev) {
      AppHaptics.select();
    }
    setState(() {
      _highlightedIndex = next;
      _keyboardHighlight = fromKeyboard;
      _touchHighlight = fromTouch;
    });
    if (fromKeyboard && next != null) {
      final rowCtx = _rowKeys[next].currentContext;
      if (rowCtx != null) {
        unawaited(
          Scrollable.ensureVisible(
            rowCtx,
            alignmentPolicy: prev != null && next < prev
                ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
                : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            duration: Duration.zero,
          ),
        );
      }
    }
  }

  void _handleSlideMove(Offset globalPosition, {bool haptic = true}) =>
      _setHighlight(_hitRowAt(globalPosition), haptic: haptic, fromTouch: true);

  void _handleSlideUp(Offset globalPosition, {bool dismissOnMiss = false}) {
    final hit = _hitRowAt(globalPosition);
    if (hit != null) {
      _selectIndex(hit);
    } else if (dismissOnMiss) {
      _dismiss();
    }
  }

  void _moveHighlight(int delta) {
    final enabledIndices = [
      for (var i = 0; i < widget.items.length; i++)
        if (widget.items[i].enabled) i,
    ];
    if (enabledIndices.isEmpty) return;
    final current = _highlightedIndex;
    if (current == null) {
      _setHighlight(
        delta > 0 ? enabledIndices.first : enabledIndices.last,
        fromKeyboard: true,
      );
      return;
    }
    final pos = enabledIndices.indexOf(current);
    final nextPos = (pos + delta) % enabledIndices.length;
    _setHighlight(
      enabledIndices[nextPos < 0 ? nextPos + enabledIndices.length : nextPos],
      fromKeyboard: true,
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.escape:
        _dismiss();
      case LogicalKeyboardKey.arrowDown:
        _moveHighlight(1);
      case LogicalKeyboardKey.arrowUp:
        _moveHighlight(-1);
      case LogicalKeyboardKey.home:
        final first = widget.items.indexWhere((item) => item.enabled);
        if (first >= 0) _setHighlight(first, fromKeyboard: true);
      case LogicalKeyboardKey.end:
        final last = widget.items.lastIndexWhere((item) => item.enabled);
        if (last >= 0) _setHighlight(last, fromKeyboard: true);
      case LogicalKeyboardKey.enter ||
          LogicalKeyboardKey.numpadEnter ||
          LogicalKeyboardKey.space:
        if (_highlightedIndex case final idx?) {
          _selectIndex(idx);
        } else {
          return KeyEventResult.ignored;
        }
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final isDark = theme.isDark;
    final viewport = MediaQuery.sizeOf(context);
    final safe = MediaQuery.paddingOf(context);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final isPc = FormFactor.of(context) == FormFactor.pc;
    final rowMinHeight = isPc ? 36.0 : 48.0;

    final alignRight = switch (widget.edge) {
      ParfaitMenuEdge.start => rtl,
      ParfaitMenuEdge.end => !rtl,
    };

    final textScaler = MediaQuery.textScalerOf(context);
    final labelStyle = theme.typography.labelLarge;
    final estimatedRowHeight = math.max(
      rowMinHeight,
      textScaler.scale(labelStyle.fontSize ?? 13.5) *
              (labelStyle.height ?? 1.25) +
          ParfaitSpacing.sm,
    );
    final estimatedHeight = math.min(
      widget.items.length * estimatedRowHeight + ParfaitSpacing.lg,
      math.max(260.0, textScaler.scale(260.0)),
    );
    final spaceBelow =
        viewport.height -
        safe.bottom -
        ParfaitSpacing.sm -
        widget.anchorRect.bottom;
    final spaceAbove = widget.anchorRect.top - safe.top - ParfaitSpacing.sm;
    final openAbove = estimatedHeight > spaceBelow && spaceAbove > spaceBelow;

    final curved = _curved;
    final originAlignment = Alignment(
      alignRight ? 1.0 : -1.0,
      openAbove ? 1.0 : -1.0,
    );

    final maxCardHeight = math.max(
      140.0,
      viewport.height - safe.vertical - ParfaitSpacing.lgPlus,
    );
    final isGlass =
        LiquidGlassSurface.resolveEffectiveMode(context) !=
        GlassMaterialMode.none;
    final fadeAnimation = widget.animation.drive(
      Tween<double>(
        begin: 0.0,
        end: 1.0,
      ).chain(CurveTween(curve: const Interval(0.0, 0.55))),
    );

    final menuCard = SurfaceScope(
      level: SurfaceLevel.floating,
      elevated: true,
      child: Builder(
        builder: (elevatedContext) {
          final bg = SurfaceScope.resolveSurface(
            elevatedContext,
            level: SurfaceLevel.floating,
          );
          final cardContent = DefaultTextStyle(
            style: theme.typography.labelLarge.copyWith(
              color: colors.textPrimary,
            ),
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (_arbitrator.onScroll(
                  context,
                  n,
                  isScrollable: _isScrollable,
                )) {
                  _setHighlight(null);
                }
                return false;
              },
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(context).copyWith(
                  physics: const ClampingScrollPhysics(
                    parent: RangeMaintainingScrollPhysics(),
                  ),
                ),
                child: SingleChildScrollView(
                  controller: _scrollController,
                  primary: false,
                  padding: const EdgeInsets.all(ParfaitSpacing.xs),
                  child: IntrinsicWidth(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < widget.items.length; i++)
                          _buildRow(
                            context,
                            index: i,
                            item: widget.items[i],
                            rowMinHeight: rowMinHeight,
                            theme: theme,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          return ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: widget.minWidth,
              maxWidth: math.min(
                widget.maxWidth,
                math.max(widget.minWidth, viewport.width - ParfaitSpacing.lg),
              ),
              maxHeight: maxCardHeight,
            ),
            child: isGlass
                ? _MenuGlassCard(
                    key: _cardKey,
                    style: LiquidGlassStyle.menu(colors),
                    rim: LiquidGlassRim.menu(colors),
                    shadows: glassMenuShadows(colors),
                    alignRight: alignRight,
                    openAbove: openAbove,
                    animate: !widget.reduceMotion,
                    child: ClipRSuperellipse(
                      borderRadius: ParfaitShape.menu,
                      child: cardContent,
                    ),
                  )
                : ParfaitSurface(
                    key: _cardKey,
                    color: bg,
                    borderRadius: ParfaitShape.menu,
                    borderSide: BorderSide(color: colors.specularBorder),
                    shadows: isDark
                        ? ParfaitElevation.floatingDark
                        : ParfaitElevation.floatingLight,
                    clipContent: true,
                    child: cardContent,
                  ),
          );
        },
      ),
    );

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final fallbackHeight = math.min(estimatedHeight, maxCardHeight);
    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _handleKeyEvent,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: Semantics(
              button: true,
              label: widget.barrierLabel,
              onTap: _dismiss,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => _dismiss(),
                child: const SizedBox.expand(),
              ),
            ),
          ),
          CustomSingleChildLayout(
            delegate: _ParfaitMenuPositionDelegate(
              anchorRect: widget.anchorRect,
              alignRight: alignRight,
              openAbove: openAbove,
              safePadding: safe,
              margin: ParfaitSpacing.sm,
            ),
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (e) {
                _arbitrator.onPointerDown(e);
                if (_arbitrator.lastDownWasTouch) {
                  _handleSlideMove(e.position, haptic: false);
                }
              },
              onPointerMove: (e) {
                if (_arbitrator.onPointerMove(
                  context,
                  e,
                  isScrollable: _isScrollable,
                )) {
                  _setHighlight(null);
                } else if (!_arbitrator.scrolledDuringTouch &&
                    MenuTouchSlideArbitrator.isTouch(e)) {
                  _handleSlideMove(e.position);
                }
              },
              onPointerUp: (e) {
                if (_arbitrator.onPointerUp(e) && _highlightedIndex != null) {
                  _handleSlideUp(e.position);
                }
              },
              onPointerCancel: (_) {
                _arbitrator.reset();
                _setHighlight(null);
              },
              child: widget.reduceMotion
                  ? menuCard
                  : AnimatedBuilder(
                      animation: curved,
                      builder: (_, child) {
                        final box = _cardKey.currentContext?.findRenderObject();
                        final h = box is RenderBox && box.hasSize
                            ? box.size.height
                            : fallbackHeight;
                        final raw =
                            (openAbove ? _menuSlideShare : -_menuSlideShare) *
                            (1.0 - curved.value) *
                            h;
                        final dy = dpr > 0 ? (raw * dpr).round() / dpr : raw;
                        return Transform.translate(
                          offset: Offset(0, dy),
                          child: child,
                        );
                      },
                      child: ScaleTransition(
                        scale: curved.drive(
                          Tween<double>(begin: _menuStartScale, end: 1.0),
                        ),
                        alignment: originAlignment,
                        child: isGlass
                            ? LiquidGlassFade(
                                opacity: fadeAnimation,
                                child: RepaintBoundary(child: menuCard),
                              )
                            : DirectFadeTransition(
                                opacity: fadeAnimation,
                                child: RepaintBoundary(child: menuCard),
                              ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRow(
    BuildContext context, {
    required int index,
    required ParfaitMenuItem<T> item,
    required double rowMinHeight,
    required ParfaitThemeData theme,
  }) {
    final colors = theme.colors;
    final isChecked = item.checked == true;
    final highlighted = _highlightedIndex == index && item.enabled;
    final dangerColor = item.destructive ? colors.danger : null;
    final foreground = !item.enabled
        ? colors.textTertiary
        : dangerColor ?? (isChecked ? colors.accentText : colors.textPrimary);
    final iconColor = !item.enabled
        ? colors.textTertiary
        : dangerColor ??
              (isChecked ? colors.accentGraphic : colors.textSecondary);
    final overlayColor = (_touchHighlight || _keyboardHighlight)
        ? colors.pressOverlay
        : colors.hoverOverlay;
    final rowBg = highlighted && isChecked
        ? Color.alphaBlend(overlayColor, colors.accentSoft)
        : highlighted
        ? overlayColor
        : isChecked
        ? colors.accentSoft
        : const Color(0x00000000);
    final focusBorder = highlighted && _keyboardHighlight
        ? BorderSide(color: colors.focusRing, width: 1.5)
        : BorderSide.none;

    return ParfaitMenuRow(
      key: _rowKeys[index],
      enabled: item.enabled,
      child: Semantics(
        button: true,
        enabled: item.enabled,
        checked: item.checked,
        label: item.label,
        excludeSemantics: true,
        onTap: item.enabled ? () => _selectIndex(index) : null,
        child: MouseRegion(
          cursor: item.enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onEnter: (_) {
            if (item.enabled) _setHighlight(index);
          },
          onExit: (_) {
            if (_highlightedIndex == index) _setHighlight(null);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: item.enabled
                ? () {
                    if (!_arbitrator.lastDownWasTouch) _selectIndex(index);
                  }
                : null,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: rowBg,
                shape: ParfaitShape.superellipse(
                  ParfaitShape.chip,
                  side: focusBorder,
                ),
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: rowMinHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: ParfaitSpacing.md,
                    vertical: ParfaitSpacing.xs,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (item.icon case final icon?) ...[
                        Icon(icon, size: 18, color: iconColor),
                        const SizedBox(width: ParfaitSpacing.md),
                      ],
                      Flexible(
                        child: Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.labelLarge.copyWith(
                            color: foreground,
                          ),
                        ),
                      ),
                      if (item.checked != null) ...[
                        const SizedBox(width: ParfaitSpacing.md),
                        SizedBox(
                          width: 18,
                          child: isChecked
                              ? Icon(UiIcons.check, size: 18, color: iconColor)
                              : null,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ParfaitMenuPositionDelegate extends SingleChildLayoutDelegate {
  const _ParfaitMenuPositionDelegate({
    required this.anchorRect,
    required this.alignRight,
    required this.openAbove,
    required this.safePadding,
    required this.margin,
  });

  final Rect anchorRect;
  final bool alignRight;
  final bool openAbove;
  final EdgeInsets safePadding;
  final double margin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final minX = safePadding.left + margin;
    final maxX = math.max(
      minX,
      size.width - safePadding.right - margin - childSize.width,
    );
    final desiredX = alignRight
        ? anchorRect.right - childSize.width
        : anchorRect.left;
    final x = desiredX.clamp(minX, maxX).toDouble();

    final minY = safePadding.top + margin;
    final maxY = math.max(
      minY,
      size.height - safePadding.bottom - margin - childSize.height,
    );
    final desiredY = openAbove
        ? anchorRect.top - childSize.height - ParfaitSpacing.xs
        : anchorRect.bottom + ParfaitSpacing.xs;
    final y = desiredY.clamp(minY, maxY).toDouble();
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_ParfaitMenuPositionDelegate oldDelegate) =>
      anchorRect != oldDelegate.anchorRect ||
      alignRight != oldDelegate.alignRight ||
      openAbove != oldDelegate.openAbove ||
      safePadding != oldDelegate.safePadding ||
      margin != oldDelegate.margin;
}

Rect _computeMenuHoldRect(
  Size size,
  LiquidGlassStyle style, {
  required bool alignRight,
  required bool openAbove,
}) {
  final w = size.width;
  final h = size.height;
  final bend = math.max(0.0, -style.refraction) + style.dispersion;
  final reachGap = (1 - _menuStartScale) * (3 * style.rimBlur + bend + 2);
  final padX = w * _menuOvershootShare + reachGap;
  final padY = h * _menuSlideShare + ParfaitSpacing.xs + reachGap;
  final px = alignRight ? w : 0.0;
  final py = openAbove ? h : 0.0;
  final dy0 = (openAbove ? _menuSlideShare : -_menuSlideShare) * h;
  final left = math.min(0.0, px + (-padX - px) / _menuStartScale);
  final right = math.max(w, px + (w + padX - px) / _menuStartScale);
  final top = math.min(0.0, py + (-padY - dy0 - py) / _menuStartScale);
  final bottom = math.max(h, py + (h + padY - dy0 - py) / _menuStartScale);
  return Rect.fromLTRB(left, top, right, bottom);
}

class _MenuGlassCard extends SingleChildRenderObjectWidget {
  const _MenuGlassCard({
    super.key,
    required this.style,
    required this.rim,
    required this.shadows,
    required this.alignRight,
    required this.openAbove,
    required this.animate,
    super.child,
  });

  final LiquidGlassStyle style;
  final LiquidGlassRim rim;
  final List<BoxShadow> shadows;
  final bool alignRight;
  final bool openAbove;
  final bool animate;

  @override
  _RenderMenuGlassCard createRenderObject(BuildContext context) =>
      _RenderMenuGlassCard(style, rim, shadows, alignRight, openAbove, animate);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMenuGlassCard renderObject,
  ) {
    renderObject
      ..style = style
      ..rim = rim
      ..shadows = shadows
      ..alignRight = alignRight
      ..openAbove = openAbove
      ..animate = animate;
  }
}

class _RenderMenuGlassCard extends RenderProxyBox {
  _RenderMenuGlassCard(
    this._style,
    this._rim,
    this._shadows,
    this._alignRight,
    this._openAbove,
    this._animate,
  );

  late final _pane = LiquidGlassPane(markNeedsPaint);

  LiquidGlassStyle _style;
  set style(LiquidGlassStyle value) {
    if (value == _style) return;
    _style = value;
    markNeedsPaint();
  }

  LiquidGlassRim _rim;
  set rim(LiquidGlassRim value) {
    if (value == _rim) return;
    _rim = value;
    markNeedsPaint();
  }

  List<BoxShadow> _shadows;
  set shadows(List<BoxShadow> value) {
    if (listEquals(value, _shadows)) return;
    _shadows = value;
    markNeedsPaint();
  }

  bool _alignRight;
  set alignRight(bool value) {
    if (value == _alignRight) return;
    _alignRight = value;
    markNeedsPaint();
  }

  bool _openAbove;
  set openAbove(bool value) {
    if (value == _openAbove) return;
    _openAbove = value;
    markNeedsPaint();
  }

  bool _animate;
  set animate(bool value) {
    if (value == _animate) return;
    _animate = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void dispose() {
    _pane.dispose();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) {
      _pane.clear();
    } else {
      final rect = offset & size;
      final hold = _animate
          ? _computeMenuHoldRect(
              size,
              _style,
              alignRight: _alignRight,
              openAbove: _openAbove,
            ).shift(offset)
          : null;
      _pane.paint(
        context,
        rect,
        shape: LiquidGlassCorners(
          ParfaitShape.menu,
          shadows: _shadows,
          rim: _rim,
        ),
        style: _style,
        hold: hold,
        steadyFrost: true,
      );
      _rim.paintLine(context.canvas, rect, ParfaitShape.menu.topLeft.x);
    }
    super.paint(context, offset);
  }
}
