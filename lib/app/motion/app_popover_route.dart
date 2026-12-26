import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../ui/tokens/parfait_spacing.dart';
import '../widgets/prompt_host.dart';
import 'hero_chrome.dart' show DirectFadeTransition;
import 'motion_tokens.dart';
import 'overlay_transitions.dart';

/// Resolves an overlay-local anchor rect for a pointer popover from either an
/// explicit global [position] or the bounds of [anchorContext].
Rect? resolvePopoverAnchorRect({
  required NavigatorState navigator,
  required BuildContext anchorContext,
  Offset? position,
}) {
  final overlayRo = navigator.overlay?.context.findRenderObject();
  if (overlayRo is! RenderBox || !overlayRo.hasSize) return null;
  if (position != null) {
    final local = overlayRo.globalToLocal(position);
    return Rect.fromLTWH(local.dx, local.dy, 0, 0);
  }
  if (!anchorContext.mounted) return null;
  final ro = anchorContext.findRenderObject();
  if (ro is! RenderBox || !ro.hasSize || !ro.attached) return null;
  return MatrixUtils.transformRect(
    ro.getTransformTo(overlayRo),
    Offset.zero & ro.size,
  );
}

/// Pointer-anchored floating popover route used by `showAppAdaptivePopover`.
class AppAdaptivePopoverRoute<T> extends PopupRoute<T> {
  AppAdaptivePopoverRoute({
    required this.builder,
    required this.themes,
    required this.anchorNavigator,
    required this.anchorContext,
    required this.anchorRect,
    required this.preferPointOrigin,
    required this.minWidth,
    required this.maxWidth,
    required this.maxHeight,
    required this.barrierDismissible,
    required this.barrierLabel,
    required this.transitionDuration,
    required this.reverseTransitionDuration,
    required this.barrierBuilder,
  });

  final WidgetBuilder builder;
  final CapturedThemes themes;
  final NavigatorState anchorNavigator;
  final BuildContext? anchorContext;
  final Rect? anchorRect;
  final bool preferPointOrigin;
  final double minWidth;
  final double maxWidth;
  final double maxHeight;
  @override
  final bool barrierDismissible;
  @override
  final String barrierLabel;
  @override
  final Duration transitionDuration;
  @override
  final Duration reverseTransitionDuration;
  final Widget Function(ModalRoute<Object?> route) barrierBuilder;

  @override
  Color? get barrierColor => const Color(0x00000000);

  Alignment _scaleAlignment(
    Rect? anchor,
    Size viewport,
    TextDirection direction,
  ) {
    if (anchor == null) return Alignment.center;
    final below = viewport.height - anchor.bottom >= anchor.top;
    final alignEnd = direction == TextDirection.rtl
        ? anchor.right - maxWidth >= 0
        : anchor.left + maxWidth > viewport.width;
    return Alignment(alignEnd ? 1.0 : -1.0, below ? -1.0 : 1.0);
  }

  Size? _lastViewport;

  Rect? _liveAnchor() {
    final ctx = anchorContext;
    if (ctx == null || !ctx.mounted) return anchorRect;
    return resolvePopoverAnchorRect(
          navigator: anchorNavigator,
          anchorContext: ctx,
        ) ??
        anchorRect;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final viewport = MediaQuery.sizeOf(context);
    if (anchorContext != null &&
        _lastViewport != null &&
        _lastViewport != viewport) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (isActive) changedExternalState();
      });
    }
    _lastViewport = viewport;
    final direction = Directionality.of(context);
    final liveAnchor = _liveAnchor();
    final content = builder(context);
    final scaled = transitionDuration == Duration.zero
        ? content
        : buildPopoverSpringScale(
            context,
            animation,
            _scaleAlignment(liveAnchor, viewport, direction),
            content,
          );
    return themes.wrap(
      CustomSingleChildLayout(
        delegate: _PopoverLayoutDelegate(
          anchor: liveAnchor,
          padding:
              MediaQuery.paddingOf(context) +
              const EdgeInsets.all(ParfaitSpacing.md),
          textDirection: direction,
          preferPointOrigin: preferPointOrigin,
          minWidth: minWidth,
          maxWidth: maxWidth,
          maxHeight: maxHeight,
        ),
        child: scaled,
      ),
    );
  }

  @override
  Widget buildModalBarrier() =>
      PromptCover(animation: animation!, child: barrierBuilder(this));

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (transitionDuration == Duration.zero) return child;
    return DirectFadeTransition(
      opacity: animation.drive(CurveTween(curve: MotionTokens.stateFadeCurve)),
      child: child,
    );
  }
}

