import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind, kPressTimeout;
import 'package:flutter/widgets.dart';

import '../../../l10n/context.dart';
import '../../haptics/app_haptics.dart';
import '../../motion/motion_tokens.dart';
import 'parfait_menu_overlay.dart';

export 'parfait_menu_overlay.dart' show ParfaitMenuRow;

/// Upper bound on a droplet menu's width so long translations truncate cleanly.
const double kParfaitMenuMaxWidth = 360.0;

/// Which horizontal edge of its anchor a [ParfaitMenuAnchor] aligns to.
enum ParfaitMenuEdge { start, end }

/// One row of a [ParfaitMenuAnchor] or [showParfaitMenu] popup.
@immutable
class ParfaitMenuItem<T> {
  const ParfaitMenuItem({
    required this.value,
    required this.label,
    this.icon,
    this.enabled = true,
    this.checked,
    this.destructive = false,
  });

  final T value;
  final String label;
  final IconData? icon;
  final bool enabled;

  /// Non-null marks this row as checkable (trailing check when true).
  final bool? checked;

  /// Renders the row in danger color for irreversible actions.
  final bool destructive;
}

/// Presents a spring-animated droplet menu anchored to [anchorRect] in root
/// overlay coordinates (or a zero-sized point for pointer right-click menus).
///
/// The returned future resolves to the selected value **only after the droplet
/// retract animation settles**, so route or theme switches triggered by callers
/// never cut off the close motion.
Future<T?> showParfaitMenu<T>({
  required BuildContext context,
  required Rect anchorRect,
  required List<ParfaitMenuItem<T>> items,
  ParfaitMenuEdge edge = ParfaitMenuEdge.start,
  double minWidth = 180.0,
  double maxWidth = kParfaitMenuMaxWidth,
  bool useRootNavigator = true,
}) => _showParfaitMenuInternal<T>(
  context: context,
  anchorRect: anchorRect,
  items: items,
  edge: edge,
  minWidth: minWidth,
  maxWidth: maxWidth,
  useRootNavigator: useRootNavigator,
);

Future<T?> _showParfaitMenuInternal<T>({
  required BuildContext context,
  required Rect anchorRect,
  required List<ParfaitMenuItem<T>> items,
  ParfaitMenuEdge edge = ParfaitMenuEdge.start,
  double minWidth = 180.0,
  double maxWidth = kParfaitMenuMaxWidth,
  bool useRootNavigator = true,
  ParfaitMenuSlideBridge? slideBridge,
}) async {
  if (items.isEmpty) return null;
  final navigator = Navigator.maybeOf(context, rootNavigator: useRootNavigator);
  final reduceMotion = !MotionTokens.enabled(context);
  final (enterDuration, enterCurve) = MotionTokens.springCurve(
    context,
    MotionSpring.expressiveSpatialFast,
  );
  final exitDuration = reduceMotion
      ? Duration.zero
      : MotionTokens.resolve(context, MotionTokens.stateFade);
  final barrierLabel = context.maybeL10n?.modalBarrierDismissLabel ?? 'Dismiss';

  if (navigator == null) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return null;
    final completer = Completer<T?>();
    late final OverlayEntry entry;
    void close([T? value]) {
      if (completer.isCompleted) return;
      entry
        ..remove()
        ..dispose();
      completer.complete(value);
    }

    // Capture inherited themes and directionality eagerly so OverlayEntry
    // rebuilds remain safe even if the caller's context later unmounts.
    final capturedThemes = InheritedTheme.capture(
      from: context,
      to: overlay.context,
    );
    final textDirection = Directionality.of(context);
    entry = OverlayEntry(
      builder: (_) => capturedThemes.wrap(
        Directionality(
          textDirection: textDirection,
          child: ParfaitOverlayMenuSurface<T>(
            anchorRect: anchorRect,
            items: items,
            edge: edge,
            minWidth: minWidth,
            maxWidth: maxWidth,
            barrierLabel: barrierLabel,
            onDismiss: () => close(),
            onSelected: close,
          ),
        ),
      ),
    );
    overlay.insert(entry);
    return completer.future;
  }

  final route = ParfaitMenuRoute<T>(
    anchorRect: anchorRect,
    items: items,
    edge: edge,
    minWidth: minWidth,
    maxWidth: maxWidth,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    textDirection: Directionality.of(context),
    enterDuration: enterDuration,
    exitDuration: exitDuration,
    enterCurve: enterCurve,
    reduceMotion: reduceMotion,
    barrierLabel: barrierLabel,
    slideBridge: slideBridge,
  );

  final result = await navigator.push<T>(route);
  if (!reduceMotion && exitDuration > Duration.zero) {
    // Wait for retract-to-anchor to settle before returning so caller actions
    // (navigation, theme crossfade) never clip the menu's close motion.
    await route.completed;
  }
  return result;
}

/// Trigger wrapper that opens a spring droplet [showParfaitMenu] on tap or
/// touch press-and-slide, and fires [onSelected] after the menu retracts.
class ParfaitMenuAnchor<T> extends StatefulWidget {
  const ParfaitMenuAnchor({
    super.key,
    required this.items,
    required this.onSelected,
    required this.builder,
    this.edge = ParfaitMenuEdge.end,
    this.minWidth = 180.0,
    this.maxWidth = kParfaitMenuMaxWidth,
    this.useRootNavigator = true,
    this.enabled = true,
    this.enableDragOpen = true,
  });

  final List<ParfaitMenuItem<T>> items;

