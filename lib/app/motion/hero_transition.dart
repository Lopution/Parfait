import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';

import '../../core/settings/theme_appearance_settings.dart'
    show GlassMaterialMode;
import '../layout/app_breakpoints.dart';
import '../navigation/func_page.dart' show FuncPage;
import '../navigation/home_shell_metrics.dart';
import '../navigation/route_animation.dart';
import '../ui/chrome/parfait_scaffold.dart';
import '../ui/glass/liquid_glass_layers.dart' show LiquidGlassSuppressionScope;
import '../ui/theme/glass_scope.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_shape.dart';
import '../widgets/app_top_bar.dart';
import 'hero_rect_clip.dart' show ParfaitRectCenterArcTween;
import 'liftable_chrome.dart';
import 'motion_tokens.dart';
import 'page_transitions.dart';

export 'liftable_chrome.dart'
    show HeroBarsCover, HeroChrome, LiftableBar, LiftableShadow;

part 'hero_lifted_bars.dart';

/// Shared artwork Hero tag and shuttle contract (`frontend/transitions.md`).
String illustHeroTag(String scope, int illustId) =>
    'IllustHero:$scope:$illustId';

/// Optional feed-preview [popChild] used only on Hero return flights.
class IllustHeroFlightChild extends StatelessWidget {
  const IllustHeroFlightChild({
    super.key,
    this.popChild,
    this.containsImage = false,
    this.edgeToEdge = false,
    required this.child,
  });

  final Widget child;
  final Widget? popChild;

  /// Whether the image is contained in a larger endpoint (the viewer's
  /// full-screen stage) rather than filling it. The image then has the
  /// other endpoint's shape, and [HeroLiftHole] cuts nothing out of the
  /// stage: it fades out whole.
  final bool containsImage;

  /// Whether the endpoint's page has no top chrome, not even a status
  /// strip (the viewer's black stage): a flight is clipped at the top of
  /// the screen there.
  final bool edgeToEdge;

  @override
  Widget build(BuildContext context) => child;
}

/// Feed-card end of the artwork Hero: borderless rounded clip (THEME-20).
/// The shared shuttle recognises it on the card side and lerps from
/// [borderRadius] to square on flight.
class IllustHeroCardFrame extends StatelessWidget {
  const IllustHeroCardFrame({
    super.key,
    this.cropAspect,
    this.topSquare = false,
    this.borderRadius = ParfaitShape.artwork,
    required this.child,
  });

  final Widget child;

  /// Set when the card shows only part of the image, the top of a taller
  /// one or the middle of a wider one: the image's width / height. The
  /// shuttle then lays the image out covering the flight rect, cut to it,
  /// instead of starting from a shrunken full frame.
  final double? cropAspect;

  /// Whether [child] is pixiv's square thumbnail of the work's top, a file
  /// of its own: the detail page starts from it alone, and a return brings
  /// it back over the top of the detail image as the flight nears the card.
  final bool topSquare;

  /// Corner radius on the card end; defaults to [ParfaitShape.artwork].
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) =>
      ClipRSuperellipse(borderRadius: borderRadius, child: child);
}

/// Tracks how much shared-element pages cover a route below them so flight
/// clips follow the visible page chrome.
abstract final class HeroPageCover {
  static final _covers =
      <
        Route<dynamic>,
        List<({Route<dynamic> page, Animation<double> opacity})>
      >{};

  static int _revision = 0;

  static void add(
    Route<dynamic> below,
    Route<dynamic> page,
    Animation<double> opacity,
  ) {
    (_covers[below] ??= []).add((page: page, opacity: opacity));
    _revision++;
  }

  static void remove(Route<dynamic> below, Route<dynamic> page) {
    final covers = _covers[below];
    if (covers == null) return;
    covers.removeWhere((cover) => cover.page == page);
    if (covers.isEmpty) _covers.remove(below);
    _revision++;
  }

  /// The pages over the innermost route in [cardRoutes] (innermost first).
  static List<({Route<dynamic> page, Animation<double> opacity})> _over(
    List<Route<dynamic>> cardRoutes,
  ) {
    for (final route in cardRoutes) {
      if (_covers[route] case final pages?) return pages;
    }
    return const [];
  }

  /// The cover over the card now, or null when no page registered one.
  static double? _of(List<Route<dynamic>> cardRoutes) {
    final covers = _over(cardRoutes);
    if (covers.isEmpty) return null;
    var best = covers[0].opacity.value;
    for (var i = 1; i < covers.length; i++) {
      final value = covers[i].opacity.value;
      if (value > best) best = value;
    }
    return best;
  }
}

