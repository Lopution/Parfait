import 'package:flutter/widgets.dart';

import '../motion/motion_tokens.dart';
import '../navigation/home_shell_metrics.dart';
import '../pull_to_refresh.dart';
import 'func_bottom_nav.dart' show BranchRootScope;

/// Broadcast signal for branch-level re-taps — a tap on the already-selected
/// home destination returns that branch to its root and asks the visible page
/// to scroll to the top.
class ReTapChannel extends ChangeNotifier {
  int _branch = -1;

  int get branch => _branch;

  void emit(int branch) {
    _branch = branch;
    notifyListeners();
  }
}

final _deepJumpResetters = Expando<Set<VoidCallback>>('deepJumpReset');

/// Registers [onDeepJump] to fire right before [reTapScrollToTop] jumps
/// [controller] across more than two viewports, letting masonry slivers mount
/// cleanly from index `0` instead of laying out every skipped item backwards.
VoidCallback registerDeepJumpReset(
  ScrollController controller,
  VoidCallback onDeepJump,
) {
  final set = _deepJumpResetters[controller] ??= <VoidCallback>{};
  set.add(onDeepJump);
  return () {
    set.remove(onDeepJump);
    if (set.isEmpty) _deepJumpResetters[controller] = null;
  };
}

void _notifyDeepJump(ScrollController controller) {
  final listeners = _deepJumpResetters[controller];
  if (listeners == null || listeners.isEmpty) return;
  for (final listener in List<VoidCallback>.of(listeners)) {
    listener();
  }
}

/// Scrolls an explicit page controller to the top using the app motion gate.
/// A list already at the top refreshes instead (HCI 10), when its
/// [PullToRefresh] was given [controller].
void reTapScrollToTop(BuildContext context, ScrollController controller) {
  if (BranchRootScope.isBranchRoot(context)) {
    HomeShellChrome.revealBottomBarOf(context);
  }
  if (!controller.hasClients) return;
  if (controller.offset <= 0 && PullToRefresh.trigger(controller)) return;
  final position = controller.position;
  final plan = MotionTokens.scrollToTop(
    position.pixels,
    position.viewportDimension,
  );
  final duration = MotionTokens.resolve(context, plan.duration);
  final isDeepJump =
      position.viewportDimension > 0 &&
      position.pixels > position.viewportDimension * 2;
  if (duration == Duration.zero) {
    if (isDeepJump) _notifyDeepJump(controller);
    controller.jumpTo(0);
    return;
  }
  if (plan.start < position.pixels) {
    if (isDeepJump) _notifyDeepJump(controller);
    controller.jumpTo(plan.start);
  }
  controller.animateTo(0, duration: duration, curve: MotionTokens.spatialCurve);
}
