import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Whether [context]'s render box belongs to an active, non-offstage, unclipped
/// subtree whose visible bounds intersect the current viewport.
bool isRenderBoxVisibleOnScreen(BuildContext context) {
  if (!context.mounted) return false;
  if (!TickerMode.getValuesNotifier(context).value.enabled) return false;
  final route = ModalRoute.of(context);
  if (route != null && !route.isCurrent) return false;
  final ro = context.findRenderObject();
  if (ro is! RenderBox || !ro.attached || !ro.hasSize) return false;
  if (ro.size.isEmpty) return false;
  var visible = MatrixUtils.transformRect(
    ro.getTransformTo(null),
    Offset.zero & ro.size,
  );
  if (visible.isEmpty) return false;
  for (var ancestor = ro.parent; ancestor != null; ancestor = ancestor.parent) {
    if (ancestor is RenderOffstage && ancestor.offstage) return false;
    final Rect? localClip;
    if (ancestor is RenderClipRect &&
        ancestor.clipBehavior != Clip.none &&
        ancestor.hasSize) {
      localClip =
          ancestor.clipper?.getClip(ancestor.size) ??
          (Offset.zero & ancestor.size);
    } else if (ancestor is RenderClipRRect &&
        ancestor.clipBehavior != Clip.none &&
        ancestor.hasSize) {
      localClip =
          ancestor.clipper?.getClip(ancestor.size).outerRect ??
          (Offset.zero & ancestor.size);
    } else if (ancestor is RenderClipRSuperellipse &&
        ancestor.clipBehavior != Clip.none &&
        ancestor.hasSize) {
      localClip =
          ancestor.clipper?.getClip(ancestor.size).outerRect ??
          (Offset.zero & ancestor.size);
    } else if (ancestor is RenderStack &&
        ancestor.clipBehavior != Clip.none &&
        ancestor.hasSize) {
      localClip = Offset.zero & ancestor.size;
    } else if (ancestor is RenderViewportBase &&
        ancestor.clipBehavior != Clip.none &&
        ancestor.hasSize) {
      localClip = Offset.zero & ancestor.size;
    } else {
      localClip = null;
    }
    if (localClip != null) {
      final clipGlobal = MatrixUtils.transformRect(
        ancestor.getTransformTo(null),
        localClip,
      );
      visible = visible.intersect(clipGlobal);
      if (visible.isEmpty) return false;
    }
  }
  final view = View.maybeOf(context);
  if (view == null) return true;
  final screen = Offset.zero & (view.physicalSize / view.devicePixelRatio);
  return visible.overlaps(screen);
}
