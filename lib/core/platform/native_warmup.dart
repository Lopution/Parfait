import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../profile/web_profile_session.dart';
import 'app_root_pipeline_owner.dart';

/// One native first-use cost to pay ahead of time.
typedef WarmupStep = Future<void> Function();

/// Steps whose first call blocks the Android main thread — which is also the
/// UI thread — for tens of milliseconds, and otherwise land inside the first
/// artwork detail push:
/// - `flutter/processtext`: every SelectableText/EditableText mount queries
///   the PROCESS_TEXT activities; the engine resolves them and loads their
///   labels on the first call (~50 ms on device, ~0.2 ms afterwards).
/// - `parfait/webprofile` readSession: the first CookieManager access loads
///   the WebView provider (~67 ms). The detail page reads the cookie to fetch
///   multi-page dimensions.
List<WarmupStep> androidChannelWarmupSteps() => [
  () => DefaultProcessTextService().queryTextActions(),
  () => const MethodChannelWebProfileSession().readSessionCookie(),
];

/// Runs [steps] one by one after the app has drawn no frame for [quietFor] —
/// or after [maxWait] once active touch/scroll motion has ended so looping
/// skeleton shimmers cannot starve warmup while active scrolling is never
/// interrupted by a main-thread channel stall.
Future<void> warmUpWhenQuiet(
  List<WarmupStep> steps, {
  SchedulerBinding? binding,
  Duration quietFor = const Duration(milliseconds: 300),
  Duration poll = const Duration(milliseconds: 100),
  Duration maxWait = const Duration(milliseconds: 1200),
}) async {
  final scheduler = binding ?? SchedulerBinding.instance;
  for (final step in steps) {
    await _untilQuiet(scheduler, quietFor, poll, maxWait);
    await step();
  }
}

Future<void> _untilQuiet(
  SchedulerBinding binding,
  Duration quietFor,
  Duration poll,
  Duration maxWait,
) async {
  var lastFrame = binding.currentSystemFrameTimeStamp;
  var quiet = Duration.zero;
  var waited = Duration.zero;
  final hardCap = maxWait * 3;
  var elapsed = Duration.zero;
  while (quiet < quietFor &&
      elapsed < hardCap &&
      (waited < maxWait || AppRootPipelineOwner.isMotionActive)) {
    await Future<void>.delayed(poll);
    elapsed += poll;
    if (AppRootPipelineOwner.isMotionActive) {
      quiet = Duration.zero;
      continue;
    }
    waited += poll;
    final frame = binding.currentSystemFrameTimeStamp;
    if (binding.hasScheduledFrame || frame != lastFrame) {
      lastFrame = frame;
      quiet = Duration.zero;
    } else {
      quiet += poll;
    }
  }
}
