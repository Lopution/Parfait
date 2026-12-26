part of 'hero_transition.dart';

/// The card page's bars, lifted over a card's Hero flight so the image passes
/// under them while they slide off screen. Floating capsule bars (`LiftableBar`
/// with `floating: true`) capture only their own isolated `RepaintBoundary`
/// with transparent corners so artwork behind the capsule is never frozen into
/// an opaque slab.
typedef _LiftedFloatingGlassSpec = ({
  Rect rect,
  double slideDistance,
  WidgetBuilder builder,
});

class _LiftedBars {
  _LiftedBars(
    this.bars,
    this.background, {
    required this.routes,
    bool liftedFloating = false,
    this.floatingGlass,
  }) : _liftedFloating = liftedFloating;

  final List<Route<dynamic>> routes;
  final List<_LiftedBar> bars;
  final Color background;
  final bool _liftedFloating;
  final _LiftedFloatingGlassSpec? floatingGlass;

  List<Rect> get rects => [
    for (final b in bars)
      if (!b.transparent) b.rect,
  ];
  bool get hasFloating =>
      _liftedFloating ||
      floatingGlass != null ||
      bars.any((b) => b.transparent);

  void dispose() {
    for (final bar in bars) {
      bar.image.dispose();
    }
  }

  static _LiftedBars? capture({
    required BuildContext flightContext,
    required BuildContext card,
    required bool push,
    required Rect? viewport,
    required Size size,
    required bool home,
    required ValueListenable<double>? visibleExtent,
  }) {
    if (viewport == null) return null;
    final page = _pageBoundary(card);
    if (page == null) return null;
    final across = MatrixUtils.transformRect(
      page.getTransformTo(null),
      Offset.zero & page.size,
    ).intersect(Offset.zero & size);
    final shown = home
        ? _capHeroBottom(viewport, size, visibleExtent)
        : viewport;
    final bands = [
      (
        rect: Rect.fromLTRB(across.left, across.top, across.right, shown.top),
        up: true,
      ),
      (
        rect: Rect.fromLTRB(
          across.left,
          shown.bottom,
          across.right,
          across.bottom,
        ),
        up: false,
      ),
    ].where((band) => band.rect.width >= 1 && band.rect.height >= 1).toList();
    if (bands.isEmpty) return null;
    _LayerSource? source;
    _LayerSource? resolveSource() =>
        source ??= push ? _screenLayer(card) : _pageLayer(card, page);
    final routes = _routesAround(card);
    final glassActive =
        (GlassScope.maybeOf(flightContext) ?? GlassScope.of(card)) !=
            GlassMaterialMode.none &&
        !LiquidGlassSuppressionScope.isSuppressedOf(flightContext);
    final shadows = [for (final r in routes) ...LiftableShadow.castOn(r)];
    final cappedDpr = math.min(MediaQuery.devicePixelRatioOf(card), 1.5);
    final captured = <_LiftedBar>[];
    _LiftedFloatingGlassSpec? floatingGlass;
    var liftedFloating = false;
    for (final (:rect, :up) in bands) {
      if (!up && LiftableBar.hasFloating(routes)) {
        liftedFloating = true;
        final live = glassActive
            ? LiftableBar.describeFloatingLiveIn(routes)
            : null;
        if (live != null) {
          floatingGlass = (
            rect: live.rect,
            slideDistance: math.max(
              live.rect.height,
              rect.bottom - live.rect.top,
            ),
            builder: live.builder,
          );
          continue;
        }
        final src = resolveSource();
        if (src == null) continue;
        final floating = LiftableBar.captureFloatingLifted(
          routes: routes,
          band: rect,
          screenSize: size,
          dpr: cappedDpr,
          captureScreenRect: (r) =>
              src.layer.toImageSync(src.toLayer(r), pixelRatio: src.pixelRatio),
        );
        if (floating != null) {
          captured.add(
            _LiftedBar(
              floating.rect,
              floating.image,
              up: false,
              shadows: floating.shadows,
              transparent: true,
              clipBorderRadius: floating.clipBorderRadius,
              slideDistance: floating.slideDistance,
            ),
          );
        }
        continue;
      }
      final src = resolveSource();
      if (src == null) continue;
      captured.add(
        _LiftedBar(
          rect,
          src.layer.toImageSync(src.toLayer(rect), pixelRatio: src.pixelRatio),
          up: up,
          shadows: _shadowAt(shadows, rect, up: up),
        ),
      );
    }
    if (captured.isEmpty && floatingGlass == null) return null;
    return _LiftedBars(
      captured,
      ParfaitTheme.colorsOf(card).surfaces.pageGallery,
      routes: routes,
      liftedFloating: liftedFloating,
      floatingGlass: floatingGlass,
    );
  }

