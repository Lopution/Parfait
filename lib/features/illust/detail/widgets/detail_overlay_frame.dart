import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../../app/layout/app_breakpoints.dart';
import '../../../../app/motion/page_transitions.dart' show TurnCurve;
import '../../../../app/navigation/home_shell_metrics.dart';
import '../../../../app/navigation/route_animation.dart';
import '../../../../app/ui/ui.dart';

/// Frames wide flat detail routes (`>= 960x600`) inside a scrimmed modal card
/// over the live feed while keeping [child]'s state anchored across resizes
/// via a persistent [GlobalKey].
class DetailOverlayFrame extends StatefulWidget {
  const DetailOverlayFrame({super.key, required this.child});

  final Widget child;

  /// Whether [context] sits inside an active bounded modal [DetailOverlayFrame].
  static bool isActiveOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DetailOverlayScope>() != null;

  @override
  State<DetailOverlayFrame> createState() => _DetailOverlayFrameState();
}

class _DetailOverlayScope extends InheritedWidget {
  const _DetailOverlayScope({required super.child});

  @override
  bool updateShouldNotify(_DetailOverlayScope oldWidget) => false;
}

class _DetailOverlayFrameState extends State<DetailOverlayFrame> {
  static final _scrimCurves = Expando<Animation<double>>();
  static const _neverPopGesture = AlwaysStoppedAnimation<bool>(false);

  final _childKey = GlobalKey();
  int? _scrimPointer;
  bool _popping = false;
  HomeShellModalScrim? _modalScrim;
  int? _branchIndex;
  bool _registered = false;

  static Animation<double> _curvedScrimAnimation(Animation<double> raw) =>
      _scrimCurves[raw] ??= TurnCurve.drive(
        raw,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncModalScrim();
  }

  @override
  void didUpdateWidget(DetailOverlayFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncModalScrim();
  }

  @override
  void deactivate() {
    _unregisterModalScrim();
    super.deactivate();
  }

  @override
  void dispose() {
    _unregisterModalScrim();
    super.dispose();
  }

  void _handleScrimDismiss() => unawaited(_dismissOverlay());

  void _unregisterModalScrim() {
    if (!_registered) return;
    _modalScrim?.unregister(this, branchIndex: _branchIndex);
    _registered = false;
  }

  void _syncModalScrim() {
    if (!mounted) return;
    final scrim = HomeShellChrome.maybeOf(context)?.modalScrim;
    final branchIndex = HomeShellBranchScope.maybeOf(context);
    final route = ModalRoute.of(context);
    // Hero's measurement frame overrides ModalRoute.animation to 1.0, so prefer
    // RouteAnimationScope's underlying controller to keep frame-0 scrim at 0.0.
    final routeAnimation = RouteAnimationScope.of(context) ?? route?.animation;
    final outerSize = HomeShellChrome.contentSizeOf(context);
    // Keep the modal frame & scrim active throughout popping until dismissal.
    final hasRouteBelow = !(route?.isFirst ?? true);
    final bounded =
        hasRouteBelow &&
        routeAnimation != null &&
        AppBreakpoints.useBoundedDetailOverlayOf(context, outerSize);

    if (!bounded || scrim == null) {
      _unregisterModalScrim();
      _modalScrim = scrim;
      _branchIndex = branchIndex;
      return;
    }

    if (!identical(_modalScrim, scrim) || _branchIndex != branchIndex) {
      _unregisterModalScrim();
    }
    _modalScrim = scrim;
    _branchIndex = branchIndex;
    _registered = true;
    scrim.register(
      owner: this,
      branchIndex: branchIndex,
      animation: _curvedScrimAnimation(routeAnimation),
      secondaryAnimation: route?.secondaryAnimation,
      onDismiss: _handleScrimDismiss,
    );
  }

  Future<void> _dismissOverlay() async {
    if (_popping || !mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    _popping = true;
    try {
      await Navigator.maybePop(context);
    } finally {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
        _popping = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = KeyedSubtree(key: _childKey, child: widget.child);
    final outerSize = HomeShellChrome.contentSizeOf(context);
    final hasRouteBelow = !(ModalRoute.of(context)?.isFirst ?? true);
    final bounded =
        hasRouteBelow &&
        AppBreakpoints.useBoundedDetailOverlayOf(context, outerSize);
    if (_modalScrim != null && bounded != _registered) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncModalScrim();
      });
    }
    if (!bounded) return content;

