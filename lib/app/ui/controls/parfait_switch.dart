import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../motion/motion_tokens.dart';
import '../glass/lens_content.dart';
import '../glass/liquid_glass_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_spacing.dart';

const _inset = 4.0;
const _restThumbW = 22.0;
const _stretchedThumbW = 29.0;
const _restThumbH = 22.0;
const _stretchedThumbH = 23.5;
const _glassHeldThumbW = 36.0;
const _glassHeldThumbH = 34.0;
const _glassTravel = ParfaitSwitch.trackWidth - ParfaitSwitch.trackHeight;
const _opaqueTravel = ParfaitSwitch.trackWidth - _inset * 2 - _stretchedThumbW;
const _glassThumbOverhang =
    (_glassHeldThumbW - ParfaitSwitch.trackHeight) * 0.5;

/// Elastic pill switch built purely on `flutter/widgets.dart` (`0` `material_ui`):
/// pressing or dragging stretches and lifts the thumb horizontally, supporting
/// both tap and horizontal slide-to-toggle with spring settle.
class ParfaitSwitch extends StatefulWidget {
  const ParfaitSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.locked = false,
    this.lockedIcon,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  /// Marks a disabled-selected switch as intentionally locked (tinted active
  /// track plus optional [lockedIcon] centered inside the thumb).
  final bool locked;
  final IconData? lockedIcon;

  static const trackWidth = 50.0;
  static const trackHeight = 30.0;

  @override
  State<ParfaitSwitch> createState() => _ParfaitSwitchState();
}