  /// [context]'s route, then the route of each Navigator it sits in.
  static List<Route<dynamic>> _routesAround(BuildContext context) => [
    for (
      var route = ModalRoute.of(context);
      route != null;
      route = switch (route.navigator?.context) {
        final outer? => ModalRoute.of(outer),
        null => null,
      }
    )
      route,
  ];

  /// The shadow a bar of the page casts over the card's viewport from
  /// [band]'s inner edge: the bottom bar's up, a scrolled-under top bar's
  /// down.
  static List<BoxShadow> _shadowAt(
    List<({Rect rect, List<BoxShadow> shadows})> cast,
    Rect band, {
    required bool up,
  }) {
    for (final (:rect, :shadows) in cast) {
      final edge = up ? rect.bottom - band.bottom : rect.top - band.top;
      if (edge.abs() <= _edgeTolerance) return shadows;
    }
    return const [];
  }

  /// How far, in logical pixels, a bar's edge may lie from a band's and
  /// still be that band's edge (rounding of the captured rects).
  static const _edgeTolerance = 1.0;

  static RenderRepaintBoundary? _pageBoundary(BuildContext card) {
    final boundary = ModalRoute.of(card)?.subtreeContext?.findRenderObject();
    return boundary is RenderRepaintBoundary && boundary.hasSize
        ? boundary
        : null;
  }

  // The bands alone are captured from the layers last composited, so the
  // takeoff frame rasterizes two strips, not a whole page. Neither layer
  // exposes a public accessor.

  static _LayerSource? _screenLayer(BuildContext card) {
    RenderObject? node = card.findRenderObject();
    while (node != null && node is! RenderView) {
      node = node.parent;
    }
    if (node is! RenderView) return null;
    // RenderView exposes no public getter for its root composited layer.
    // ignore: invalid_use_of_protected_member
    final layer = node.layer;
    if (layer is! OffsetLayer) return null;
    // The root layer is in physical pixels; cap capture to <= 1.5 logical DPR
    // so sliding bars rasterize fewer pixels on the Hero takeoff frame.
    final dpr = MediaQuery.devicePixelRatioOf(card);
    final toPhysical = node.configuration.toMatrix();
    return (
      layer: layer,
      toLayer: (rect) => MatrixUtils.transformRect(toPhysical, rect),
      pixelRatio: dpr > 1.5 ? 1.5 / dpr : 1.0,
    );
  }

  static _LayerSource? _pageLayer(
    BuildContext card,
    RenderRepaintBoundary page,
  ) {
    // RenderRepaintBoundary.layer is @protected; read it directly to avoid
    // triggering a repaint during Hero lift capture.
    // ignore: invalid_use_of_protected_member
    final layer = page.layer;
    if (layer is! OffsetLayer) return null;
    final origin = page.localToGlobal(Offset.zero);
    return (
      layer: layer,
      toLayer: (rect) => rect.shift(-origin),
      pixelRatio: math.min(MediaQuery.devicePixelRatioOf(card), 1.5),
    );
  }
}

/// A layer to capture bars from, and how a rect on screen maps into it.
typedef _LayerSource = ({
  OffsetLayer layer,
  Rect Function(Rect) toLayer,
  double pixelRatio,
});

class _LiftedBar {
  const _LiftedBar(
    this.rect,
    this.image, {
    required this.up,
    required this.shadows,
    this.transparent = false,
    this.clipBorderRadius,
    this.slideDistance,
  });

  final Rect rect;
  final ui.Image image;
  final bool up;
  final List<BoxShadow> shadows;
  final bool transparent;
  final BorderRadius? clipBorderRadius;
  final double? slideDistance;
}

/// Paints [bars] [shown] of the way in from off the screen.
class _LiftedBarsPaint extends LeafRenderObjectWidget {
  const _LiftedBarsPaint({required this.bars, required this.shown});
  final _LiftedBars bars;
  final double shown;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiftedBars(bars, shown);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiftedBars renderObject,
  ) => renderObject
    ..bars = bars
    ..shown = shown;
}

class _RenderLiftedBars extends RenderBox {
  _RenderLiftedBars(this._bars, this._shown);

  _LiftedBars _bars;
  set bars(_LiftedBars value) {
    if (identical(value, _bars)) return;
    _bars = value;
    markNeedsPaint();
  }