/// Covers the flight rect at [aspect], top-aligned and horizontally centered.
class _CoverTopDelegate extends SingleChildLayoutDelegate {
  const _CoverTopDelegate({required this.aspect});

  /// The image's width / height.
  final double aspect;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final rect = constraints.biggest;
    final width = math.max(rect.width, rect.height * aspect);
    return BoxConstraints.tight(Size(width, width / aspect));
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      Offset((size.width - childSize.width) / 2, 0);

  @override
  bool shouldRelayout(_CoverTopDelegate oldDelegate) =>
      aspect != oldDelegate.aspect;
}

/// Conservative fallback for the home shell bottom navigation when the
/// Hero's context sits outside the shell — a plain MaterialApp in tests.
/// The normal path reads [HomeShellChrome.bottomBarExtent], so this only
/// serves scope-free hosts.
const _kHomeBottomNavHeight = 80.0;

/// The path of an artwork flight: the center rides a gentle quadratic arc
/// while both sides scale by the same progress so neither width nor height
/// lags behind the other.
RectTween illustHeroRectTween(Rect? begin, Rect? end) =>
    ParfaitRectCenterArcTween(begin: begin, end: end);

/// The curve of an artwork Hero in the page that opens or leaves (a
/// flight reads that end's curve), as both its `curve` and `reverseCurve`:
/// [MotionTokens.spatialCurve] turning where it is with the page's route
/// ([TurnCurve]), so an image sent back mid-flight goes home from where it
/// is instead of retracing the opening curve. One per route.
Curve illustHeroCurve(BuildContext context) {
  final route = RouteAnimationScope.of(context);
  if (route == null) return MotionTokens.spatialCurve;
  return _heroCurves[route] ??= TurnCurve(
    route,
    curve: MotionTokens.spatialCurve,
  );
}

final _heroCurves = Expando<TurnCurve>();

