import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../haptics/app_haptics.dart';
import '../layout/form_factor.dart';
import '../motion/motion_tokens.dart';
import '../theme/func_semantic_tokens.dart';

/// The app's only slider: a gapped-track bar-thumb slider by default, or
/// [AppSlider.scrubber] for the viewer dark-scrim page scrubber backed by
/// Material [Slider].
///
/// With [divisions] every step change plays one tick haptic (AppHaptics
/// throttles a fast fling). Continuous sliders stay silent.
///
/// Defaults [canRequestFocus] to `false` so pointer drags never steal focus
/// away from keyboard shortcuts (`ArrowLeft` / `ArrowRight`).
class AppSlider extends StatefulWidget {
  const AppSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.onChangeEnd,
    this.focusNode,
    this.autofocus = false,
    this.canRequestFocus = false,
  }) : _scrubber = false;

  /// Dark-scrim viewer scrubber preserving [SliderTheme] alignment for the
  /// page-preview bubble above the track.
  const AppSlider.scrubber({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.onChangeEnd,
    this.focusNode,
    this.autofocus = false,
    this.canRequestFocus = false,
  }) : _scrubber = true;

  final double value;
  final ValueChanged<double>? onChanged;
  final double min;
  final double max;
  final int? divisions;
  final String? label;
  final ValueChanged<double>? onChangeEnd;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool canRequestFocus;
  final bool _scrubber;

  @override
  State<AppSlider> createState() => _AppSliderState();
}