  double _shown;
  set shown(double value) {
    if (value == _shown) return;
    _shown = value;
    markNeedsPaint();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    final toLocal = offset - localToGlobal(Offset.zero);
    final shown = _shown.clamp(0.0, 1.0);
    final background = Paint()..color = _bars.background;
    final content = Paint()
      ..filterQuality = FilterQuality.low
      ..color = Color.fromRGBO(0, 0, 0, shown);
    for (final bar in _bars.bars) {
      final alpha = bar.transparent ? shown * shown : shown;
      final distance = bar.slideDistance ?? bar.rect.height;
      final away = (1 - shown) * distance * (bar.up ? -1 : 1);
      final rect = bar.rect.translate(0, away);
      final local = rect.shift(toLocal);
      if (!bar.transparent) {
        for (final shadow in bar.shadows) {
          context.canvas.drawRect(
            local.shift(shadow.offset).inflate(shadow.spreadRadius),
            shadow.toPaint(),
          );
        }
        context.canvas.drawRect(local, background);
      }
      if (alpha <= 0) continue;
      final clipRadius = bar.clipBorderRadius;
      if (clipRadius != null) {
        LiftableBar.paintClippedFloating(
          context.canvas,
          image: bar.image,
          local: local,
          clipRadius: clipRadius,
          shadows: bar.shadows,
          alpha: alpha,
        );
        continue;
      }
      final image = bar.image;
      final paint = bar.transparent
          ? (Paint()
              ..filterQuality = FilterQuality.low
              ..color = Color.fromRGBO(0, 0, 0, alpha))
          : content;
      context.canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        local,
        paint,
      );
    }
  }
}

/// The parts of [bands] that none of [bars] covers: a bar as wide as a
/// band takes its rows out of it; a narrower one takes nothing.
List<Rect> _uncoveredBands(List<Rect> bands, Iterable<Rect> bars) {
  const tolerance = _LiftedBars._edgeTolerance;
  List<Rect> cut(Rect part, Rect bar) {
    if (bar.bottom <= part.top || bar.top >= part.bottom) return [part];
    return [
      if (bar.top - part.top >= tolerance)
        Rect.fromLTRB(part.left, part.top, part.right, bar.top),
      if (part.bottom - bar.bottom >= tolerance)
        Rect.fromLTRB(part.left, bar.bottom, part.right, part.bottom),
    ];
  }

  return [
    for (final band in bands)
      ...bars
          .where(
            (bar) =>
                bar.left <= band.left + tolerance &&
                bar.right >= band.right - tolerance,
          )
          .fold([
            band,
          ], (parts, bar) => [for (final p in parts) ...cut(p, bar)]),
  ];
}

/// Lets the card's scroll content paint past its viewport into [bars]'
/// bands, where the bars that leave themselves out ([LiftableBar]) show
/// the page under them, until the returned callback runs: the viewport
/// nearest the card, and the clips above it up to the card's page that
/// end on a band's inner edge (a tab body's [Stack]). Their own widgets
/// set the clips back if they rebuild meanwhile. Null when the viewport
/// does not meet a band.
VoidCallback? _unclipCard(BuildContext card, _LiftedBars lifted) {
  final page = _LiftedBars._pageBoundary(card);
  final edges = [
    for (final bar in lifted.bars) bar.up ? bar.rect.bottom : bar.rect.top,
    if (lifted.floatingGlass case final fg?) fg.rect.top,
  ];
  bool onEdge(RenderBox box) {
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    return edges.any(
      (edge) =>
          (rect.top - edge).abs() <= _LiftedBars._edgeTolerance ||
          (rect.bottom - edge).abs() <= _LiftedBars._edgeTolerance,
    );
  }

  final restores = <VoidCallback>[];
  void unclip<T extends RenderBox>(
    T box,
    Clip Function(T) read,
    void Function(T, Clip) write,
  ) {
    final old = read(box);
    if (old == Clip.none) return;
    write(box, Clip.none);
    restores.add(() {
      if (box.attached) write(box, old);
    });
  }

  RenderObject? node = card.findRenderObject();
  var inViewport = false;
  while (node != null && !identical(node, page)) {
    if (node is RenderBox && node.hasSize) {
      switch (node) {
        case RenderViewportBase(axis: Axis.vertical) when !inViewport:
          if (!onEdge(node)) return null;
          inViewport = true;
          unclip<RenderViewportBase>(
            node,
            (box) => box.clipBehavior,
            (box, clip) => box.clipBehavior = clip,
          );
        case RenderStack() when inViewport && onEdge(node):
          unclip<RenderStack>(
            node,
            (box) => box.clipBehavior,
            (box, clip) => box.clipBehavior = clip,
          );
        case RenderClipRect() when inViewport && onEdge(node):
          unclip<RenderClipRect>(
            node,
            (box) => box.clipBehavior,
            (box, clip) => box.clipBehavior = clip,
          );
        case RenderClipRSuperellipse() when inViewport && onEdge(node):
          unclip<RenderClipRSuperellipse>(
            node,
            (box) => box.clipBehavior,
            (box, clip) => box.clipBehavior = clip,
          );
        // A refreshable feed's: EasyRefresh clips its child to a path.
        case RenderClipPath() when inViewport && onEdge(node):
          unclip<RenderClipPath>(
            node,
            (box) => box.clipBehavior,
            (box, clip) => box.clipBehavior = clip,
          );
        default:
      }
    }
    node = node.parent;
  }
  if (restores.isEmpty) return null;
  return () {
    for (final restore in restores) {
      restore();
    }
  };
}