    final theme = ParfaitTheme.of(context);
    final outerChrome = HomeShellChrome.maybeOf(context);
    final outerPadding = MediaQuery.paddingOf(context);
    // Compute the stage size directly from MediaQuery so crossing the 960x600
    // threshold never reparents `_childKey` across build and layout scopes,
    // while keeping the full MediaQuery.of dependency strictly inside the
    // framed child so IME viewInsets ticks never rebuild the scrim/shell.
    final cardWidth = math.min(
      1760.0,
      math.max(
        0.0,
        outerSize.width - outerPadding.horizontal - ParfaitSpacing.md * 2,
      ),
    );
    final cardHeight = math.max(
      0.0,
      outerSize.height - outerPadding.vertical - ParfaitSpacing.sm * 2,
    );
    final cardSize = Size(cardWidth, cardHeight);
    final framedChild = Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(size: cardSize)
            .removePadding(
              removeTop: true,
              removeBottom: true,
              removeLeft: true,
              removeRight: true,
            ),
        child: _DetailOverlayScope(
          child: outerChrome == null
              ? content
              : HomeShellChrome(
                  bottomBarExtent: 0,
                  railExtent: 0,
                  bottomBarVisibleExtent: outerChrome.bottomBarVisibleExtent,
                  bottomBarVisibility: outerChrome.bottomBarVisibility,
                  onBranchRootScroll: outerChrome.onBranchRootScroll,
                  child: content,
                ),
        ),
      ),
    );

    final routeAnimation = RouteAnimationScope.of(context);
    final popGesture =
        RouteAnimationScope.popGestureOf(context) ?? _neverPopGesture;
    final isRtl = Directionality.maybeOf(context) == TextDirection.rtl;
    final scrimGesture = Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) => _scrimPointer = event.pointer,
      onPointerUp: (event) {
        if (_scrimPointer == event.pointer) {
          _scrimPointer = null;
          unawaited(_dismissOverlay());
        }
      },
      onPointerCancel: (event) {
        if (_scrimPointer == event.pointer) {
          _scrimPointer = null;
        }
      },
      child: GestureDetector(
        key: const ValueKey('detail-overlay-scrim'),
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(_dismissOverlay()),
        child: const SizedBox.expand(),
      ),
    );
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cardLayer = SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.md,
          vertical: ParfaitSpacing.sm,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1760),
            child: SizedBox.expand(
              child: DecoratedBox(
                key: const ValueKey('detail-overlay-card'),
                decoration: BoxDecoration(
                  borderRadius: ParfaitShape.dialog,
                  boxShadow: ParfaitElevation.dialogFor(theme.brightness),
                ),
                // The hairline paints over the clipped card in a separate
                // foreground pass; the shadow keeps its BoxDecoration path.
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: ShapeDecoration(
                    shape: ParfaitShape.superellipse(
                      ParfaitShape.dialog,
                      side: BorderSide(color: theme.colors.neutralHairline),
                    ),
                  ),
                  child: ClipRSuperellipse(
                    borderRadius: ParfaitShape.dialog,
                    child: framedChild,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return ValueListenableBuilder<bool>(
      valueListenable: popGesture,
      child: cardLayer,
      builder: (context, gestureActive, builtCard) {
        final driveGesture = gestureActive && routeAnimation != null;
        return Stack(
          fit: StackFit.expand,
          children: [
            AnimatedBuilder(
              animation: driveGesture
                  ? routeAnimation
                  : kAlwaysCompleteAnimation,
              child: scrimGesture,
              builder: (_, child) {
                final alpha = driveGesture
                    ? routeAnimation.value.clamp(0.0, 1.0)
                    : 1.0;
                return ExcludeSemantics(
                  excluding: alpha == 0.0,
                  child: ColoredBox(
                    color: Color.fromRGBO(
                      0x0C,
                      0x0B,
                      0x0E,
                      (0x99 / 255.0) * alpha,
                    ),
                    child: child,
                  ),
                );
              },
            ),
            // Use Transform.translate (not SlideTransition/FractionalTranslation)
            // so descendant `localToGlobal` reads during narrow->wide rebuilds
            // never hit an unlaid-out RenderFractionalTranslation.
            AnimatedBuilder(
              animation: driveGesture
                  ? routeAnimation
                  : kAlwaysCompleteAnimation,
              child: builtCard,
              builder: (_, child) {
                final progress = driveGesture
                    ? 1.0 - routeAnimation.value
                    : 0.0;
                final rawDx = (isRtl ? -1.0 : 1.0) * progress * outerSize.width;
                final dx = progress == 0.0
                    ? 0.0
                    : (rawDx * dpr).roundToDouble() / dpr;
                return Transform.translate(offset: Offset(dx, 0), child: child);
              },
            ),
          ],
        );
      },
    );
  }
}
