import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_color_engine.dart';
import '../tokens/parfait_shape.dart';

/// Unified non-Material interactive hit target with hover, focus, press
/// highlight, optional spring scale, and right-click support.
///
/// Steady list rows and gallery cards leave [scaleOnPress] `false` (`MOTION-06`);
/// floating controls and pills opt into elastic press scaling.
///
/// The highlight controller is allocated lazily on first hover/press/focus so
/// idle feed cards, rows, chips, and tabs carry zero tickers and skip
/// transparent `drawRSuperellipse` paint calls at rest.
class ParfaitTappable extends StatefulWidget {
  const ParfaitTappable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapDown,
    this.focusNode,
    this.borderRadius = ParfaitShape.control,
    this.highlightColor,
    this.hoverColor,
    this.focusRingColor,
    this.scaleOnPress = false,
    this.minSize,
    this.minHitSize,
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
  final FocusNode? focusNode;
  final BorderRadiusGeometry borderRadius;
  final Color? highlightColor;
  final Color? hoverColor;
  final Color? focusRingColor;
  final bool scaleOnPress;
  final Size? minSize;

  /// Optional outer hit-test minimum size (e.g. 48dp touch target) applied
  /// outside the foreground hover/press/focus overlay and press scale so
  /// visual feedback stays strictly on the inner pill.
  final Size? minHitSize;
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

class _ParfaitTappableState extends State<ParfaitTappable>
    with SingleTickerProviderStateMixin {
  static const _transparent = Color(0x00000000);

  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;
  bool _deactivated = false;

  late final Map<Type, Action<Intent>> _actions = <Type, Action<Intent>>{
    ActivateIntent: CallbackAction<ActivateIntent>(
      onInvoke: (_) {
        _activate();
        return null;
      },
    ),
  };

  Duration _fadeDuration = Duration.zero;
  bool _pressFeedback = true;
  bool _motionEnabled = true;
  ParfaitColorTokens? _themeColors;
  AnimationController? _fadeController;
  Color _fromColor = _transparent;
  Color _toColor = _transparent;
  BorderSide _fromBorder = BorderSide.none;
  BorderSide _toBorder = BorderSide.none;

  Color _currentOverlayColor() {
    final controller = _fadeController;
    if (controller == null || controller.value >= 1.0) return _toColor;
    final t = MotionTokens.stateFadeCurve.transform(controller.value);
    return Color.lerp(_fromColor, _toColor, t) ?? _toColor;
  }

  BorderSide _currentBorderSide() {
    final controller = _fadeController;
    if (controller == null || controller.value >= 1.0) return _toBorder;
    final t = MotionTokens.stateFadeCurve.transform(controller.value);
    return BorderSide.lerp(_fromBorder, _toBorder, t);
  }

  bool get _scalesOnPress =>
      widget.scaleOnPress && _pressFeedback && _motionEnabled;

  Color _targetOverlayColor() {
    if (!widget._interactive) return _transparent;
    final hover =
        widget.hoverColor ??
        _themeColors?.hoverOverlay ??
        const Color(0x0B000000);
    if (_pressed) {
      return _scalesOnPress
          ? widget.highlightColor ?? (_hovered ? hover : _transparent)
          : widget.highlightColor ??
                _themeColors?.pressOverlay ??
                const Color(0x16000000);
    }
    return _hovered ? hover : _transparent;
  }

  BorderSide _targetBorderSide() {
    final ring = widget.focusRingColor ?? _themeColors?.focusRing;
    return widget._interactive && _focused && ring != null
        ? BorderSide(color: ring, width: 1.5)
        : BorderSide.none;
  }

  void _syncVisualTargets({required bool animate}) {
    final nextColor = _targetOverlayColor();
    final nextBorder = _targetBorderSide();
    if (nextColor == _toColor && nextBorder == _toBorder) return;
    final duration = animate ? _fadeDuration : Duration.zero;
    if (duration == Duration.zero) {
      _fromColor = _toColor = nextColor;
      _fromBorder = _toBorder = nextBorder;
      _fadeController?.value = 1.0;
    } else {
      _fromColor = _currentOverlayColor();
      _fromBorder = _currentBorderSide();
      _toColor = nextColor;
      _toBorder = nextBorder;
      final controller = _fadeController ??= AnimationController(
        vsync: this,
        value: 1.0,
      );
      controller.duration = duration;
      unawaited(controller.forward(from: 0.0));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _deactivated = false;
    _fadeDuration = MotionTokens.resolve(context, MotionTokens.stateFade);
    _pressFeedback = MotionScope.pressFeedbackOf(context);
    _motionEnabled = MotionTokens.enabled(context);
    _themeColors = ParfaitTheme.maybeOf(
      context,
      aspect: ParfaitThemeAspect.colors,
    )?.colors;
    _syncVisualTargets(animate: false);
  }

  @override
  void activate() {
    super.activate();
    _deactivated = false;
    _syncVisualTargets(animate: false);
  }

  @override
  void deactivate() {
    _deactivated = true;
    super.deactivate();
  }

  @override
  void didUpdateWidget(covariant ParfaitTappable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget._interactive && (_pressed || _hovered || _focused)) {
      _pressed = false;
      _hovered = false;
      _focused = false;
    }
    if (widget._interactive != oldWidget._interactive ||
        widget.highlightColor != oldWidget.highlightColor ||
        widget.hoverColor != oldWidget.hoverColor ||
        widget.focusRingColor != oldWidget.focusRingColor ||
        widget.scaleOnPress != oldWidget.scaleOnPress) {
      _syncVisualTargets(animate: true);
    }
  }

  @override
  void dispose() {
    _fadeController?.dispose();
    super.dispose();
  }

  void _syncState(VoidCallback update, {bool animate = true}) {
    update();
    if (!mounted || _deactivated) return;
    _syncVisualTargets(animate: animate);
    setState(() {});
  }

  void _setPressed(bool value) {
    if (_pressed != value) {
      // Snap press-in so mouse clicks and post-hold touches acknowledge on
      // frame 1; fade smoothly on release.
      _syncState(() => _pressed = value, animate: !value);
    }
  }

  void _setHovered(bool value) {
    if (_hovered != value) _syncState(() => _hovered = value);
  }

  void _setFocused(bool value) {
    if (_focused != value) _syncState(() => _focused = value);
  }

  void _activate() {
    if (!widget._interactive) return;
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final interactive = widget._interactive;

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

    content = AnimatedBuilder(
      animation: _fadeController ?? kAlwaysDismissedAnimation,
      child: content,
      builder: (_, child) {
        final overlayColor = _currentOverlayColor();
        final borderSide = _currentBorderSide();
        final hasOverlay = overlayColor.a > 0 || borderSide != BorderSide.none;
        return DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: hasOverlay
              ? ShapeDecoration(
                  color: overlayColor,
                  shape: ParfaitShape.superellipse(
                    widget.borderRadius,
                    side: borderSide,
                  ),
                )
              : const BoxDecoration(),
          child: child,
        );
      },
    );

    if (widget.scaleOnPress) {
      final (duration, curve) = MotionTokens.springCurve(
        context,
        MotionSpring.spatialFast,
      );
      content = AnimatedScale(
        scale: interactive && _pressed && _scalesOnPress
            ? MotionTokens.pillPressScale
            : 1.0,
        duration: duration,
        curve: curve,
        child: content,
      );
    }

    if (widget.minHitSize case final hitSize?) {
      content = ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: hitSize.width,
          minHeight: hitSize.height,
        ),
        child: Center(widthFactor: 1, heightFactor: 1, child: content),
      );
    }

    final target = Semantics(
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
    );
    return FocusableActionDetector(
      focusNode: widget.focusNode,
      enabled: interactive,
      mouseCursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
      onShowHoverHighlight: _setHovered,
      onShowFocusHighlight: _setFocused,
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: _actions,
      child: target,
    );
  }
}