  /// Receives the anchor's [BuildContext] and the chosen value after the
  /// droplet retract animation completes.
  final void Function(BuildContext anchorContext, T value) onSelected;

  final Widget Function(BuildContext context, VoidCallback open, bool isOpen)
  builder;
  final ParfaitMenuEdge edge;
  final double minWidth;
  final double maxWidth;
  final bool useRootNavigator;
  final bool enabled;

  /// Whether a short downward drag directly unfurls the menu. Disable for
  /// full-width rows inside scrollable lists so vertical drags scroll the list.
  final bool enableDragOpen;

  @override
  State<ParfaitMenuAnchor<T>> createState() => _ParfaitMenuAnchorState<T>();
}

class _ParfaitMenuAnchorState<T> extends State<ParfaitMenuAnchor<T>> {
  final _anchorKey = GlobalKey();
  bool _open = false;
  int? _slidePointer;
  Offset? _downPosition;
  Offset? _lastPosition;
  Timer? _pressHoldTimer;
  ParfaitMenuSlideBridge? _slideBridge;

  @override
  void dispose() {
    _pressHoldTimer?.cancel();
    super.dispose();
  }

  Rect? _anchorRectInOverlay() {
    final anchorCtx = _anchorKey.currentContext;
    if (anchorCtx == null) return null;
    final box = anchorCtx.findRenderObject();
    final overlayObj =
        (Navigator.maybeOf(
                  anchorCtx,
                  rootNavigator: widget.useRootNavigator,
                )?.overlay ??
                Overlay.maybeOf(anchorCtx, rootOverlay: true))
            ?.context
            .findRenderObject();
    if (box is! RenderBox ||
        !box.hasSize ||
        overlayObj is! RenderBox ||
        !overlayObj.hasSize) {
      return null;
    }
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlayObj);
    return topLeft & box.size;
  }

  Future<void> _openMenu({ParfaitMenuSlideBridge? slideBridge}) async {
    if (!widget.enabled || _open || !mounted) return;
    final rect = _anchorRectInOverlay();
    if (rect == null) return;
    setState(() => _open = true);
    try {
      final chosen = await _showParfaitMenuInternal<T>(
        context: context,
        anchorRect: rect,
        items: widget.items,
        edge: widget.edge,
        minWidth: widget.minWidth,
        maxWidth: widget.maxWidth,
        useRootNavigator: widget.useRootNavigator,
        slideBridge: slideBridge,
      );
      if (chosen != null && mounted) {
        final anchorCtx = _anchorKey.currentContext;
        if (anchorCtx != null && anchorCtx.mounted) {
          widget.onSelected(anchorCtx, chosen);
        } else {
          widget.onSelected(context, chosen);
        }
      }
    } finally {
      _slideBridge = null;
      if (mounted) setState(() => _open = false);
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.enabled) return;
    if (event.kind != PointerDeviceKind.touch &&
        event.kind != PointerDeviceKind.stylus) {
      return;
    }
    if (_open) return;
    _slidePointer = event.pointer;
    _downPosition = event.position;
    _lastPosition = event.position;
    _pressHoldTimer?.cancel();
    // Allow stationary press-and-hold even on scroll-safe rows (enableDragOpen
    // == false); moving > 10dp cancels this timer so vertical drags scroll.
    _pressHoldTimer = Timer(kPressTimeout * 2, () {
      if (!mounted ||
          !widget.enabled ||
          _slidePointer != event.pointer ||
          _open) {
        return;
      }
      final bridge = ParfaitMenuSlideBridge(
        lastPosition: _lastPosition ?? _downPosition,
      );
      _slideBridge = bridge;
      AppHaptics.select();
      unawaited(_openMenu(slideBridge: bridge));
    });
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!widget.enabled || event.pointer != _slidePointer) return;
    _lastPosition = event.position;
    final bridge = _slideBridge;
    if (bridge != null) {
      bridge.lastPosition = event.position;
      bridge.onPointerMove?.call(event.position);
      return;
    }
    final down = _downPosition;
    if (down == null || _open) return;
    final delta = event.position - down;
    if (delta.distance > 10.0) {
      _pressHoldTimer?.cancel();
    }
    if (!widget.enableDragOpen) return;
    // Dragging downward off a toolbar trigger button immediately unfurls the
    // droplet for zero-wait press-and-slide selection.
    if (delta.dy > 14.0 && delta.dy >= delta.dx.abs()) {
      _pressHoldTimer?.cancel();
      final nextBridge = ParfaitMenuSlideBridge(lastPosition: event.position);
      _slideBridge = nextBridge;
      AppHaptics.select();
      unawaited(_openMenu(slideBridge: nextBridge));
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _slidePointer) return;
    _pressHoldTimer?.cancel();
    _slidePointer = null;
    _downPosition = null;
    _lastPosition = null;
    final bridge = _slideBridge;
    _slideBridge = null;
    if (bridge != null) {
      bridge
        ..released = true
        ..lastPosition = event.position;
      bridge.onPointerUp?.call(event.position);
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _slidePointer) return;
    _pressHoldTimer?.cancel();
    _slidePointer = null;
    _downPosition = null;
    _lastPosition = null;
    final bridge = _slideBridge;
    _slideBridge = null;
    if (bridge != null) {
      bridge.cancelled = true;
      bridge.onPointerCancel?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: KeyedSubtree(
        key: _anchorKey,
        child: Builder(
          builder: (anchorContext) => widget.builder(
            anchorContext,
            () => unawaited(_openMenu()),
            _open,
          ),
        ),
      ),
    );
  }
}
