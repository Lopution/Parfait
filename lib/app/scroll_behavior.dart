import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, clampDouble, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../core/platform/app_root_pipeline_owner.dart';
import 'ui/primitives/parfait_scrollbar.dart';
import 'ui/theme/parfait_theme_data.dart';

const _touchDragDevices = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.trackpad,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.unknown,
};

const _allDragDevices = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.mouse,
  PointerDeviceKind.trackpad,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.unknown,
};

/// Drag devices accepted by scrollables on the current platform: desktop omits
/// [PointerDeviceKind.mouse] so text selection and pointer drags behave
/// natively rather than pulling lists; mobile/tablet keeps all devices.
Set<PointerDeviceKind> platformDragDevices() => switch (defaultTargetPlatform) {
  TargetPlatform.windows ||
  TargetPlatform.macOS ||
  TargetPlatform.linux => _touchDragDevices,
  _ => _allDragDevices,
};

/// Lets a desktop mouse drag a [PageController] horizontally even when wrapped
/// inside an [InteractiveViewer] whose internal [ScaleGestureRecognizer] would
/// otherwise win the arena for mouse pointers (`kPrecisePointerPanSlop == 2px`)
/// while unzoomed.
///
/// Mount this *inside* [InteractiveViewer] so its mouse-only
/// [HorizontalDragGestureRecognizer] sits deeper in hit-test order and claims
/// primary-button horizontal drags when [enabled] holds, forwarding them to
/// [ScrollPosition.drag] without touching touch/trackpad pinch zoom or normal
/// desktop text selection.
class MousePageDragSurface extends StatefulWidget {
  const MousePageDragSurface({
    super.key,
    required this.controller,
    required this.enabled,
    required this.child,
  });

  final PageController controller;
  final bool enabled;
  final Widget child;

  @override
  State<MousePageDragSurface> createState() => _MousePageDragSurfaceState();
}

class _MousePageDragSurfaceState extends State<MousePageDragSurface> {
  Drag? _drag;

  @override
  void didUpdateWidget(covariant MousePageDragSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _drag != null) {
      _drag?.cancel();
      _drag = null;
    }
  }

  @override
  void dispose() {
    _drag?.cancel();
    _drag = null;
    super.dispose();
  }

  void _handleDragStart(DragStartDetails details) {
    if (!widget.enabled || !widget.controller.hasClients) return;
    _drag?.cancel();
    _drag = widget.controller.position.drag(details, () => _drag = null);
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    _drag?.update(details);
  }

  void _handleDragEnd(DragEndDetails details) {
    _drag?.end(details);
    _drag = null;
  }

  void _handleDragCancel() {
    _drag?.cancel();
    _drag = null;
  }

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: {
        if (widget.enabled)
          HorizontalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                HorizontalDragGestureRecognizer
              >(
                () => HorizontalDragGestureRecognizer(
                  debugOwner: this,
                  supportedDevices: const {PointerDeviceKind.mouse},
                ),
                (recognizer) => recognizer
                  ..onStart = _handleDragStart
                  ..onUpdate = _handleDragUpdate
                  ..onEnd = _handleDragEnd
                  ..onCancel = _handleDragCancel,
              ),
      },
      child: widget.child,
    );
  }
}

/// App-wide scroll behavior configured per platform:
///
/// * **Android:** `AndroidDragPhysics` over [FuncScrollPhysics] (bouncing
///   overscroll with edge-stop flings, zero drag dead zone and zero momentum
///   carry) and all [dragDevices].
/// * **iOS:** [FuncScrollPhysics] directly, restoring native
///   [BouncingScrollPhysics] momentum carry and the 3.5px drag threshold.
/// * **macOS:** [FuncScrollPhysics] (bouncing) with desktop [dragDevices]
///   (no mouse drag) and the platform scrollbar.
/// * **Windows / Linux:** [ClampingScrollPhysics] with desktop [dragDevices]
///   (no mouse drag) and the platform scrollbar.
///
/// Wheel smoothing itself is per-scrollable — see `SmoothWheelScroll`.
/// Vertical touch lists show a scrollbar while a mouse is connected
/// ([mouseScrollbar]), and no scrollable pushes semantics while it scrolls
/// ([ScrollSemanticsHold]).
class FuncScrollBehavior extends ScrollBehavior {
  const FuncScrollBehavior();

  @override
  TargetPlatform getPlatform(BuildContext context) =>
      ParfaitTheme.platformOf(context);