/// Shared artwork Hero flight (see `frontend/transitions.md`).
/// Clips the shuttle between endpoint viewports (or lifts card bars via
/// [_LiftedBars] on full-screen flights).
Widget illustHeroFlightShuttleBuilder(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final heroContext = direction == HeroFlightDirection.push
      ? toHeroContext
      : fromHeroContext;
  final hero = heroContext.widget as Hero;
  // Keep the image on its own layer while its clip updates every frame.
  final heroChild = hero.child;
  final shuttleChild =
      direction == HeroFlightDirection.pop &&
          heroChild is IllustHeroFlightChild &&
          heroChild.popChild != null
      ? heroChild.popChild!
      : heroChild;
  final child = RepaintBoundary(child: shuttleChild);
  // The card endpoint is the source on push and the destination on pop.
  final cardContext = direction == HeroFlightDirection.push
      ? fromHeroContext
      : toHeroContext;
  final cardHero = cardContext.widget;
  final cardChild = cardHero is Hero ? cardHero.child : null;
  // Detail and viewer are both square: only a flight to or from a card
  // rounds its corners.
  final cardFrame = cardChild is IllustHeroCardFrame ? cardChild : null;
  final cropAspect = cardFrame?.cropAspect;
  final returningSquare =
      direction == HeroFlightDirection.pop && cardFrame?.topSquare == true
      ? RepaintBoundary(child: cardFrame!.child)
      : null;
  // Resolve viewport/chrome geometry once before the flight starts.
  final size = _heroScreenSize(flightContext, fromHeroContext, toHeroContext);
  final fromHome = _heroIsHomeSide(fromHeroContext);
  final toHome = _heroIsHomeSide(toHeroContext);
  final homeContext = fromHome
      ? fromHeroContext
      : (toHome ? toHeroContext : null);
  final visibleExtent = homeContext == null
      ? null
      : HomeShellChrome.maybeOf(homeContext)?.bottomBarVisibleExtent;
  final floatingBottom =
      homeContext != null &&
      LiftableBar.hasFloating(_LiftedBars._routesAround(homeContext));
  Rect? endpoint(BuildContext ctx, bool isHome) {
    if (size.isEmpty) return null;
    Rect? fb;
    Rect getFb() => fb ??= _fallbackHeroEndpoint(flightContext, ctx, size);
    return _heroMeasuredViewport(
          flightContext,
          ctx,
          size,
          isHome: isHome,
          chrome: getFb,
        ) ??
        getFb();
  }

  final from = endpoint(fromHeroContext, fromHome);
  final to = endpoint(toHeroContext, toHome);
  final fromBox = _heroScreenRect(fromHeroContext)?.size;
  final toBox = _heroScreenRect(toHeroContext)?.size;
  final cardIsFrom = identical(cardContext, fromHeroContext);
  final otherContext = cardIsFrom ? toHeroContext : fromHeroContext;
  final otherRoute = ModalRoute.of(otherContext);
  final otherSettings = otherRoute?.settings;
  final toBoundedOverlay =
      FuncPage.isBoundedOverlayRoute(otherRoute) ||
      (otherSettings is FuncPage &&
          otherSettings.boundedOverlayOnWide &&
          !(otherRoute?.isFirst ?? true) &&
          AppBreakpoints.useBoundedDetailOverlayOf(
            cardContext,
            HomeShellChrome.contentSizeOf(cardContext),
          ));
  // A card's flight to and from a full-screen page lifts the card page's bars
  // over the image ([_LiftedBars]); a wide bounded modal overlay or an iOS
  // shared-element canvas drag dismiss already exposed the underlying feed and
  // its bars in place behind a partial backdrop.
  final fromDraggedCanvas = FuncPage.hasCanvasDragOffset(otherRoute);
  final liftBars =
      cardFrame == null || size.isEmpty || toBoundedOverlay || fromDraggedCanvas
      ? null
      : () => _LiftedBars.capture(
          flightContext: flightContext,
          card: cardContext,
          push: direction == HeroFlightDirection.push,
          viewport: cardIsFrom ? from : to,
          size: size,
          home: cardIsFrom ? fromHome : toHome,
          visibleExtent: visibleExtent,
        );
  Widget shaped = cropAspect == null
      ? child
      : CustomSingleChildLayout(
          delegate: _CoverTopDelegate(aspect: cropAspect),
          child: child,
        );
  if (returningSquare != null) {
    shaped = Stack(
      fit: StackFit.expand,
      children: [
        shaped,
        Align(
          alignment: Alignment.topCenter,
          child: AspectRatio(
            aspectRatio: 1,
            child: DirectFadeTransition(
              opacity: _TopSquareOpacity(animation, direction),
              child: returningSquare,
            ),
          ),
        ),
      ],
    );
  }
  Widget buildShuttle(_LiftedEndpointsState lifted) {
    final bars = lifted._bars;
    final openFrom =
        (bars != null && cardIsFrom) || (fromDraggedCanvas && !cardIsFrom);
    final openTo = bars != null && !cardIsFrom;
    return _HeroShuttleFrame(
      key: const ValueKey('illust-hero-shuttle'),
      animation: animation,
      read: (boxSize) {
        final progress =
            _progressBySize(boxSize, fromBox, toBox) ??
            _routeProgress(animation.value, direction);
        final detail = cardIsFrom ? progress : 1 - progress;
        lifted._holdPages();
        final cover = lifted._cover();
        final clipT = bars != null || cover == null || fromDraggedCanvas
            ? progress
            : (cardIsFrom ? cover : 1 - cover);
        return (
          clip: _heroFlightClipRect(
            flightContext,
            fromHeroContext,
            toHeroContext,
            clipT,
            size: size,
            from: openFrom ? Offset.zero & size : from,
            to: openTo ? Offset.zero & size : to,
            fromHome: fromHome && !openFrom && !floatingBottom,
            toHome: toHome && !openTo && !floatingBottom,
            visibleExtent: visibleExtent,
          ),
          radius: cardFrame == null
              ? null
              : _cardRadiusAt(detail, cardFrame.borderRadius),
          crop: cropAspect != null,
          detail: detail,
        );
      },
      children: [
        shaped,
        if (bars != null && bars.bars.isNotEmpty)
          _LiftedBarsPaint(bars: bars, shown: 1),
        if (bars?.floatingGlass case final fg?)
          LiftedFloatingGlass(
            key: const ValueKey('hero-lifted-floating-glass'),
            rect: fg.rect,
            slideDistance: fg.slideDistance,
            shown: 1,
            child: LiftableBar.bypass(child: Builder(builder: fg.builder)),
          ),
      ],
    );
  }

  // The shuttle is mounted for exactly the flight, keeping the endpoints lifted
  // out of their pages.
  return _LiftedEndpoints(
    from: fromHeroContext,
    to: toHeroContext,
    card: cardContext,
    liftBars: liftBars,
    builder: buildShuttle,
  );
}

/// Keeps both endpoints of one flight lifted out of their pages
/// ([HeroLiftHole]), and the chrome over them hidden ([HeroChrome]), for
/// as long as the shuttle is mounted. A diverted flight rebuilds the
/// shuttle in place with its new endpoints.
class _LiftedEndpoints extends StatefulWidget {
  const _LiftedEndpoints({
    required this.from,
    required this.to,
    required this.card,
    required this.liftBars,
    required this.builder,
  });

  final BuildContext from;
  final BuildContext to;

  /// The endpoint on the route below: [from] or [to].
  final BuildContext card;

