import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';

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
  static const _inset = 4.0;
  static const _restThumbWidth = 22.0;
  static const _stretchedThumbWidth = 29.0;
  static const _restThumbHeight = 22.0;
  static const _stretchedThumbHeight = 23.5;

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

  bool _pressed = false;
  bool _dragging = false;
  bool _focused = false;
  double _dragPos = 0.0;

  bool get _enabled => widget.onChanged != null;

  void _springTo(AnimationController controller, double target) {
    final spring = MotionTokens.spring(context, MotionSpring.spatialFast);
    if (spring == null) {
      controller.stop();
      controller.value = target;
      return;
    }
    unawaited(
      controller.animateWith(
        SpringSimulation(
          spring,
          controller.value,
          target,
          controller.velocity,
          snapToEnd: true,
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant ParfaitSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value && !_dragging) {
      _springTo(_pos, widget.value ? 1.0 : 0.0);
    }
    if (!_enabled && (_pressed || _dragging)) {
      _pressed = false;
      _dragging = false;
      _springTo(_stretch, 0.0);
      _springTo(_pos, widget.value ? 1.0 : 0.0);
    }
  }

  @override
  void dispose() {
    _pos.dispose();
    _stretch.dispose();
    super.dispose();
  }

  void _setPressed(bool next) {
    if (_pressed == next) return;
    _pressed = next;
    _springTo(_stretch, next ? 1.0 : 0.0);
  }

  void _onDragStart(DragStartDetails details) {
    if (!_enabled) return;
    _dragging = true;
    _dragPos = _pos.value.clamp(0.0, 1.0);
    _setPressed(true);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging || !_enabled) return;
    final dir = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    final travel =
        ParfaitSwitch.trackWidth -
        ParfaitSwitch._inset * 2 -
        ParfaitSwitch._stretchedThumbWidth;
    if (travel <= 0) return;
    _dragPos = (_dragPos + dir * details.delta.dx / travel).clamp(0.0, 1.0);
    _pos.stop();
    _pos.value = _dragPos;
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_dragging) return;
    _dragging = false;
    _setPressed(false);
    final dir = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    final vx = dir * details.velocity.pixelsPerSecond.dx;
    final next = vx.abs() > 120 ? vx > 0 : _dragPos >= 0.5;
    if (next != widget.value) {
      widget.onChanged?.call(next);
      // Spring smoothly toward the dragged intent; if a controlled parent
      // declines the update on the next frame, settle back to `widget.value`.
      _springTo(_pos, next ? 1.0 : 0.0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _dragging) return;
        if (widget.value != next) {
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
    _setPressed(false);
    widget.onChanged?.call(!widget.value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final dark = theme.isDark;
    final insetDeep = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.insetDeep,
    );
    final showLocked = widget.locked && widget.value && !_enabled;
    final rtl = Directionality.of(context) == TextDirection.rtl;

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
    final disabledFactor = _enabled || showLocked ? 1.0 : 0.45;
    final offThumbFill = _enabled
        ? (dark
              ? colors.textPrimary.withValues(alpha: 0.88)
              : const Color(0xFFFFFFFF))
        : colors.textPrimary.withValues(alpha: 0.38);
    final onThumbFill = showLocked || _enabled
        ? colors.onAccent
        : colors.textPrimary.withValues(alpha: 0.38);
    final lockedIconColor = dark && colors.onAccent.computeLuminance() > 0.5
        ? colors.accentSoft
        : colors.accentText;

    return Semantics(
      toggled: widget.value,
      enabled: _enabled,
      onTap: _enabled ? _onTap : null,
      child: FocusableActionDetector(
        enabled: _enabled,
        onShowFocusHighlight: (show) {
          if (_focused != show) setState(() => _focused = show);
        },
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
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
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _enabled ? (_) => _setPressed(true) : null,
            onPointerUp: _enabled ? (_) => _setPressed(false) : null,
            onPointerCancel: _enabled ? (_) => _setPressed(false) : null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onTap: _enabled ? _onTap : null,
              onHorizontalDragStart: _enabled ? _onDragStart : null,
              onHorizontalDragUpdate: _enabled ? _onDragUpdate : null,
              onHorizontalDragEnd: _enabled ? _onDragEnd : null,
              onHorizontalDragCancel: _enabled ? _onDragCancel : null,
              child: SizedBox(
                width: ParfaitSwitch.trackWidth,
                height: ParfaitSwitch.trackHeight,
                child: AnimatedBuilder(
                  animation: _motion,
                  builder: (context, _) {
                    final t = _pos.value.clamp(0.0, 1.0);
                    final s = _stretch.value.clamp(0.0, 1.0);
                    final trackColor = Color.lerp(
                      offTrack,
                      onTrack,
                      t,
                    )!.withValues(alpha: disabledFactor);
                    final thumbW = lerpDouble(
                      ParfaitSwitch._restThumbWidth,
                      ParfaitSwitch._stretchedThumbWidth,
                      s,
                    )!;
                    final thumbH = lerpDouble(
                      ParfaitSwitch._restThumbHeight,
                      ParfaitSwitch._stretchedThumbHeight,
                      s,
                    )!;
                    final maxLeft =
                        ParfaitSwitch.trackWidth -
                        ParfaitSwitch._inset * 2 -
                        thumbW;
                    final visualT = rtl ? 1.0 - t : t;
                    final thumbLeft = ParfaitSwitch._inset + maxLeft * visualT;
                    final thumbTop = (ParfaitSwitch.trackHeight - thumbH) / 2;

                    final thumbColor = Color.lerp(
                      offThumbFill,
                      onThumbFill,
                      t,
                    )!;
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
                            child: DecoratedBox(
                              decoration: ShapeDecoration(
                                color: thumbColor,
                                shape: const StadiumBorder(),
                                shadows: [
                                  BoxShadow(
                                    color: const Color(0xFF000000).withValues(
                                      alpha: (dark ? 0.34 : 0.16) + 0.08 * s,
                                    ),
                                    blurRadius: 3.0 + 3.0 * s,
                                    offset: Offset(0, 1.0 + 0.8 * s),
                                  ),
                                ],
                              ),
                              child: showLocked && widget.lockedIcon != null
                                  ? Center(
                                      child: Icon(
                                        widget.lockedIcon,
                                        size: 12,
                                        color: lockedIconColor,
                                      ),
                                    )
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