  @override
  Set<PointerDeviceKind> get dragDevices => platformDragDevices();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    if (textScrollPhysics(context) case final text?) return text;
    return switch (getPlatform(context)) {
      TargetPlatform.iOS || TargetPlatform.macOS => const FuncScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      TargetPlatform.windows || TargetPlatform.linux =>
        const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      TargetPlatform.android ||
      TargetPlatform.fuchsia => const AndroidDragPhysics(
        parent: FuncScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      ),
    };
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => ScrollSemanticsHold(child: child);

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => platformScrollbar(getPlatform(context), child, details);
}

/// Shared vertical scrollbar across [FuncScrollBehavior] and
/// `PullToRefresh` feeds: desktop uses [ParfaitScrollbar] directly, while
/// touch platforms attach it only when a mouse is connected.
Widget platformScrollbar(
  TargetPlatform platform,
  Widget child,
  ScrollableDetails details,
) => switch (platform) {
  TargetPlatform.linux ||
  TargetPlatform.macOS ||
  TargetPlatform.windows => _desktopScrollbar(child, details),
  _ => mouseScrollbar(child, details),
};

ScrollController? _verticalScrollbarController(ScrollableDetails details) {
  final controller = details.controller;
  if (axisDirectionToAxis(details.direction) != Axis.vertical ||
      controller == null ||
      controller.positions.length > 1 ||
      controller.debugLabel == 'inner' ||
      controller.debugLabel == 'outer') {
    return null;
  }
  return controller;
}

Widget _desktopScrollbar(Widget child, ScrollableDetails details) {
  final controller = _verticalScrollbarController(details);
  if (controller == null) return child;
  return ParfaitScrollbar(controller: controller, child: child);
}

/// Holds the app's semantics pushes ([AppRootPipelineOwner.holdSemantics])
/// while the scrollable it wraps scrolls: a drag, a fling or an animated
/// scroll. Each push during a fling cost 7.5–11 ms of a frame with an
/// accessibility service on; the platform gets the final tree once the
/// scroll and the animations after it stop.
///
/// Every scroll behavior the app installs wraps its overscroll indicator in
/// it. A text control's scrollable turns the indicator off and is not held.
///
/// The hold follows the scroll position, not its notifications: a
/// scrollable unmounted or given a new position mid-scroll disposes the old
/// position without an end notification, and a missed release would keep
/// every later hold expired.
class ScrollSemanticsHold extends StatefulWidget {
  const ScrollSemanticsHold({super.key, required this.child});

  final Widget child;

  @override
  State<ScrollSemanticsHold> createState() => _ScrollSemanticsHoldState();
}

class _ScrollSemanticsHoldState extends State<ScrollSemanticsHold> {
  ScrollableState? _scrollable;
  ScrollPosition? _position;
  VoidCallback? _release;

  bool _onNotification(ScrollNotification notification) {
    if (notification is! ScrollStartNotification ||
        notification.depth != 0 ||
        _release != null) {
      return false;
    }
    // The notification comes from inside the scrollable; this widget sits
    // above its scope.
    final scrollable = notification.context
        ?.findAncestorStateOfType<ScrollableState>();
    final position = scrollable?.position;
    // A jump starts and ends in one call without ever scrolling.
    if (position == null || !position.isScrollingNotifier.value) return false;
    _scrollable = scrollable;
    _position = position..isScrollingNotifier.addListener(_onScrolling);
    _release = AppRootPipelineOwner.holdSemantics();
    return false;
  }

  void _onScrolling() {
    if (!_position!.isScrollingNotifier.value) _stop();
  }

  void _stop() {
    _position?.isScrollingNotifier.removeListener(_onScrolling);
    _position = null;
    _scrollable = null;
    _release?.call();
    _release = null;
  }

