import 'dart:async';

import 'package:flutter/gestures.dart' show PointerExitEvent, PointerHoverEvent;
import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_shape.dart';

/// Capsule non-Material scrollbar built over Flutter's [RawScrollbar]
/// (`0` `material_ui` imports).
///
/// Stays quiet at rest ([restingThickness]), smoothly widens to
/// [hoverThickness] with raised contrast on pointer hover or thumb drag, and
/// honors [MotionTokens] reduced-motion.
class ParfaitScrollbar extends RawScrollbar {
  const ParfaitScrollbar({
    super.key,
    required super.child,
    super.controller,
    super.thumbVisibility,
    super.interactive = true,
    ScrollNotificationPredicate? notificationPredicate,
  }) : super(
         notificationPredicate:
             notificationPredicate ?? defaultScrollNotificationPredicate,
         thickness: restingThickness,
         crossAxisMargin: 2.0,
       );

  static const double restingThickness = 5.0;
  static const double hoverThickness = 8.0;

  @override
  RawScrollbarState<ParfaitScrollbar> createState() => _ParfaitScrollbarState();
}

class _ParfaitScrollbarState extends RawScrollbarState<ParfaitScrollbar> {
  late final AnimationController _hoverController = AnimationController(
    vsync: this,
  )..addListener(updateScrollbarPainter);

  bool _hovered = false;
  bool _dragging = false;
  Color _thumbBaseColor = const Color(0xFF000000);
  bool _isDark = false;
  Duration _hoverDuration = Duration.zero;

  @override
  void didChangeDependencies() {
    final theme = ParfaitTheme.of(context, aspect: ParfaitThemeAspect.colors);
    _thumbBaseColor = theme.colors.textPrimary;
    _isDark = theme.isDark;
    _hoverDuration = MotionTokens.resolve(context, MotionTokens.stateFade);
    if (_hoverDuration == Duration.zero) {
      _hoverController.value = (_hovered || _dragging) ? 1.0 : 0.0;
    }
    super.didChangeDependencies();
  }

  @override
  void updateScrollbarPainter() {
    super.updateScrollbarPainter();
    final t = _hoverController.value;
    final idle = _isDark ? 0.30 : 0.24;
    final hover = _isDark ? 0.48 : 0.42;
    final alpha = _dragging
        ? (_isDark ? 0.62 : 0.56)
        : idle + (hover - idle) * t;
    const span =
        ParfaitScrollbar.hoverThickness - ParfaitScrollbar.restingThickness;
    scrollbarPainter
      ..color = _thumbBaseColor.withValues(alpha: alpha)
      ..radius = ParfaitShape.pill.topLeft
      ..thickness = ParfaitScrollbar.restingThickness + span * t;
  }

  void _updateFlags({bool? hovered, bool? dragging}) {
    final nextHovered = hovered ?? _hovered;
    final nextDragging = dragging ?? _dragging;
    if (nextHovered == _hovered && nextDragging == _dragging) return;
    _hovered = nextHovered;
    _dragging = nextDragging;
    final target = (_hovered || _dragging) ? 1.0 : 0.0;
    if (_hoverDuration == Duration.zero || _hoverController.value == target) {
      if (_hoverController.value != target) {
        _hoverController.value = target;
      } else {
        updateScrollbarPainter();
      }
      return;
    }
    unawaited(
      _hoverController.animateTo(
        target,
        duration: _hoverDuration,
        curve: MotionTokens.stateFadeCurve,
      ),
    );
  }

  @override
  void handleHover(PointerHoverEvent event) {
    super.handleHover(event);
    _updateFlags(
      hovered: isPointerOverScrollbar(
        event.position,
        event.kind,
        forHover: true,
      ),
    );
  }

  @override
  void handleHoverExit(PointerExitEvent event) {
    super.handleHoverExit(event);
    _updateFlags(hovered: false);
  }

  @override
  void handleThumbPressStart(Offset localPosition) {
    super.handleThumbPressStart(localPosition);
    _updateFlags(dragging: true);
  }

  @override
  void handleThumbPressEnd(Offset localPosition, Velocity velocity) {
    super.handleThumbPressEnd(localPosition, velocity);
    _updateFlags(dragging: false);
  }

  @override
  void dispose() {
    _hoverController.dispose();
    super.dispose();
  }
}