class _AppSliderState extends State<AppSlider>
    with SingleTickerProviderStateMixin {
  FocusNode? _ownFocusNode;
  final _bubbleController = OverlayPortalController();
  final _layerLink = LayerLink();
  late final AnimationController _active = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );
  bool _interacting = false;
  bool _focused = false;
  double _trackWidth = 1.0;

  static const _pcHeight = 40.0;
  static const _horizontalPad = 10.0;

  bool get _allowFocus => widget.canRequestFocus || widget.autofocus;

  FocusNode get _effectiveFocusNode {
    if (widget.focusNode != null) return widget.focusNode!;
    return _ownFocusNode ??= FocusNode(
      debugLabel: 'AppSlider',
      canRequestFocus: _allowFocus,
      skipTraversal: !_allowFocus,
    );
  }

  @override
  void didUpdateWidget(AppSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusNode != null && _ownFocusNode != null) {
      _ownFocusNode!.dispose();
      _ownFocusNode = null;
    } else if (widget.focusNode == null && _ownFocusNode != null) {
      _ownFocusNode!
        ..canRequestFocus = _allowFocus
        ..skipTraversal = !_allowFocus;
    }
    if (widget.onChanged == null && _interacting) {
      _setInteracting(false);
    }
  }

  @override
  void dispose() {
    _active.dispose();
    _ownFocusNode?.dispose();
    super.dispose();
  }

  double get _span => widget.max - widget.min;

  bool get _discrete => (widget.divisions ?? 0) > 0;

  double _normalize(double raw) {
    final span = _span;
    if (span <= 0) return 0;
    return ((raw - widget.min) / span).clamp(0.0, 1.0);
  }

  double _denormalize(double normalized) {
    final span = _span;
    if (span <= 0) return widget.min;
    final divisions = widget.divisions;
    if (divisions != null && divisions > 0) {
      final stepIndex = (normalized.clamp(0.0, 1.0) * divisions).round();
      return (widget.min + stepIndex * (span / divisions)).clamp(
        widget.min,
        widget.max,
      );
    }
    return (widget.min + normalized.clamp(0.0, 1.0) * span).clamp(
      widget.min,
      widget.max,
    );
  }

  double get _step => _discrete ? _span / widget.divisions! : _span * 0.05;

  void _emit(double next) {
    final onChanged = widget.onChanged;
    if (onChanged == null) return;
    final clamped = next.clamp(widget.min, widget.max);
    if (_discrete && clamped != widget.value) {
      AppHaptics.tick();
    }
    onChanged(clamped);
  }

  void _setInteracting(bool next) {
    if (_interacting == next) return;
    _interacting = next;
    if (next && widget.label != null) {
      _bubbleController.show();
    } else if (!next && _bubbleController.isShowing) {
      _bubbleController.hide();
    }
    final spring = MotionTokens.spring(context, MotionSpring.spatialFast);
    final target = next ? 1.0 : 0.0;
    if (spring == null) {
      _active.stop();
      _active.value = target;
      return;
    }
    unawaited(
      _active.animateWith(
        SpringSimulation(
          spring,
          _active.value,
          target,
          _active.velocity,
          snapToEnd: true,
        ),
      ),
    );
  }

  double _valueAtLocalDx(double dx, TextDirection direction) {
    final usable = math.max(1.0, _trackWidth - _horizontalPad * 2);
    final raw = ((dx - _horizontalPad) / usable).clamp(0.0, 1.0);
    final t = direction == TextDirection.rtl ? 1.0 - raw : raw;
    return _denormalize(t);
  }

  String _semanticLabel(double value) =>
      widget.label ?? value.toStringAsFixed(_discrete ? 0 : 1);

  void _stepBy(int direction) {
    if (widget.onChanged == null) return;
    final next = _denormalize(_normalize(widget.value + direction * _step));
    _emit(next);
    widget.onChangeEnd?.call(next);
  }

  Widget _buildBubble(BuildContext context, double thumbX) {
    final label = widget.label;
    if (label == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = FuncSemanticTokens.of(context);
    return CompositedTransformFollower(
      link: _layerLink,
      showWhenUnlinked: false,
      targetAnchor: Alignment.topLeft,
      followerAnchor: Alignment.bottomCenter,
      offset: Offset(thumbX, -FuncSpacing.xs),
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _active,
          builder: (context, child) {
            final t = _active.value.clamp(0.0, 1.0);
            return Opacity(
              opacity: t,
              child: Transform.scale(
                scale: 0.85 + 0.15 * t,
                alignment: Alignment.bottomCenter,
                child: child,
              ),
            );
          },
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: scheme.inverseSurface,
              shape: const StadiumBorder(),
              shadows: tokens.layerLift,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: FuncSpacing.sm,
                vertical: FuncSpacing.xs,
              ),
              child: Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onInverseSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final onChanged = widget.onChanged;
    if (widget._scrubber) {
      return Slider(
        value: widget.value,
        min: widget.min,
        max: widget.max,
        divisions: widget.divisions,
        label: widget.label,
        onChangeEnd: widget.onChangeEnd,
        focusNode: _effectiveFocusNode,
        autofocus: widget.autofocus,
        onChanged: onChanged == null
            ? null
            : (next) {
                if (widget.divisions != null && next != widget.value) {
                  AppHaptics.tick();
                }
                onChanged(next);
              },
      );
    }

    final enabled = onChanged != null;
    final direction = Directionality.of(context);
    final rtl = direction == TextDirection.rtl;
    final normalized = _normalize(widget.value);
    final scheme = Theme.of(context).colorScheme;
    final activeColor = enabled
        ? scheme.primary
        : scheme.onSurface.withValues(alpha: 0.32);
    final inactiveColor = enabled
        ? scheme.surfaceContainerHighest
        : scheme.onSurface.withValues(alpha: 0.12);
    final tickColor = scheme.onSurfaceVariant.withValues(
      alpha: enabled ? 0.35 : 0.16,
    );
    final activeTickColor = scheme.onPrimary.withValues(
      alpha: enabled ? 0.45 : 0.2,
    );

    final inc = (widget.value + _step).clamp(widget.min, widget.max);
    final dec = (widget.value - _step).clamp(widget.min, widget.max);

    return Semantics(
      slider: true,
      enabled: enabled,
      value: _semanticLabel(widget.value),
      increasedValue: _semanticLabel(inc),
      decreasedValue: _semanticLabel(dec),
      onIncrease: enabled ? () => _stepBy(1) : null,
      onDecrease: enabled ? () => _stepBy(-1) : null,
      child: Focus(
        focusNode: _effectiveFocusNode,
        autofocus: widget.autofocus,
        canRequestFocus: _allowFocus,
        skipTraversal: !_allowFocus,
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: enabled
            ? (_, event) {
                if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                  return KeyEventResult.ignored;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                  _stepBy(rtl ? -1 : 1);
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                  _stepBy(rtl ? 1 : -1);
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              }
            : null,
        child: LayoutBuilder(
          builder: (context, constraints) {
            _trackWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 200.0;
            final usable = math.max(1.0, _trackWidth - _horizontalPad * 2);
            final visualT = rtl ? 1.0 - normalized : normalized;
            final thumbX = _horizontalPad + usable * visualT;

            return OverlayPortal(
              controller: _bubbleController,
              overlayChildBuilder: (context) => _buildBubble(context, thumbX),
              child: CompositedTransformTarget(
                link: _layerLink,
                child: MouseRegion(
                  cursor: enabled
                      ? SystemMouseCursors.click
                      : SystemMouseCursors.basic,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    dragStartBehavior: DragStartBehavior.down,
                    onTapDown: enabled
                        ? (details) {
                            _setInteracting(true);
                            final next = _valueAtLocalDx(
                              details.localPosition.dx,
                              direction,
                            );
                            _emit(next);
                          }
                        : null,
                    onTapUp: enabled
                        ? (_) {
                            _setInteracting(false);
                            widget.onChangeEnd?.call(widget.value);
                          }
                        : null,
                    onTapCancel: enabled ? () => _setInteracting(false) : null,
                    onHorizontalDragDown: enabled
                        ? (details) {
                            _setInteracting(true);
                            _emit(
                              _valueAtLocalDx(
                                details.localPosition.dx,
                                direction,
                              ),
                            );
                          }
                        : null,
                    onHorizontalDragStart: enabled
                        ? (details) {
                            _setInteracting(true);
                            _emit(
                              _valueAtLocalDx(
                                details.localPosition.dx,
                                direction,
                              ),
                            );
                          }
                        : null,
                    onHorizontalDragUpdate: enabled
                        ? (details) {
                            _emit(
                              _valueAtLocalDx(
                                details.localPosition.dx,
                                direction,
                              ),
                            );
                          }
                        : null,
                    onHorizontalDragEnd: enabled
                        ? (_) {
                            _setInteracting(false);
                            widget.onChangeEnd?.call(widget.value);
                          }
                        : null,
                    onHorizontalDragCancel: enabled
                        ? () => _setInteracting(false)
                        : null,
                    child: SizedBox(
                      height: FormFactor.of(context) == FormFactor.pc
                          ? _pcHeight
                          : kMinInteractiveDimension,
                      width: double.infinity,
                      child: AnimatedBuilder(
                        animation: _active,
                        builder: (context, _) => CustomPaint(
                          painter: _GappedSliderPainter(
                            value: normalized,
                            rtl: rtl,
                            active: _active.value.clamp(0.0, 1.0),
                            focused: _focused && enabled,
                            divisions: widget.divisions,
                            horizontalPad: _horizontalPad,
                            activeColor: activeColor,
                            inactiveColor: inactiveColor,
                            tickColor: tickColor,
                            activeTickColor: activeTickColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _GappedSliderPainter extends CustomPainter {
  const _GappedSliderPainter({
    required this.value,
    required this.rtl,
    required this.active,
    required this.focused,
    required this.divisions,
    required this.horizontalPad,
    required this.activeColor,
    required this.inactiveColor,
    required this.tickColor,
    required this.activeTickColor,
  });

  final double value;
  final bool rtl;
  final double active;
  final bool focused;
  final int? divisions;
  final double horizontalPad;
  final Color activeColor;
  final Color inactiveColor;
  final Color tickColor;
  final Color activeTickColor;

  static const _trackHeight = 6.0;
  static const _gap = 6.0;
  static const _restThumbW = 4.0;
  static const _activeThumbW = 2.6;
  static const _restThumbH = 22.0;
  static const _activeThumbH = 27.0;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final startX = horizontalPad;
    final endX = size.width - horizontalPad;
    final usable = math.max(1.0, endX - startX);
    final visualT = rtl ? 1.0 - value : value;
    final thumbX = startX + usable * visualT;

    final thumbW = lerpDouble(_restThumbW, _activeThumbW, active)!;
    final thumbH = lerpDouble(_restThumbH, _activeThumbH, active)!;
    final halfGap = thumbW / 2 + _gap;
    final outerCap = const Radius.elliptical(
      _trackHeight / 2,
      _trackHeight / 2,
    );
    const innerCap = Radius.elliptical(FuncSpacing.xxs, FuncSpacing.xxs);

    final leftEnd = thumbX - halfGap;
    final rightStart = thumbX + halfGap;

    final leftPaint = Paint()..color = rtl ? inactiveColor : activeColor;
    final rightPaint = Paint()..color = rtl ? activeColor : inactiveColor;

    if (leftEnd > startX + 1.0) {
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTRB(
            startX,
            cy - _trackHeight / 2,
            leftEnd,
            cy + _trackHeight / 2,
          ),
          topLeft: outerCap,
          bottomLeft: outerCap,
          topRight: innerCap,
          bottomRight: innerCap,
        ),
        leftPaint,
      );
    }
    if (rightStart < endX - 1.0) {
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTRB(
            rightStart,
            cy - _trackHeight / 2,
            endX,
            cy + _trackHeight / 2,
          ),
          topLeft: innerCap,
          bottomLeft: innerCap,
          topRight: outerCap,
          bottomRight: outerCap,
        ),
        rightPaint,
      );
    }

    final div = divisions;
    if (div != null && div > 0 && div <= 12) {
      for (var i = 0; i <= div; i++) {
        final t = i / div;
        final x = startX + usable * (rtl ? 1.0 - t : t);
        if ((x - thumbX).abs() <= halfGap + 2.0) continue;
        final inActive = t <= value;
        canvas.drawCircle(
          Offset(x, cy),
          1.4,
          Paint()..color = inActive ? activeTickColor : tickColor,
        );
      }
    }

    final thumbRect = Rect.fromCenter(
      center: Offset(thumbX, cy),
      width: thumbW,
      height: thumbH,
    );
    if (focused) {
      final haloRect = thumbRect.inflate(4);
      canvas.drawRRect(
        RRect.fromRectXY(haloRect, haloRect.width / 2, haloRect.width / 2),
        Paint()..color = activeColor.withValues(alpha: 0.22),
      );
    }
    canvas.drawRRect(
      RRect.fromRectXY(thumbRect, thumbW / 2, thumbW / 2),
      Paint()..color = activeColor,
    );
  }

  @override
  bool shouldRepaint(covariant _GappedSliderPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.rtl != rtl ||
      oldDelegate.active != active ||
      oldDelegate.focused != focused ||
      oldDelegate.divisions != divisions ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.inactiveColor != inactiveColor;
}