  @override
  void didUpdateWidget(ScrollSemanticsHold oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The scrollable rebuilds this right after replacing its position (new
    // physics); the new one takes over a running scroll without a start.
    final scrollable = _scrollable;
    if (scrollable == null || identical(scrollable.position, _position)) {
      return;
    }
    final next = scrollable.position;
    if (!next.isScrollingNotifier.value) return _stop();
    // Set and cleared together with [_scrollable].
    _position!.isScrollingNotifier.removeListener(_onScrolling);
    _position = next..isScrollingNotifier.addListener(_onScrolling);
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _onNotification,
        child: widget.child,
      );
}

/// The physics of the scrollable a text control (`SelectableText`,
/// `TextField`) keeps inside its [EditableText], or null for any other
/// scrollable. That scrollable takes its physics from the nearest scroll
/// behavior; always scrollable, text that fits followed the finger and the
/// page under it stayed put. Without that parent, text that fits takes no
/// drag and text that overflows still scrolls, with the app's bounce.
///
/// Every scroll behavior the app installs asks this first.
ScrollPhysics? textScrollPhysics(BuildContext context) =>
    context.findAncestorStateOfType<EditableTextState>() == null
    ? null
    : const FuncScrollPhysics(parent: RangeMaintainingScrollPhysics());

/// [child], a vertical scroll view, with a [Scrollbar] while a mouse is
/// connected: a wheel gives no sense of a list's length or place, and the
/// thumb drags. Touch-only devices keep the platform's bare lists.
///
/// NestedScrollView's coordinated controllers drive several positions and
/// cannot back one thumb; their views stay bare, as on desktop.
Widget mouseScrollbar(Widget child, ScrollableDetails details) {
  final controller = _verticalScrollbarController(details);
  if (controller == null) return child;
  return _MouseScrollbar(controller: controller, child: child);
}

class _MouseScrollbar extends StatefulWidget {
  const _MouseScrollbar({required this.controller, required this.child});

  final ScrollController controller;
  final Widget child;

  @override
  State<_MouseScrollbar> createState() => _MouseScrollbarState();
}

class _MouseScrollbarState extends State<_MouseScrollbar> {
  final MouseTracker _mouse = RendererBinding.instance.mouseTracker;

  /// Keeps the viewport's subtree, and every state in it, when a mouse
  /// coming or going adds or drops the scrollbar above it.
  final GlobalKey _viewportKey = GlobalKey();
  late bool _connected = _mouse.mouseIsConnected;

  @override
  void initState() {
    super.initState();
    _mouse.addListener(_onMouseChange);
  }

  @override
  void dispose() {
    _mouse.removeListener(_onMouseChange);
    super.dispose();
  }

  void _onMouseChange() {
    final connected = _mouse.mouseIsConnected;
    if (connected != _connected) setState(() => _connected = connected);
  }

  @override
  Widget build(BuildContext context) {
    final viewport = KeyedSubtree(key: _viewportKey, child: widget.child);
    if (!_connected) return viewport;
    return ParfaitScrollbar(controller: widget.controller, child: viewport);
  }
}

/// [BouncingScrollPhysics] whose fling stops at either end, the way the
/// feed's EasyRefresh footer does with `hitOver` off: a fling into the end
/// of a page that is loading more no longer overshoots and springs back
/// against the content arriving. A drag still pulls past the ends and
/// springs back on release.
class FuncScrollPhysics extends BouncingScrollPhysics {
  const FuncScrollPhysics({super.parent});

  @override
  FuncScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      FuncScrollPhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final simulation = super.createBallisticSimulation(position, velocity);
    // Out of range a drag left the page pulled past an end: spring back.
    if (simulation == null || position.outOfRange) return simulation;
    return _EdgeStopSimulation(
      simulation,
      min: position.minScrollExtent,
      max: position.maxScrollExtent,
    );
  }
}

/// [parent] calibrated for Android touch lists:
///
/// * Zero drag dead zone (`dragStartDistanceMotionThreshold => null`): Android
///   follows the finger immediately once touch slop is crossed, avoiding the
///   3.5px sticky hold of iOS `BouncingScrollPhysics`.
/// * Bounded linear momentum carry: keeps rapid consecutive swipes smooth and
///   responsive while capping carry at `1800 px/s` (eliminating the quadratic
///   fling explosion of stock `BouncingScrollPhysics`, 11-05).
class AndroidDragPhysics extends ScrollPhysics {
  const AndroidDragPhysics({required ScrollPhysics super.parent});

  static const double _carryFactor = 0.35;
  static const double _maxCarryVelocity = 1800.0;

  @override
  AndroidDragPhysics applyTo(ScrollPhysics? ancestor) =>
      AndroidDragPhysics(parent: buildParent(ancestor)!);

  @override
  double? get dragStartDistanceMotionThreshold => null;

  @override
  double carriedMomentum(double existingVelocity) {
    if (existingVelocity == 0.0) return 0.0;
    return existingVelocity.sign *
        math.min(existingVelocity.abs() * _carryFactor, _maxCarryVelocity);
  }
}