  /// Captures the card page's bars to draw over the image; null for a
  /// flight that lifts none.
  final _LiftedBars? Function()? liftBars;
  final Widget Function(_LiftedEndpointsState state) builder;

  @override
  State<_LiftedEndpoints> createState() => _LiftedEndpointsState();
}

class _LiftedEndpointsState extends State<_LiftedEndpoints> {
  final _releases = <VoidCallback>[];
  final _held = <Object>{};
  final _checkedChrome = <Object>{};

  List<Route<dynamic>> _cardRoutes = const [];
  int _heldCoverRev = -1;
  int _heldChromeRev = -1;
  Rect? _pageRect;
  _LiftedBars? _bars;

  BuildContext? get _livePage {
    if (!mounted ||
        !widget.card.mounted ||
        !widget.from.mounted ||
        !widget.to.mounted) {
      return null;
    }
    final p = identical(widget.card, widget.from) ? widget.to : widget.from;
    return p.mounted ? p : null;
  }

  void _lift() {
    final page = _livePage;
    if (page == null) return;
    _cardRoutes = _LiftedBars._routesAround(widget.card);
    _heldCoverRev = -1;
    _pageRect = _heroScreenRect(page);
    _releases.addAll([
      ?HeroLiftHole.lift(widget.from),
      ?HeroLiftHole.lift(widget.to),
    ]);
    if ((_bars, ModalRoute.of(page)) case (final bars?, final route?)) {
      HeroBarsCover.cover(
        route,
        _uncoveredBands(bars.rects, [
          for (final r in bars.routes) ...LiftableBar.onRoute(r),
        ]),
      );
      _releases.add(() => HeroBarsCover.uncover(route));
    }
    if (_bars case final bars?) {
      if (_unclipCard(widget.card, bars) case final restore?) {
        _releases.add(restore);
      }
    }
    final hasFloating = _bars?.hasFloating ?? false;
    for (final route in _bars?.routes ?? const <Route<dynamic>>[]) {
      _releases.add(LiftableShadow.lift(route, floating: hasFloating));
    }
    _holdOver(ModalRoute.of(widget.card), _heroScreenRect(widget.card));
    _holdOver(ModalRoute.of(page), _pageRect);
  }

  void _holdPages() {
    if (_livePage == null) return;
    final coverRev = HeroPageCover._revision;
    final chromeRev = HeroChrome.registryRevision;
    if (_heldCoverRev == coverRev && _heldChromeRev == chromeRev) return;
    var allChecked = true;
    for (final cover in HeroPageCover._over(_cardRoutes)) {
      _holdOver(cover.page, _pageRect);
      if (!HeroChrome.allSizedChecked(cover.page, _checkedChrome)) {
        allChecked = false;
      }
    }
    if (allChecked) {
      _heldCoverRev = coverRev;
      _heldChromeRev = chromeRev;
    }
  }

  double? _cover() => HeroPageCover._of(_cardRoutes);

  void _holdOver(Route<dynamic>? route, Rect? rect) {
    if (!mounted) return;
    _releases.addAll(
      HeroChrome.holdOver(route, rect, _held, checked: _checkedChrome),
    );
  }

  void _release() {
    for (final release in _releases) {
      release();
    }
    _releases.clear();
    _held.clear();
    _checkedChrome.clear();
    _heldCoverRev = -1;
    _heldChromeRev = -1;
  }

  @override
  void initState() {
    super.initState();
    _bars = widget.liftBars?.call();
    _lift();
  }

  @override
  void didUpdateWidget(_LiftedEndpoints oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.from, widget.from) ||
        !identical(oldWidget.to, widget.to) ||
        !identical(oldWidget.card, widget.card)) {
      _release();
      _bars?.dispose();
      _bars = widget.liftBars?.call();
      _lift();
    }
  }

  // Released as the flight's overlay drops the shuttle, in that frame's
  // build: the lifted copies go in that frame, so the bars, clips and
  // chrome come back in it. Released in dispose, after its paint, the bars
  // stayed out one frame with nothing standing for them, a flash (11-05).
  @override
  void deactivate() {
    _release();
    super.deactivate();
  }

  // Moved with a GlobalKey (a branch navigator across a layout breakpoint),
  // the endpoints' render objects attach only after this, and lay out anew
  // in this frame: lift again once they have.
  @override
  void activate() {
    super.activate();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _release();
      _lift();
    });
  }

  @override
  void dispose() {
    // Guarantee LiftableShadow._lifted and HeroBarsCover._covered are always
    // released even if a post-frame activate callback re-lifted right before
    // teardown, so FuncBottomNav's LiftableBar can never stay permanently hidden.
    _release();
    _bars?.dispose();
    _bars = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(this);
}

