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
  if (duration == Duration.zero) {
    controller.jumpTo(0);
    return;
  }
  if (plan.start < position.pixels) {
    controller.jumpTo(plan.start);
  }
  controller.animateTo(0, duration: duration, curve: MotionTokens.spatialCurve);
}