class _PopoverLayoutDelegate extends SingleChildLayoutDelegate {
  _PopoverLayoutDelegate({
    required this.anchor,
    required this.padding,
    required this.textDirection,
    required this.preferPointOrigin,
    required this.minWidth,
    required this.maxWidth,
    required this.maxHeight,
  });

  final Rect? anchor;
  final EdgeInsets padding;
  final TextDirection textDirection;
  final bool preferPointOrigin;
  final double minWidth;
  final double maxWidth;
  final double maxHeight;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final availableWidth = math.max(
      0.0,
      constraints.maxWidth - padding.horizontal,
    );
    final availableHeight = math.max(
      0.0,
      constraints.maxHeight - padding.vertical,
    );
    final effectiveMaxWidth = math.min(maxWidth, availableWidth);
    return BoxConstraints(
      minWidth: math.min(minWidth, effectiveMaxWidth),
      maxWidth: effectiveMaxWidth,
      maxHeight: math.min(maxHeight, availableHeight),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final bounds = Rect.fromLTWH(
      padding.left,
      padding.top,
      math.max(0.0, size.width - padding.horizontal),
      math.max(0.0, size.height - padding.vertical),
    );
    final target = anchor;
    if (target == null) {
      return Offset(
        bounds.left + math.max(0.0, (bounds.width - childSize.width) / 2),
        bounds.top + math.max(0.0, (bounds.height - childSize.height) / 2),
      );
    }
    final maxDx = math.max(bounds.left, bounds.right - childSize.width);
    final maxDy = math.max(bounds.top, bounds.bottom - childSize.height);

    final double rawX;
    if (preferPointOrigin) {
      rawX =
          target.left + childSize.width > bounds.right &&
              target.left - childSize.width >= bounds.left
          ? target.left - childSize.width
          : target.left;
    } else if (textDirection == TextDirection.rtl) {
      rawX = target.right - childSize.width;
    } else {
      rawX = target.left;
    }
    final dx = rawX.clamp(bounds.left, maxDx);

    final double rawY;
    if (preferPointOrigin) {
      rawY =
          target.top + childSize.height > bounds.bottom &&
              target.top - childSize.height >= bounds.top
          ? target.top - childSize.height
          : target.top;
    } else {
      const gap = 6.0;
      final belowY = target.bottom + gap;
      final aboveY = target.top - gap - childSize.height;
      if (belowY + childSize.height <= bounds.bottom) {
        rawY = belowY;
      } else if (aboveY >= bounds.top) {
        rawY = aboveY;
      } else {
        final spaceBelow = bounds.bottom - target.bottom;
        final spaceAbove = target.top - bounds.top;
        rawY = spaceAbove > spaceBelow ? aboveY : belowY;
      }
    }
    final dy = rawY.clamp(bounds.top, maxDy);
    return Offset(dx, dy);
  }

  @override
  bool shouldRelayout(_PopoverLayoutDelegate oldDelegate) =>
      anchor != oldDelegate.anchor ||
      padding != oldDelegate.padding ||
      textDirection != oldDelegate.textDirection ||
      preferPointOrigin != oldDelegate.preferPointOrigin ||
      minWidth != oldDelegate.minWidth ||
      maxWidth != oldDelegate.maxWidth ||
      maxHeight != oldDelegate.maxHeight;
}
