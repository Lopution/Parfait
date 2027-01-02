import 'package:flutter/widgets.dart';

import '../ui/glass/liquid_glass_surface.dart';
import 'motion_tokens.dart';
import 'page_transitions.dart' show PixelSnappedOffsetAnimation;

/// Spring scale + slide + fade transition shared by modal dialogs.
/// Placing ScaleTransition outside FadeTransition keeps the OpacityLayer's
/// pixel size constant across frames (avoiding Impeller render-target pool
/// misses). When [useGlassFade] is true, uses zero-rest-layer
/// [LiquidGlassFade] so glass dialogs keep live backdrop refraction.
Widget buildDialogSpringTransition(
  BuildContext context,
  Animation<double> animation,
  Widget child, {
  bool useGlassFade = false,
}) {
  final (_, enter) = MotionTokens.springCurve(
    context,
    MotionSpring.spatialFast,
  );
  final isReverse = animation.status == AnimationStatus.reverse;
  final motionCurve = isReverse ? Curves.easeInCubic : enter;
  final fadeCurve = isReverse
      ? Curves.easeInCubic
      : const Interval(0.0, 0.7, curve: MotionTokens.stateFadeCurve);
  final fade = animation.drive(CurveTween(curve: fadeCurve));
  final beginScale = useGlassFade ? 1.2 : 0.94;
  final heightPx =
      MediaQuery.sizeOf(context).height *
      MediaQuery.devicePixelRatioOf(context);
  return ScaleTransition(
    scale: animation.drive(
      Tween<double>(
        begin: beginScale,
        end: 1.0,
      ).chain(CurveTween(curve: motionCurve)),
    ),
    child: SlideTransition(
      position: PixelSnappedOffsetAnimation(
        animation.drive(
          Tween<Offset>(
            begin: const Offset(0, 0.04),
            end: Offset.zero,
          ).chain(CurveTween(curve: motionCurve)),
        ),
        heightPx: heightPx,
      ),
      child: useGlassFade
          ? LiquidGlassFade(opacity: fade, child: child)
          : DirectFadeTransition(opacity: fade, child: child),
    ),
  );
}

/// Anchor-origin spring bloom shared by adaptive popovers and menus.
Widget buildPopoverSpringScale(
  BuildContext context,
  Animation<double> animation,
  Alignment alignment,
  Widget child,
) {
  final (_, bloom) = MotionTokens.springCurve(
    context,
    MotionSpring.expressiveSpatialFast,
  );
  final curve = animation.status == AnimationStatus.reverse
      ? Curves.easeInCubic
      : bloom;
  return ScaleTransition(
    alignment: alignment,
    scale: animation.drive(
      Tween<double>(begin: 0.58, end: 1.0).chain(CurveTween(curve: curve)),
    ),
    child: child,
  );
}
