import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../haptics/app_haptics.dart';
import '../../layout/form_factor.dart';
import '../../motion/hero_chrome.dart' show DirectOpacity;
import '../../motion/motion_tokens.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Pure-widgets non-Material slider unifying standard gapped capsule tracks and
/// the viewer scrubber (`ParfaitSlider.scrubber`), `0` `material_ui`.
class ParfaitSlider extends StatefulWidget {
  const ParfaitSlider({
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
    this.canRequestFocus = true,
    this.trackGradient,
  }) : _scrubber = false;

  /// Viewer page scrubber with 24dp horizontal inset so page-preview overlays
  /// align directly over the active thumb on white or black artwork.
  const ParfaitSlider.scrubber({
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
    this.canRequestFocus = true,
  }) : trackGradient = null,
       _scrubber = true;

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
  final List<Color>? trackGradient;
  final bool _scrubber;

  @override
  State<ParfaitSlider> createState() => _ParfaitSliderState();
}

class _ParfaitSliderState extends State<ParfaitSlider>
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
  double? _lastEmitted;

  static const _pcHeight = 40.0;
  static const _touchHeight = 48.0;

  double get _horizontalPad => widget._scrubber ? 24.0 : 10.0;
  bool get _allowFocus =>
      widget.onChanged != null && (widget.canRequestFocus || widget.autofocus);

  FocusNode get _effectiveFocusNode {
    if (widget.focusNode != null) return widget.focusNode!;
    return _ownFocusNode ??= FocusNode(
      debugLabel: 'ParfaitSlider',
      canRequestFocus: _allowFocus,
      skipTraversal: !_allowFocus,
    );
  }

  @override
  void didUpdateWidget(ParfaitSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusNode != null && _ownFocusNode != null) {
      _ownFocusNode!.dispose();
      _ownFocusNode = null;
    } else if (widget.focusNode == null && _ownFocusNode != null) {
      _ownFocusNode!
        ..canRequestFocus = _allowFocus
        ..skipTraversal = !_allowFocus;
    }
    if (widget.onChanged == null) {
      if (_interacting) {
        _lastEmitted = null;
        _setInteracting(false);
      }
      _focused = false;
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
    final t = normalized.clamp(0.0, 1.0);
    final d = widget.divisions;
    final delta = d != null && d > 0 ? (t * d).round() * (span / d) : t * span;
    return (widget.min + delta).clamp(widget.min, widget.max);
  }

  double get _step => _discrete ? _span / widget.divisions! : _span * 0.05;

  void _emit(double next) {
    final onChanged = widget.onChanged;
    if (onChanged == null) return;
    final clamped = next.clamp(widget.min, widget.max);
    final previous = _lastEmitted ?? widget.value;
    _lastEmitted = clamped;
    if (_discrete && clamped != previous) {
      AppHaptics.tick();
    }
    onChanged(clamped);
  }

  void _setInteracting(bool next) {
    if (_interacting == next) return;
    _interacting = next;
    if (!widget._scrubber) {
      if (next && widget.label != null) {
        _bubbleController.show();
      } else if (!next && _bubbleController.isShowing) {
        final binding = SchedulerBinding.instance;
        if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
          binding.addPostFrameCallback((_) {
            if (mounted && !_interacting && _bubbleController.isShowing) {
              _bubbleController.hide();
            }
          });
        } else {
          _bubbleController.hide();
        }
      }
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
    final pad = _horizontalPad;
    final usable = math.max(1.0, _trackWidth - pad * 2);
    final raw = ((dx - pad) / usable).clamp(0.0, 1.0);
    final t = direction == TextDirection.rtl ? 1.0 - raw : raw;
    return _denormalize(t);
  }

  String _formatNumber(double value) =>
      value.toStringAsFixed(_step >= 1 ? 0 : (_step >= 0.1 ? 1 : 2));

  String _semanticValue(double target, {required bool current}) {
    final formatted = _formatNumber(target);
    final label = widget.label;
    if (label == null || label.isEmpty) return formatted;
    if (current) return label;
    final replaced = label.replaceFirst(_formatNumber(widget.value), formatted);
    if (replaced != label) return replaced;
    return formatted == label ? target.toStringAsFixed(3) : formatted;
  }

  void _stepTo(double next) {
    if (widget.onChanged == null) return;
    _emit(next);
    _lastEmitted = null;
    widget.onChangeEnd?.call(next);
  }

  void _stepBy(int direction) =>
      _stepTo(_denormalize(_normalize(widget.value + direction * _step)));

  KeyEventResult _handleKeyEvent(KeyEvent event, bool rtl) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowRight:
        _stepBy(rtl ? -1 : 1);
      case LogicalKeyboardKey.arrowLeft:
        _stepBy(rtl ? 1 : -1);
      case LogicalKeyboardKey.arrowUp:
        _stepBy(1);
      case LogicalKeyboardKey.arrowDown:
        _stepBy(-1);
      case LogicalKeyboardKey.home:
        _stepTo(widget.min);
      case LogicalKeyboardKey.end:
        _stepTo(widget.max);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _buildBubble(BuildContext context, double thumbX) {
    final label = widget.label;
    if (label == null) return const SizedBox.shrink();
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    // Wrap in Positioned so Overlay's _RenderTheater passes loose constraints
    // rather than tight full-screen constraints to the follower pill.
    return Positioned(
      left: 0,
      top: 0,
      child: CompositedTransformFollower(
        link: _layerLink,
        showWhenUnlinked: false,
        targetAnchor: Alignment.topLeft,
        followerAnchor: Alignment.bottomCenter,
        offset: Offset(thumbX, -ParfaitSpacing.xs),
        child: IgnorePointer(
          child: AnimatedBuilder(
            animation: _active,
            builder: (context, child) {
              final t = _active.value.clamp(0.0, 1.0);
              return DirectOpacity(
                opacity: t,
                child: Transform.scale(
                  scale: 0.85 + 0.15 * t,
                  alignment: Alignment.bottomCenter,
                  child: child,
                ),
              );
            },
            child: ParfaitSurface(
              color: SurfaceScope.resolveSurface(
                context,
                level: SurfaceLevel.floating,
              ),
              borderRadius: ParfaitShape.pill,
              borderSide: BorderSide(color: colors.specularBorder),
              shadows: theme.isDark
                  ? ParfaitElevation.floatingDark
                  : ParfaitElevation.groupLight,
              padding: const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.sm,
                vertical: ParfaitSpacing.xs,
              ),
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: theme.typography.labelSmall.copyWith(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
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
    final enabled = onChanged != null;
    final direction = Directionality.of(context);
    final rtl = direction == TextDirection.rtl;
    final normalized = _normalize(widget.value);
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final insetDeep = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.insetDeep,
    );

    final activeColor = widget._scrubber
        ? const Color(0xFFFFFFFF)
        : (enabled
              ? colors.accentFill
              : colors.textPrimary.withValues(alpha: 0.32));
    final inactiveColor = widget._scrubber
        ? const Color(0x61FFFFFF)
        : (enabled ? insetDeep : colors.textPrimary.withValues(alpha: 0.12));
    final tickColor = colors.textSecondary.withValues(
      alpha: enabled ? 0.35 : 0.16,
    );
    final activeTickColor = colors.onAccent.withValues(
      alpha: enabled ? 0.45 : 0.2,
    );

    final inc = _denormalize(_normalize(widget.value + _step));
    final dec = _denormalize(_normalize(widget.value - _step));
    final canInc = enabled && inc != widget.value;
    final canDec = enabled && dec != widget.value;
    final pad = _horizontalPad;

    return Semantics(
      slider: true,
      enabled: enabled,
      value: _semanticValue(widget.value, current: true),
      increasedValue: canInc ? _semanticValue(inc, current: false) : null,
      decreasedValue: canDec ? _semanticValue(dec, current: false) : null,
      onIncrease: canInc ? () => _stepBy(1) : null,
      onDecrease: canDec ? () => _stepBy(-1) : null,
      child: Focus(
        focusNode: _effectiveFocusNode,
        autofocus: widget.autofocus,
        canRequestFocus: _allowFocus,
        skipTraversal: !_allowFocus,
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: enabled ? (_, event) => _handleKeyEvent(event, rtl) : null,
        child: LayoutBuilder(
          builder: (context, constraints) {
            _trackWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 200.0;
            final usable = math.max(1.0, _trackWidth - pad * 2);
            final visualT = rtl ? 1.0 - normalized : normalized;
            final thumbX = pad + usable * visualT;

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
                    onTapUp: enabled
                        ? (d) {
                            _setInteracting(false);
                            _stepTo(
                              _valueAtLocalDx(d.localPosition.dx, direction),
                            );
                          }
                        : null,
                    onHorizontalDragDown: enabled
                        ? (_) => _setInteracting(true)
                        : null,
                    onHorizontalDragStart: enabled
                        ? (d) {
                            _setInteracting(true);
                            _emit(
                              _valueAtLocalDx(d.localPosition.dx, direction),
                            );
                          }
                        : null,
                    onHorizontalDragUpdate: enabled
                        ? (d) => _emit(
                            _valueAtLocalDx(d.localPosition.dx, direction),
                          )
                        : null,
                    onHorizontalDragEnd: enabled
                        ? (_) {
                            final committed = _lastEmitted ?? widget.value;
                            _lastEmitted = null;
                            _setInteracting(false);
                            widget.onChangeEnd?.call(committed);
                          }
                        : null,
                    onHorizontalDragCancel: enabled
                        ? () {
                            _lastEmitted = null;
                            _setInteracting(false);
                          }
                        : null,
                    child: SizedBox(
                      height: widget._scrubber
                          ? _touchHeight
                          : (FormFactor.of(context) == FormFactor.pc
                                ? _pcHeight
                                : _touchHeight),
                      width: _trackWidth,
                      child: AnimatedBuilder(
                        animation: _active,
                        builder: (context, _) => CustomPaint(
                          painter: widget._scrubber
                              ? _ScrubberSliderPainter(
                                  value: normalized,
                                  rtl: rtl,
                                  active: _active.value.clamp(0.0, 1.0),
                                  focused: _focused && enabled,
                                  horizontalPad: pad,
                                  activeColor: activeColor,
                                  inactiveColor: inactiveColor,
                                )
                              : _GappedSliderPainter(
                                  value: normalized,
                                  rtl: rtl,
                                  enabled: enabled,
                                  active: _active.value.clamp(0.0, 1.0),
                                  focused: _focused && enabled,
                                  divisions: widget.divisions,
                                  horizontalPad: pad,
                                  activeColor: activeColor,
                                  inactiveColor: inactiveColor,
                                  focusRingColor: colors.focusRing,
                                  tickColor: tickColor,
                                  activeTickColor: activeTickColor,
                                  trackGradient: widget.trackGradient,
                                  trackBorderColor: colors.divider,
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

class _ScrubberSliderPainter extends CustomPainter {
  const _ScrubberSliderPainter({
    required this.value,
    required this.rtl,
    required this.active,
    required this.focused,
    required this.horizontalPad,
    required this.activeColor,
    required this.inactiveColor,
  });

  final double value;
  final bool rtl;
  final double active;
  final bool focused;
  final double horizontalPad;
  final Color activeColor;
  final Color inactiveColor;

  static const _trackHaloMask = MaskFilter.blur(BlurStyle.normal, 2.0);
  static const _thumbShadowMask = MaskFilter.blur(BlurStyle.normal, 2.5);
  static final _trackHaloPaint = Paint()
    ..color = const Color(0x6B000000)
    ..maskFilter = _trackHaloMask;
  static final _thumbShadowPaint = Paint()
    ..color = const Color(0x44000000)
    ..maskFilter = _thumbShadowMask;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final startX = horizontalPad;
    final endX = size.width - horizontalPad;
    final usable = math.max(1.0, endX - startX);
    final visualT = rtl ? 1.0 - value : value;
    final thumbX = startX + usable * visualT;
    final trackH = lerpDouble(3.0, 4.5, active)!;
    final r = trackH / 2;

    final trackRect = Rect.fromLTRB(startX, cy - r, endX, cy + r);
    // Soft dark halo behind the full track keeps both the light inactive run
    // and white active run legible on pure white artwork without a hard wire.
    canvas.drawRRect(
      RRect.fromRectXY(trackRect.inflate(1.0), r + 1.0, r + 1.0),
      _trackHaloPaint,
    );
    canvas.drawRRect(
      RRect.fromRectXY(trackRect, r, r),
      Paint()..color = inactiveColor,
    );

    final activeRect = rtl
        ? Rect.fromLTRB(thumbX, cy - r, endX, cy + r)
        : Rect.fromLTRB(startX, cy - r, thumbX, cy + r);
    if (activeRect.width > 0.5) {
      canvas.drawRRect(
        RRect.fromRectXY(activeRect, r, r),
        Paint()..color = activeColor,
      );
    }

    final thumbRadius = lerpDouble(7.0, 8.5, active)!;
    if (active > 0.01 || focused) {
      canvas.drawCircle(
        Offset(thumbX, cy),
        thumbRadius + 6.0,
        Paint()
          ..color = activeColor.withValues(
            alpha: focused ? 0.24 : 0.16 * active,
          ),
      );
    }
    canvas.drawCircle(Offset(thumbX, cy + 1), thumbRadius, _thumbShadowPaint);
    canvas.drawCircle(
      Offset(thumbX, cy),
      thumbRadius,
      Paint()..color = activeColor,
    );
  }

  @override
  bool shouldRepaint(covariant _ScrubberSliderPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.rtl != rtl ||
      oldDelegate.active != active ||
      oldDelegate.focused != focused ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.inactiveColor != inactiveColor;
}

class _GappedSliderPainter extends CustomPainter {
  const _GappedSliderPainter({
    required this.value,
    required this.rtl,
    required this.enabled,
    required this.active,
    required this.focused,
    required this.divisions,
    required this.horizontalPad,
    required this.activeColor,
    required this.inactiveColor,
    required this.focusRingColor,
    required this.tickColor,
    required this.activeTickColor,
    required this.trackBorderColor,
    this.trackGradient,
  });

  final double value;
  final bool rtl;
  final bool enabled;
  final double active;
  final bool focused;
  final int? divisions;
  final double horizontalPad;
  final Color activeColor;
  final Color inactiveColor;
  final Color focusRingColor;
  final Color tickColor;
  final Color activeTickColor;
  final Color trackBorderColor;
  final List<Color>? trackGradient;

  static const _trackHeight = 6.0;
  static const _gradientTrackHeight = 10.0;
  static const _gap = 6.0;
  static const _restThumbW = 4.0;
  static const _activeThumbW = 2.6;
  static const _restThumbH = 22.0;
  static const _activeThumbH = 27.0;
  static const _thumbShadowMask = MaskFilter.blur(BlurStyle.normal, 2.5);
  static final _enabledThumbShadowPaint = Paint()
    ..color = const Color.from(alpha: 0.25, red: 0, green: 0, blue: 0)
    ..maskFilter = _thumbShadowMask;
  static final _disabledThumbShadowPaint = Paint()
    ..color = const Color.from(alpha: 0.1, red: 0, green: 0, blue: 0)
    ..maskFilter = _thumbShadowMask;

  static Color _sampleGradient(List<Color> colors, double t) {
    final scaled = t.clamp(0.0, 1.0) * (colors.length - 1);
    final i = scaled.floor().clamp(0, colors.length - 2);
    return Color.lerp(colors[i], colors[i + 1], scaled - i)!;
  }

  Color _mute(Color c) {
    if (enabled) return c;
    final l = c.computeLuminance();
    final gray = Color.from(alpha: c.a, red: l, green: l, blue: l);
    return Color.lerp(c, gray, 0.72)!.withValues(alpha: c.a * 0.45);
  }

  void _paintHaloAndFocus(Canvas canvas, RRect haloRRect) {
    if (active > 0.01) {
      canvas.drawRRect(
        haloRRect,
        Paint()..color = activeColor.withValues(alpha: 0.16 * active),
      );
    }
    if (focused) {
      canvas.drawRRect(
        haloRRect,
        Paint()..color = focusRingColor.withValues(alpha: 0.22),
      );
      canvas.drawRRect(
        haloRRect,
        Paint()
          ..color = focusRingColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
  }

  void _paintGradient(Canvas canvas, List<Color> gradient, Rect r, double tx) {
    final cy = r.center.dy;
    final rr = RRect.fromRectXY(r, r.height / 2, r.height / 2);
    final colors = [
      for (final c in (rtl ? gradient.reversed : gradient)) _mute(c),
    ];
    final border = Paint()
      ..color = trackBorderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75;
    canvas.drawRRect(
      rr,
      Paint()..shader = LinearGradient(colors: colors).createShader(r),
    );
    canvas.drawRRect(rr, border);

    final thumbR = lerpDouble(9.0, 11.0, active)!;
    final center = Offset(tx, cy);
    final halo = Rect.fromCircle(center: center, radius: thumbR + 4.0);
    _paintHaloAndFocus(
      canvas,
      RRect.fromRectXY(halo, halo.width / 2, halo.width / 2),
    );
    canvas.drawCircle(
      Offset(tx, cy + 1.0),
      thumbR,
      enabled ? _enabledThumbShadowPaint : _disabledThumbShadowPaint,
    );
    final whiteAlpha = enabled ? 1.0 : 0.55;
    canvas.drawCircle(
      center,
      thumbR,
      Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: whiteAlpha),
    );
    canvas.drawCircle(center, thumbR, border..strokeWidth = 0.5);
    canvas.drawCircle(
      center,
      thumbR - 2.5,
      Paint()..color = _mute(_sampleGradient(gradient, value)),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final startX = horizontalPad;
    final endX = size.width - horizontalPad;
    final usable = math.max(1.0, endX - startX);
    final visualT = rtl ? 1.0 - value : value;
    final thumbX = startX + usable * visualT;

    final gradient = trackGradient;
    if (gradient != null && gradient.length >= 2) {
      const hr = _gradientTrackHeight / 2;
      final r = Rect.fromLTRB(startX, cy - hr, endX, cy + hr);
      _paintGradient(canvas, gradient, r, thumbX);
      return;
    }

    final thumbW = lerpDouble(_restThumbW, _activeThumbW, active)!;
    final thumbH = lerpDouble(_restThumbH, _activeThumbH, active)!;
    final halfGap = thumbW / 2 + _gap;
    const outerCap = Radius.elliptical(_trackHeight / 2, _trackHeight / 2);
    const innerCap = Radius.elliptical(ParfaitSpacing.xxs, ParfaitSpacing.xxs);

    final leftEnd = thumbX - halfGap;
    final rightStart = thumbX + halfGap;

    void drawTrack(double a, double b, bool leftOuter, Color color) {
      if (b - a <= 1.0) return;
      final leftR = leftOuter ? outerCap : innerCap;
      final rightR = leftOuter ? innerCap : outerCap;
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTRB(a, cy - _trackHeight / 2, b, cy + _trackHeight / 2),
          topLeft: leftR,
          bottomLeft: leftR,
          topRight: rightR,
          bottomRight: rightR,
        ),
        Paint()..color = color,
      );
    }

    drawTrack(startX, leftEnd, true, rtl ? inactiveColor : activeColor);
    drawTrack(rightStart, endX, false, rtl ? activeColor : inactiveColor);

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
    final halo = thumbRect.inflate(4);
    _paintHaloAndFocus(
      canvas,
      RRect.fromRectXY(halo, halo.width / 2, halo.width / 2),
    );
    canvas.drawRRect(
      RRect.fromRectXY(thumbRect, thumbW / 2, thumbW / 2),
      Paint()..color = activeColor,
    );
  }

  @override
  bool shouldRepaint(covariant _GappedSliderPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.rtl != rtl ||
      oldDelegate.enabled != enabled ||
      oldDelegate.active != active ||
      oldDelegate.focused != focused ||
      oldDelegate.divisions != divisions ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.inactiveColor != inactiveColor ||
      oldDelegate.focusRingColor != focusRingColor ||
      oldDelegate.trackBorderColor != trackBorderColor ||
      !listEquals(oldDelegate.trackGradient, trackGradient);
}