/// Cuts lifted Hero endpoints out of a leaving page's content (`containsImage`
/// endpoints fade whole instead of cutting a hole).
class HeroLiftHole extends SingleChildRenderObjectWidget {
  const HeroLiftHole({super.key, required this.animation, super.child});

  /// The page's own route controller, not its animation: the animation
  /// reports complete for the frame a Hero measures the opening page.
  /// The hole opens only while it runs after the page has landed.
  final Animation<double> animation;

  /// Cuts the Hero endpoint at [heroContext] out of its page until the
  /// returned callback runs. Null when the endpoint is in no such page or
  /// contains its image.
  static VoidCallback? lift(BuildContext heroContext) {
    if (!heroContext.mounted) return null;
    final page = heroContext
        .findAncestorRenderObjectOfType<_RenderHeroLiftHole>();
    final box = heroContext.findRenderObject();
    final hero = heroContext.widget;
    final flightChild = hero is Hero ? hero.child : null;
    if (page == null ||
        box is! RenderBox ||
        (flightChild is IllustHeroFlightChild && flightChild.containsImage)) {
      return null;
    }
    page._add(box);
    return () => page._remove(box);
  }

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeroLiftHole(animation);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderHeroLiftHole).animation = animation;
  }
}

class _RenderHeroLiftHole extends RenderProxyBox {
  _RenderHeroLiftHole(this._animation);

  Animation<double> _animation;
  set animation(Animation<double> value) {
    if (identical(value, _animation)) return;
    if (attached) {
      _animation.removeStatusListener(_onStatus);
      value.addStatusListener(_onStatus);
    }
    _animation = value;
    markNeedsPaint();
  }

  /// The lifted endpoints' Hero placeholder boxes.
  final _lifts = <RenderBox>[];
  final _clip = LayerHandle<ClipPathLayer>();

  void _add(RenderBox lift) {
    _lifts.add(lift);
    if (attached) markNeedsPaint();
  }

  void _remove(RenderBox lift) {
    if (_lifts.remove(lift) && attached) markNeedsPaint();
  }

  /// Whether the page has been fully shown: only then does a flight lift
  /// the image off it.
  bool _landed = false;

  void _onStatus(AnimationStatus status) {
    if (status.isCompleted) _landed = true;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (_animation.isCompleted) _landed = true;
    _animation.addStatusListener(_onStatus);
  }

  @override
  void detach() {
    _animation.removeStatusListener(_onStatus);
    super.detach();
  }

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }

  /// Where the lifted images sit in this page, or null for no hole.
  Rect? _hole() {
    if (!_landed || _animation.isCompleted) return null;
    Rect? hole;
    for (final box in _lifts) {
      if (!box.attached || !box.hasSize) continue;
      final rect = MatrixUtils.transformRect(
        box.getTransformTo(this),
        Offset.zero & box.size,
      );
      hole = hole?.expandToInclude(rect) ?? rect;
    }
    return hole;
  }

  Rect? _cachedBounds;
  Rect? _cachedHole;
  Path? _cachedPath;

  @override
  void paint(PaintingContext context, Offset offset) {
    final hole = _hole();
    if (child == null || hole == null) {
      _clip.layer = null;
      _cachedBounds = null;
      _cachedHole = null;
      _cachedPath = null;
      super.paint(context, offset);
      return;
    }
    final bounds = Offset.zero & size;
    final path =
        _cachedBounds == bounds && _cachedHole == hole && _cachedPath != null
        ? _cachedPath!
        : (_cachedPath = Path()
            ..fillType = PathFillType.evenOdd
            ..addRect(bounds)
            ..addRect(hole));
    _cachedBounds = bounds;
    _cachedHole = hole;
    _clip.layer = context.pushClipPath(
      needsCompositing,
      offset,
      bounds,
      path,
      super.paint,
      clipBehavior: Clip.hardEdge,
      oldLayer: _clip.layer,
    );
  }
}

