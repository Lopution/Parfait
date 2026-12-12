import 'package:flutter/widgets.dart';

import 'motion_tokens.dart';

/// Spring slide + fade transition shared by modal dialogs.
/// Pure translation keeps the OpacityLayer's pixel size constant across frames
/// (ScaleTransition inside FadeTransition misses Impeller's render-target pool).
Widget buildDialogSpringTransition(
  BuildContext context,
  Animation<double> animation,
  Widget child,
) {
  final (_, enter) = MotionTokens.springCurve(
    context,
    MotionSpring.spatialFast,
  );
  final curve = animation.status == AnimationStatus.reverse
      ? Curves.easeInCubic
      : enter;
  return FadeTransition(
    opacity: animation.drive(CurveTween(curve: MotionTokens.stateFadeCurve)),
    child: SlideTransition(
      position: animation.drive(
        Tween<Offset>(
          begin: const Offset(0, 0.04),
          end: Offset.zero,
        ).chain(CurveTween(curve: curve)),
      ),
      child: child,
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
      Tween<double>(begin: 0.86, end: 1.0).chain(CurveTween(curve: curve)),
    ),
    child: child,
  );
}
