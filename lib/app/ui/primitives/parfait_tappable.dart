import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../tokens/parfait_shape.dart';

/// Unified non-Material interactive hit target with hover, focus, press
/// highlight, optional spring scale, and right-click support.
///
/// Steady list rows and gallery cards leave [scaleOnPress] `false` (`MOTION-06`);
/// floating controls and pills opt into elastic press scaling.
class ParfaitTappable extends StatefulWidget {
  const ParfaitTappable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapDown,
    this.borderRadius = ParfaitShape.control,
    this.highlightColor,
    this.hoverColor,
    this.focusRingColor,
    this.scaleOnPress = false,
    this.minSize,
    this.semanticLabel,
    this.onTapHint,
    this.semanticButton = true,
    this.selected,
    this.expanded,
    this.enabled = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureTapDownCallback? onSecondaryTapDown;
  final BorderRadiusGeometry borderRadius;
  final Color? highlightColor;
  final Color? hoverColor;
  final Color? focusRingColor;
  final bool scaleOnPress;
  final Size? minSize;
  final String? semanticLabel;
  final String? onTapHint;
  final bool semanticButton;
  final bool? selected;
  final bool? expanded;
  final bool enabled;

  bool get _interactive =>
      enabled &&
      (onTap != null || onLongPress != null || onSecondaryTapDown != null);

  @override
  State<ParfaitTappable> createState() => _ParfaitTappableState();
}

class _ParfaitTappableState extends State<ParfaitTappable> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  void _activate() {
    if (!widget._interactive) return;
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final interactive = widget._interactive;
    final overlayColor = !interactive
        ? const Color(0x00000000)
        : _pressed
        ? (widget.highlightColor ?? const Color(0x16000000))
        : _hovered
        ? (widget.hoverColor ?? const Color(0x0B000000))
        : const Color(0x00000000);
    final borderSide = interactive && _focused && widget.focusRingColor != null
        ? BorderSide(color: widget.focusRingColor!, width: 1.5)
        : BorderSide.none;

    Widget content = widget.child;
    if (widget.minSize case final minSize?) {
      content = ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: minSize.width,
          minHeight: minSize.height,
        ),
        child: content,
      );
    }

    content = AnimatedContainer(
      duration: MotionTokens.resolve(context, MotionTokens.stateFade),
      curve: MotionTokens.stateFadeCurve,
      decoration: ShapeDecoration(
        color: overlayColor,
        shape: ParfaitShape.superellipse(widget.borderRadius, side: borderSide),
      ),
      child: content,
    );

    if (widget.scaleOnPress && interactive) {
      final (duration, curve) = MotionTokens.springCurve(
        context,
        MotionSpring.spatialFast,
      );
      content = AnimatedScale(
        scale: _pressed ? MotionTokens.pillPressScale : 1.0,
        duration: duration,
        curve: curve,
        child: content,
      );
    }

    return FocusableActionDetector(
      enabled: interactive,
      mouseCursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
      onShowHoverHighlight: (hovered) {
        if (_hovered != hovered) setState(() => _hovered = hovered);
      },
      onShowFocusHighlight: (focused) {
        if (_focused != focused) setState(() => _focused = focused);
      },
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _activate();
            return null;
          },
        ),
      },
      child: Semantics(
        button: widget.semanticButton,
        enabled: interactive,
        selected: widget.selected,
        expanded: widget.expanded,
        label: widget.semanticLabel,
        onTapHint: widget.onTapHint,
        onTap: widget.onTap != null && interactive ? _activate : null,
        onLongPress: widget.onLongPress != null && interactive
            ? widget.onLongPress
            : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: interactive ? widget.onTap : null,
          onLongPress: interactive ? widget.onLongPress : null,
          onSecondaryTapDown: interactive ? widget.onSecondaryTapDown : null,
          onTapDown: interactive ? (_) => _setPressed(true) : null,
          onTapUp: interactive ? (_) => _setPressed(false) : null,
          onTapCancel: interactive ? () => _setPressed(false) : null,
          child: content,
        ),
      ),
    );
  }
}