/// The measured viewport clip for one flight endpoint, or null when the
/// endpoint is not laid out yet (detached route on the first flight frame).
/// Null keeps the fallback path in [_heroFlightClipRect].
Rect? _heroMeasuredViewport(
  BuildContext flightContext,
  BuildContext heroContext,
  Size size, {
  required bool isHome,
  Rect Function()? chrome,
}) {
  RenderObject? renderObject = heroContext.findRenderObject();
  RenderSliver? viewportSliver;
  while (renderObject != null) {
    if (renderObject is RenderSliver) {
      // The first sliver above the Hero belongs to the nearest viewport. Its
      // approximate paint clip includes NestedScrollView overlap (for
      // example a pinned profile tab row), which viewport.size alone misses.
      viewportSliver ??= renderObject;
    }
    if (renderObject is RenderViewportBase &&
        renderObject.axis == Axis.vertical &&
        renderObject.hasSize) {
      try {
        final localClip =
            viewportSliver == null || viewportSliver.geometry == null
            ? Offset.zero & renderObject.size
            : renderObject.describeApproximatePaintClip(viewportSliver) ??
                  (Offset.zero & renderObject.size);
        final bounds = MatrixUtils.transformRect(
          renderObject.getTransformTo(null),
          localClip,
        );
        if (bounds.isFinite && bounds.height > 0) {
          final viewportBounds = Rect.fromLTRB(
            0,
            bounds.top.clamp(0.0, size.height).toDouble(),
            size.width,
            bounds.bottom.clamp(0.0, size.height).toDouble(),
          );
          // Combine viewport clip with endpoint chrome (edge-to-edge/pinned headers).
          final chromeRect =
              chrome?.call() ??
              _fallbackHeroEndpoint(flightContext, heroContext, size);
          final top = math.max(viewportBounds.top, chromeRect.top);
          final bottom = isHome
              ? viewportBounds.bottom
              : math.min(viewportBounds.bottom, chromeRect.bottom);
          if (bottom > top) {
            return Rect.fromLTRB(0, top, size.width, bottom);
          }
          return viewportBounds;
        }
      } on Object {
        // The route may be detached while a diverted flight is being
        // measured. A null result keeps recomputing on the next frame.
      }
      return null;
    }
    renderObject = renderObject.parent;
  }
  return null;
}

/// Occlusion clip rect for one frame of a Hero flight (home bottom uses live
/// [visibleExtent]; horizontal route-slide transforms are ignored).
Rect _heroFlightClipRect(
  BuildContext flightContext,
  BuildContext fromContext,
  BuildContext toContext,
  double progress, {
  required Size size,
  Rect? from,
  Rect? to,
  bool fromHome = false,
  bool toHome = false,
  ValueListenable<double>? visibleExtent,
}) {
  if (size.isEmpty) return Rect.zero;
  final screen = Offset.zero & size;
  var fromRect =
      from ?? _fallbackHeroEndpoint(flightContext, fromContext, size);
  var toRect = to ?? _fallbackHeroEndpoint(flightContext, toContext, size);

  if (fromHome) fromRect = _capHeroBottom(fromRect, size, visibleExtent);
  if (toHome) toRect = _capHeroBottom(toRect, size, visibleExtent);
  final top = _lerp(
    fromRect.top,
    toRect.top,
    progress,
  ).clamp(0.0, size.height).toDouble();
  final bottom = _lerp(
    fromRect.bottom,
    toRect.bottom,
    progress,
  ).clamp(0.0, size.height).toDouble();
  if (bottom <= top) return screen;
  return Rect.fromLTRB(0, top, size.width, bottom).intersect(screen);
}

double _lerp(double begin, double end, double t) => begin + (end - begin) * t;

Size _heroScreenSize(
  BuildContext flightContext,
  BuildContext fromContext,
  BuildContext toContext,
) {
  for (final context in [flightContext, fromContext, toContext]) {
    final size = MediaQuery.maybeSizeOf(context);
    if (size != null && size.isFinite && !size.isEmpty) return size;
  }
  final navigator = Navigator.maybeOf(flightContext);
  final renderObject = navigator?.context.findRenderObject();
  if (renderObject is RenderBox && renderObject.hasSize) {
    try {
      final bounds = MatrixUtils.transformRect(
        renderObject.getTransformTo(null),
        Offset.zero & renderObject.size,
      );
      if (bounds.isFinite && !bounds.isEmpty) return bounds.size;
    } on Object {
      // A detached overlay has no usable global transform. Returning an
      // empty size below makes the clip a safe no-op instead of throwing
      // during a route transition.
    }
  }
  return Size.zero;
}

Rect _fallbackHeroEndpoint(
  BuildContext flightContext,
  BuildContext heroContext,
  Size size,
) {
  final top = _heroTopChrome(flightContext, heroContext);
  final bottom = _heroIsHomeSide(heroContext)
      ? _capHeroBottom(
          Offset.zero & size,
          size,
          HomeShellChrome.maybeOf(heroContext)?.bottomBarVisibleExtent,
        ).bottom
      : size.height;
  return Rect.fromLTRB(0, top, size.width, bottom);
}