class _ParfaitSwitchState extends State<ParfaitSwitch>
    with TickerProviderStateMixin {
  late final AnimationController _pos = AnimationController.unbounded(
    vsync: this,
    value: widget.value ? 1.0 : 0.0,
  );
  late final AnimationController _stretch = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );
  late final Listenable _motion = Listenable.merge([_pos, _stretch]);

  Timer? _tapLiftTimer;
  bool _pressed = false;
  bool _dragging = false;
  bool _focused = false;
  bool _hovered = false;
  double _dragPos = 0.0;

  bool _isGlass = false;

  bool get _enabled => widget.onChanged != null;
  double get _dir => Directionality.of(context) == TextDirection.rtl ? -1 : 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isGlass =
        LiquidGlassSurface.resolveEffectiveMode(context) !=
        GlassMaterialMode.none;
  }

  void _setHovered(bool next) {
    if (_hovered != next) setState(() => _hovered = next);
  }

  void _springTo(AnimationController c, double target) {
    final spring = MotionTokens.spring(context, MotionSpring.spatialFast);
    if (spring == null) {
      c.stop();
      c.value = target;
      return;
    }
    unawaited(
      c.animateWith(
        SpringSimulation(spring, c.value, target, c.velocity, snapToEnd: true),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant ParfaitSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value && !_dragging) {
      final across = (_pos.value - (widget.value ? 1.0 : 0.0)).abs() > 0.5;
      if (across && _enabled && _isGlass && _tapLiftTimer == null) {
        _liftAcross();
      }
      _springTo(_pos, widget.value ? 1.0 : 0.0);
    }
    if (!_enabled && (_pressed || _dragging || _hovered)) {
      _cancelTapLift();
      _pressed = _dragging = _hovered = false;
      _springTo(_stretch, 0.0);
      _springTo(_pos, widget.value ? 1.0 : 0.0);
    }
  }

  @override
  void dispose() {
    _cancelTapLift();
    _pos.dispose();
    _stretch.dispose();
    super.dispose();
  }

  void _cancelTapLift() {
    _tapLiftTimer?.cancel();
    _tapLiftTimer = null;
  }

  void _setPressed(bool next) {
    if (next) _cancelTapLift();
    if (_pressed == next) return;
    _pressed = next;
    _springTo(_stretch, next ? 1.0 : 0.0);
  }

  void _liftAcross() {
    final hold = MotionTokens.resolve(context, MotionTokens.chrome);
    if (hold == Duration.zero) {
      _cancelTapLift();
      _setPressed(false);
      return;
    }
    _setPressed(true);
    _tapLiftTimer = Timer(hold, () {
      _tapLiftTimer = null;
      if (mounted) _setPressed(false);
    });
  }

  void _onDragStart(DragStartDetails _) {
    if (!_enabled) return;
    _dragging = true;
    _dragPos = _pos.value.clamp(0.0, 1.0);
    _setPressed(true);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging || !_enabled) return;
    final travel = _isGlass ? _glassTravel : _opaqueTravel;
    _dragPos = (_dragPos + _dir * details.delta.dx / travel).clamp(0.0, 1.0);
    _pos
      ..stop()
      ..value = _dragPos;
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_dragging) return;
    _dragging = false;
    _setPressed(false);
    final vx = _dir * details.velocity.pixelsPerSecond.dx;
    final next = vx.abs() > 120 ? vx > 0 : _dragPos >= 0.5;
    if (next != widget.value) {
      widget.onChanged?.call(next);
      // Spring smoothly toward the dragged intent; if a controlled parent
      // declines the update on the next frame, settle back to `widget.value`.
      _springTo(_pos, next ? 1.0 : 0.0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_dragging && widget.value != next) {
          _springTo(_pos, widget.value ? 1.0 : 0.0);
        }
      });
      return;
    }
    _springTo(_pos, widget.value ? 1.0 : 0.0);
  }

  void _onDragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _setPressed(false);
    _springTo(_pos, widget.value ? 1.0 : 0.0);
  }

  void _onTap() {
    if (!_enabled) return;
    final next = !widget.value;
    if (_isGlass) {
      _liftAcross();
    } else {
      _setPressed(false);
    }
    widget.onChanged?.call(next);
    if (_isGlass) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_dragging && widget.value != next) {
          _cancelTapLift();
          _setPressed(false);
        }
      });
    }
  }

  void _onTapCancel() {
    if (_dragging) return;
    _cancelTapLift();
    _setPressed(false);
  }

  Widget _buildTrack(
    BuildContext context,
    ParfaitThemeData theme,
    bool showLocked,
  ) {
    final colors = theme.colors;
    final dark = theme.isDark;
    final insetDeep = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.insetDeep,
    );
    final offTrack = dark
        ? insetDeep
        : Color.alphaBlend(
            colors.textPrimary.withValues(alpha: 0.14),
            insetDeep,
          );
    final onTrack = _enabled
        ? colors.accentFill
        : showLocked
        ? Color.alphaBlend(colors.accentFill.withValues(alpha: 0.40), insetDeep)
        : offTrack;
    final mutedThumb = colors.textPrimary.withValues(alpha: 0.38);
    final offThumb = _enabled
        ? (dark
              ? colors.textPrimary.withValues(alpha: 0.88)
              : const Color(0xFFFFFFFF))
        : mutedThumb;
    final onThumb = showLocked || _enabled ? colors.onAccent : mutedThumb;
    final lockedIconColor = dark && colors.onAccent.computeLuminance() > 0.5
        ? colors.accentSoft
        : colors.accentText;
    final t = _pos.value.clamp(0.0, 1.0);
    final s = _stretch.value.clamp(0.0, 1.0);
    final baseTrack = Color.lerp(offTrack, onTrack, t)!;
    final trackColor =
        (_enabled && _hovered
                ? Color.alphaBlend(colors.hoverOverlay, baseTrack)
                : baseTrack)
            .withValues(alpha: _enabled || showLocked ? 1.0 : 0.45);
    final isGlass = _isGlass;
    final heldW = isGlass ? _glassHeldThumbW : _stretchedThumbW;
    final heldH = isGlass ? _glassHeldThumbH : _stretchedThumbH;
    final thumbW = lerpDouble(_restThumbW, heldW, s)!;
    final thumbH = lerpDouble(_restThumbH, heldH, s)!;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final double thumbLeft;
    if (isGlass) {
      final along =
          ParfaitSwitch.trackHeight * 0.5 + _glassTravel * (rtl ? 1.0 - t : t);
      thumbLeft = along - thumbW * 0.5;
    } else {
      final maxLeft = ParfaitSwitch.trackWidth - _inset * 2 - thumbW;
      thumbLeft = _inset + maxLeft * (rtl ? 1.0 - t : t);
    }
    final thumbTop = (ParfaitSwitch.trackHeight - thumbH) * 0.5;
    final thumbColor = Color.lerp(offThumb, onThumb, t)!;
    final lockedIconWidget = showLocked && widget.lockedIcon != null
        ? Center(
            child: Icon(widget.lockedIcon, size: 12, color: lockedIconColor),
          )
        : null;
    final Widget thumb = isGlass
        ? Stack(
            fit: StackFit.expand,
            children: [
              LensGlass(
                lift: s,
                fill: thumbColor,
                shadow: BoxShadow(
                  color: const Color(
                    0xFF000000,
                  ).withValues(alpha: dark ? 0.34 : 0.20),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ),
              ?lockedIconWidget,
            ],
          )
        : DecoratedBox(
            decoration: ShapeDecoration(
              color: thumbColor,
              shape: const StadiumBorder(),
              shadows: [
                BoxShadow(
                  color: const Color(
                    0xFF000000,
                  ).withValues(alpha: (dark ? 0.34 : 0.16) + 0.08 * s),
                  blurRadius: 3.0 + 3.0 * s,
                  offset: Offset(0, 1.0 + 0.8 * s),
                ),
              ],
            ),
            child: lockedIconWidget,
          );
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: trackColor,
        shape: StadiumBorder(
          side: _focused
              ? BorderSide(color: colors.focusRing, width: 2)
              : BorderSide.none,
        ),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: thumbLeft,
            top: thumbTop,
            width: thumbW,
            height: thumbH,
            child: thumb,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final showLocked = widget.locked && widget.value && !_enabled;
    return Semantics(
      toggled: widget.value,
      enabled: _enabled,
      onTap: _enabled ? _onTap : null,
      child: FocusableActionDetector(
        enabled: _enabled,
        onShowFocusHighlight: (show) {
          if (_focused != show) setState(() => _focused = show);
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _onTap();
              return null;
            },
          ),
        },
        child: MouseRegion(
          cursor: _enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onEnter: _enabled ? (_) => _setHovered(true) : null,
          onExit: (_) => _setHovered(false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onTapDown: _enabled ? (_) => _setPressed(true) : null,
            onTap: _enabled ? _onTap : null,
            onTapCancel: _enabled ? _onTapCancel : null,
            onHorizontalDragStart: _enabled ? _onDragStart : null,
            onHorizontalDragUpdate: _enabled ? _onDragUpdate : null,
            onHorizontalDragEnd: _enabled ? _onDragEnd : null,
            onHorizontalDragCancel: _enabled ? _onDragCancel : null,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth:
                    ParfaitSwitch.trackWidth +
                    (_isGlass ? _glassThumbOverhang * 2 : 0),
                minHeight: ParfaitSpacing.touchMin,
              ),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: SizedBox(
                  width: ParfaitSwitch.trackWidth,
                  height: ParfaitSwitch.trackHeight,
                  child: AnimatedBuilder(
                    animation: _motion,
                    builder: (ctx, _) => _buildTrack(ctx, theme, showLocked),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
