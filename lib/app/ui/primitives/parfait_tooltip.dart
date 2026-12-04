import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_surface.dart';

const _touchShowDuration = Duration(seconds: 2);

/// Pure-widgets non-Material overlay tooltip (`0` `material_ui` imports).
///
/// Opens on pointer hover (desktop) or long-press (touch when enabled),
/// rendering a continuous-superellipse floating bubble with soft ambient lift.
class ParfaitTooltip extends StatefulWidget {
  const ParfaitTooltip({
    super.key,
    required this.message,
    required this.child,
    this.excludeFromSemantics = false,
    this.preferBelow = true,
  });

  final String message;
  final Widget child;
  final bool excludeFromSemantics;
  final bool preferBelow;

  @override
  State<ParfaitTooltip> createState() => _ParfaitTooltipState();
}

class _ParfaitTooltipState extends State<ParfaitTooltip> {
  final _portal = OverlayPortalController();
  final _link = LayerLink();
  Timer? _showTimer;
  Timer? _hideTimer;

  void _scheduleShow() {
    if (widget.message.isEmpty) return;
    _hideTimer?.cancel();
    if (_portal.isShowing) return;
    _showTimer?.cancel();
    final delay = MotionTokens.resolve(context, MotionTokens.sharedElement);
    _showTimer = Timer(delay, () {
      if (mounted && !_portal.isShowing) _portal.show();
    });
  }

  void _showNowTransient() {
    if (widget.message.isEmpty) return;
    _showTimer?.cancel();
    _hideTimer?.cancel();
    if (!_portal.isShowing) _portal.show();
    _hideTimer = Timer(_touchShowDuration, () {
      if (mounted && _portal.isShowing) _portal.hide();
    });
  }

  void _hideNow() {
    _showTimer?.cancel();
    _hideTimer?.cancel();
    if (_portal.isShowing) _portal.hide();
  }

  @override
  void dispose() {
    _showTimer?.cancel();
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.message.isEmpty) return widget.child;
    if (Overlay.maybeOf(context) == null) {
      return Semantics(
        tooltip: widget.excludeFromSemantics ? null : widget.message,
        child: widget.child,
      );
    }

    return Semantics(
      tooltip: widget.excludeFromSemantics ? null : widget.message,
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: (overlayContext) {
            final theme = ParfaitTheme.of(overlayContext);
            final colors = theme.colors;
            final targetAnchor = widget.preferBelow
                ? Alignment.bottomCenter
                : Alignment.topCenter;
            final followerAnchor = widget.preferBelow
                ? Alignment.topCenter
                : Alignment.bottomCenter;
            final offset = widget.preferBelow
                ? const Offset(0, ParfaitSpacing.sm)
                : const Offset(0, -ParfaitSpacing.sm);

            return IgnorePointer(
              child: CompositedTransformFollower(
                link: _link,
                showWhenUnlinked: false,
                targetAnchor: targetAnchor,
                followerAnchor: followerAnchor,
                offset: offset,
                child: Align(
                  alignment: followerAnchor,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 260),
                    child: ParfaitSurface(
                      color: colors.surfaces.floating,
                      borderRadius: ParfaitShape.chip,
                      borderSide: BorderSide(color: colors.specularBorder),
                      shadows: theme.isDark
                          ? ParfaitElevation.floatingDark
                          : ParfaitElevation.groupLight,
                      padding: const EdgeInsets.symmetric(
                        horizontal: ParfaitSpacing.md,
                        vertical: ParfaitSpacing.sm,
                      ),
                      child: Text(
                        widget.message,
                        style: theme.typography.labelMedium.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
          child: MouseRegion(
            onEnter: (_) => _scheduleShow(),
            onExit: (_) => _hideNow(),
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              excludeFromSemantics: true,
              onLongPress: _showNowTransient,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}