/// Status bar + app bar + pinned header of one flight end.
double _heroTopChrome(BuildContext flightContext, BuildContext heroContext) {
  final hero = heroContext.widget;
  final flightChild = hero is Hero ? hero.child : null;
  if (flightChild is IllustHeroFlightChild && flightChild.edgeToEdge) return 0;
  // The device's status inset, from the flight's overlay: a page's own
  // MediaQuery has it zeroed below an app bar, and behind one
  // (`extendBodyBehindAppBar`).
  final statusTop =
      MediaQuery.maybeViewPaddingOf(flightContext)?.top ??
      MediaQuery.maybePaddingOf(flightContext)?.top ??
      MediaQuery.maybeViewPaddingOf(heroContext)?.top ??
      MediaQuery.maybePaddingOf(heroContext)?.top ??
      0;
  final scaffold = heroContext.findAncestorWidgetOfExactType<ParfaitScaffold>();
  final appBar = scaffold?.appBar;
  // A see-through toolbar over artwork hides nothing: the image lands
  // under it. Its status strip stays opaque.
  if (appBar is AppTopBar && !appBar.occludesContent) {
    return statusTop + _pinnedHeaderChrome(heroContext, statusTop);
  }
  final appBarChrome = appBar is AppTopBar
      ? appBar.resolvedHeight(heroContext)
      : appBar?.preferredSize.height ?? 0.0;
  return statusTop + appBarChrome + _pinnedHeaderChrome(heroContext, statusTop);
}

/// Whether this flight endpoint lives on a branch-root route — the only
/// place the floating shell bottom bar exists.
bool _heroIsHomeSide(BuildContext heroContext) =>
    ModalRoute.of(heroContext)?.isFirst ?? false;

/// Applies the home-side bottom cap to one endpoint rect for the current
/// frame. With the shell's live [visibleExtent] the bar's real covered
/// height wins; scope-free hosts keep the static conservative constant.
Rect _capHeroBottom(Rect rect, Size size, ValueListenable<double>? extent) {
  final limit = extent != null
      ? size.height - extent.value
      : (size.height - _kHomeBottomNavHeight).clamp(0.0, size.height);
  if (rect.bottom <= limit) return rect;
  return Rect.fromLTRB(
    rect.left,
    rect.top,
    rect.right,
    math.max(rect.top, limit.toDouble()),
  );
}

/// Collapsed height of pinned persistent headers in the landing page's scroll
/// containers, minus the status inset. A profile Hero lives in the inner
/// [CustomScrollView] of a [NestedScrollView], so looking at only one of
/// those ancestors misses the profile header (the profile-specific hard-cut
/// regression). Include both layers; the render viewport remains the source
/// of truth when it can provide an overlap-aware paint clip.
double _pinnedHeaderChrome(BuildContext context, double statusInset) {
  double fromSliver(SliverPersistentHeader header) {
    final h = header.delegate.minExtent;
    return h > 0 ? h : 0;
  }

  double total = 0;
  // Any CustomScrollView, subtypes too: feeds use DeferredCacheScrollView.
  CustomScrollView? scroll;
  context.visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is! CustomScrollView) return true;
    scroll = widget;
    return false;
  });
  if (scroll case final scroll?) {
    for (final sliver in scroll.slivers) {
      if (sliver is SliverPersistentHeader && sliver.pinned) {
        total += fromSliver(sliver);
      }
    }
  }
  final nested = context.findAncestorWidgetOfExactType<NestedScrollView>();
  if (nested != null) {
    for (final sliver in nested.headerSliverBuilder(context, false)) {
      if (sliver is SliverPersistentHeader && sliver.pinned) {
        total += fromSliver(sliver);
      }
    }
  }
  return total > 0 ? math.max(0, total - statusInset) : 0;
}

const _illustHeroBorderRadius = ParfaitShape.artwork;

/// The card end's corner radius [detailProgress] of the way to the detail
/// end: [cardRadius] → square 0. A constant radius used to land rounded then
/// snap square on push.
BorderRadius _cardRadiusAt(
  double detailProgress, [
  BorderRadius cardRadius = _illustHeroBorderRadius,
]) => BorderRadius.lerp(cardRadius, BorderRadius.zero, detailProgress)!;

/// When a top-square card's own thumbnail comes back over the detail
/// image, in the time of a return: Android's `MaterialContainerTransform`
/// fades a return's start view back over 60–90%. Whatever quality the
/// detail shows, the flight lands on the card's own file.
const _topSquareReturn = Interval(0.6, 0.9);

/// Flight progress from the route [value]: it runs 0→1 on push and 1→0
/// on pop.
double _routeProgress(double value, HeroFlightDirection direction) {
  final push = direction == HeroFlightDirection.push;
  if (!value.isFinite) return push ? 1 : 0;
  final clamped = value.clamp(0.0, 1.0).toDouble();
  return push ? clamped : 1 - clamped;
}