/// A pager's snap to its page on Material's default spatial spring
/// (damping ratio 0.9, stiffness 700): about 300 ms from release to the
/// end of the scroll. The framework's scroll spring (mass 0.5, stiffness
/// 100, overdamped) looks settled after about 0.45 s and ends the scroll
/// after about 0.7 s, and a pager builds its next pages only when the
/// scroll ends. ViewPager lands within 600 ms on a quintic ease-out.
///
/// Give it as a [PageView]'s physics: the page physics on top still picks
/// the target page and starts the snap at the release velocity, and the
/// app's list physics below keep their own spring for the bounce past the
/// first and last page. Like a fling, the snap carries on the finger's
/// motion, so the reduced-motion gate and the animation speed leave it
/// alone, as they leave ViewPager's scroller.
class PageSnapPhysics extends ScrollPhysics {
  const PageSnapPhysics({super.parent});

  static final _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 700,
    ratio: 0.9,
  );

  @override
  PageSnapPhysics applyTo(ScrollPhysics? ancestor) =>
      PageSnapPhysics(parent: buildParent(ancestor));

  @override
  SpringDescription get spring => _spring;
}

/// Runs [_inner] until it would leave [min]..[max], then rests at the edge.
class _EdgeStopSimulation extends Simulation {
  _EdgeStopSimulation(this._inner, {required this.min, required this.max})
    : super(tolerance: _inner.tolerance);

  final Simulation _inner;
  final double min;
  final double max;

  bool _past(double time) {
    final x = _inner.x(time);
    return x < min || x > max;
  }

  @override
  double x(double time) => clampDouble(_inner.x(time), min, max);

  @override
  double dx(double time) => _past(time) ? 0 : _inner.dx(time);

  @override
  bool isDone(double time) => _past(time) || _inner.isDone(time);
}

/// How much further than the device's touch slop a sideways pager's own
/// drag has to travel before it starts: Android's ViewPager uses the paging
/// slop, twice the touch slop. Against a vertical list starting at the
/// touch slop, a straight swipe steeper than about 27° (tan 0.5) scrolls
/// the list instead of paging. A single move that crosses both slops goes
/// to whichever recognizer handles it first, so this approximates the
/// ViewPager split rather than reproducing it.
const pagingSlopFactor = 2.0;

/// The gesture settings of a sideways pager's own drag: [device]'s touch
/// slop times [pagingSlopFactor]. A recognizer given these also takes its
/// default fling distance from them; keep the device slop there, or a
/// short quick flick stops counting.
DeviceGestureSettings pagingGestureSettings(DeviceGestureSettings? device) =>
    DeviceGestureSettings(
      touchSlop: (device?.touchSlop ?? kTouchSlop) * pagingSlopFactor,
    );

/// Gives [child], a [PageView], the paging slop ([pagingSlopFactor]) for
/// its own drag. Its Scrollable reads the slop from [MediaQuery]; each page
/// wraps itself in [PagingSlopPage] to get the device's slop back, so taps,
/// zooms and drags on the page keep theirs. The pager's fling distance
/// comes from its physics and stays unchanged.
class PagingSlop extends StatelessWidget {
  const PagingSlop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    final device = data.gestureSettings;
    return _DeviceGestureSettings(
      settings: device,
      child: MediaQuery(
        data: data.copyWith(gestureSettings: pagingGestureSettings(device)),
        child: child,
      ),
    );
  }
}

/// A page of a [PagingSlop] pager, back on the device's gesture settings
/// while [restore] holds.
///
/// A pan or scale recognizer on the page accepts at twice the touch slop,
/// which ties with the pager's paging slop, and the inner recognizer wins a
/// tie. Such a page (the viewer's zoomable image) passes false while the
/// pager can page, keeping its own slop above the pager's.
class PagingSlopPage extends StatelessWidget {
  const PagingSlopPage({super.key, this.restore = true, required this.child});

  final bool restore;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final device = context
        .dependOnInheritedWidgetOfExactType<_DeviceGestureSettings>()
        ?.settings;
    if (device == null) return child;
    final data = MediaQuery.of(context);
    // Always a MediaQuery, so flipping [restore] keeps the page's state.
    return MediaQuery(
      data: restore ? data.copyWith(gestureSettings: device) : data,
      child: child,
    );
  }
}

class _DeviceGestureSettings extends InheritedWidget {
  const _DeviceGestureSettings({required this.settings, required super.child});

  final DeviceGestureSettings settings;

  @override
  bool updateShouldNotify(_DeviceGestureSettings oldWidget) =>
      settings != oldWidget.settings;
}
