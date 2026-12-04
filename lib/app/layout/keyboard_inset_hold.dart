import 'package:flutter/widgets.dart';

import '../motion/motion_tokens.dart' show TickerModeWatch;

/// Freezes [MediaQueryData.viewInsets] for routes covered by a foreground route
/// or hidden on an inactive branch tab, so opening the IME on a foreground
/// search page or modal sheet never triggers offscreen feed relayouts
/// (`SYS-07` / `LAYOUT-10` complement).
class KeyboardInsetHold extends StatefulWidget {
  const KeyboardInsetHold({
    super.key,
    this.secondaryAnimation,
    required this.child,
  });

  /// Secondary animation of the enclosing [ModalRoute], when available.
  /// Any non-dismissed value (`> 0`) means another route is covering or
  /// transitioning over this route.
  final Animation<double>? secondaryAnimation;

  final Widget child;

  @override
  State<KeyboardInsetHold> createState() => _KeyboardInsetHoldState();
}

class _KeyboardInsetHoldState extends State<KeyboardInsetHold>
    with TickerModeWatch {
  EdgeInsets _heldViewInsets = EdgeInsets.zero;
  bool _covered = false;

  @override
  void initState() {
    super.initState();
    widget.secondaryAnimation?.addStatusListener(_onSecondaryStatus);
    _covered = _isCoveredByAnimation(widget.secondaryAnimation);
  }

  @override
  void didUpdateWidget(KeyboardInsetHold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.secondaryAnimation, widget.secondaryAnimation)) {
      oldWidget.secondaryAnimation?.removeStatusListener(_onSecondaryStatus);
      widget.secondaryAnimation?.addStatusListener(_onSecondaryStatus);
      _covered = _isCoveredByAnimation(widget.secondaryAnimation);
    }
  }

  @override
  void dispose() {
    widget.secondaryAnimation?.removeStatusListener(_onSecondaryStatus);
    super.dispose();
  }

  bool _isCoveredByAnimation(Animation<double>? anim) =>
      anim != null &&
      (anim.status == AnimationStatus.forward ||
          anim.status == AnimationStatus.completed);

  void _onSecondaryStatus(AnimationStatus status) {
    final next =
        status == AnimationStatus.forward ||
        status == AnimationStatus.completed;
    if (next != _covered && mounted) {
      setState(() => _covered = next);
    }
  }

  @override
  void didChangeTickerMode(bool enabled) {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final held = _covered || !tickersEnabled;
    final mq = MediaQuery.maybeOf(context);
    if (mq == null) return widget.child;
    if (!held) {
      _heldViewInsets = mq.viewInsets;
    }
    // Keep MediaQuery constantly in the tree so toggling held state never
    // reparents or resets child state (scroll positions, text controllers).
    return MediaQuery(
      data: held ? mq.copyWith(viewInsets: _heldViewInsets) : mq,
      child: widget.child,
    );
  }
}