/// The Hero box at [context] on screen, transforms included (a pressed
/// card is scaled down), as the Hero measures its flight rect; null
/// before layout.
Rect? _heroScreenRect(BuildContext context) {
  if (!context.mounted) return null;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

/// How far a shuttle of [size] is from the [from] size towards the [to]
/// size, or null when the two differ too little to tell.
double? _progressBySize(Size size, Size? from, Size? to) {
  if (from == null || to == null) return null;
  final dw = to.width - from.width;
  final dh = to.height - from.height;
  final span = dw * dw + dh * dh;
  if (span < _minSizeSpan * _minSizeSpan) return null;
  final along =
      ((size.width - from.width) * dw + (size.height - from.height) * dh) /
      span;
  return along.clamp(0.0, 1.0).toDouble();
}

/// The smallest size change between two endpoints, in logical pixels, that
/// [_progressBySize] reads progress from.
const _minSizeSpan = 16.0;

class _TopSquareOpacity extends Animation<double>
    with AnimationWithParentMixin<double> {
  _TopSquareOpacity(this.parent, this.direction);
  @override
  final Animation<double> parent;
  final HeroFlightDirection direction;
  @override
  double get value =>
      _topSquareReturn.transform(_routeProgress(parent.value, direction));
}

/// Shared-element shuttle driver: updates clip, corner radius, and lifted bars in paint.
typedef _ShuttleRead =
    ({Rect clip, BorderRadius? radius, bool crop, double detail}) Function(
      Size,
    );

class _HeroShuttleFrame extends MultiChildRenderObjectWidget {
  const _HeroShuttleFrame({
    super.key,
    required this.animation,
    required this.read,
    required super.children,
  });
  final Animation<double> animation;
  final _ShuttleRead read;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeroShuttle(animation, read);
  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderHeroShuttle r,
  ) => r.update(animation, read);
}

class _ShuttleParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderHeroShuttle extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _ShuttleParentData> {
  _RenderHeroShuttle(this._animation, this._read);
  Animation<double> _animation;
  _ShuttleRead _read;
  final _outer = LayerHandle<ClipRectLayer>();
  final _shape = LayerHandle<ClipRSuperellipseLayer>();
  final _crop = LayerHandle<ClipRectLayer>();

  void update(Animation<double> next, _ShuttleRead read) {
    if (!identical(_animation, next) && attached) {
      _animation.removeListener(markNeedsPaint);
      next.addListener(markNeedsPaint);
    }
    _animation = next;
    _read = read;
    markNeedsPaint();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ShuttleParentData) {
      child.parentData = _ShuttleParentData();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _animation.removeListener(markNeedsPaint);
    super.detach();
  }

  void _clearClips() {
    _outer.layer = _shape.layer = _crop.layer = null;
  }

  @override
  void dispose() {
    _clearClips();
    super.dispose();
  }

  @override
  void performLayout() {
    for (var c = firstChild; c != null; c = childAfter(c)) {
      c.layout(constraints, parentUsesSize: false);
    }
    size = constraints.biggest;
  }

  @override
  bool get needsCompositing => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final art = firstChild;
    if (art == null || size.isEmpty) return _clearClips();
    final s = _read(size);
    final bounds = Offset.zero & size;
    final clip = s.clip.shift(-localToGlobal(Offset.zero));
    if (clip.isEmpty) {
      _clearClips();
    } else {
      _outer.layer = context.pushClipRect(
        true,
        offset,
        clip,
        (ctx, off) {
          if (s.radius case final r?) {
            _crop.layer = null;
            _shape.layer = ctx.pushClipRSuperellipse(
              true,
              off,
              bounds,
              r.toRSuperellipse(bounds),
              (c, o) => c.paintChild(art, o),
              oldLayer: _shape.layer,
            );
          } else if (s.crop) {
            _shape.layer = null;
            _crop.layer = ctx.pushClipRect(
              true,
              off,
              bounds,
              (c, o) => c.paintChild(art, o),
              oldLayer: _crop.layer,
            );
          } else {
            _shape.layer = _crop.layer = null;
            ctx.paintChild(art, off);
          }
        },
        clipBehavior: Clip.hardEdge,
        oldLayer: _outer.layer,
      );
    }
    final shown = 1 - s.detail;
    for (var c = childAfter(art); c != null; c = childAfter(c)) {
      if (c is _RenderLiftedBars) {
        c._shown = shown;
        context.paintChild(c, offset);
      } else if (c is RenderLiftedFloatingGlass) {
        c.setShownForPaint(shown);
        context.paintChild(c, offset);
      }
    }
  }
}
