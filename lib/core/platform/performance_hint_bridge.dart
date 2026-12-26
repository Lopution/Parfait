import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'app_root_pipeline_owner.dart';
import 'platform_caps.dart';

const _ch = MethodChannel('parfait/performance_hint');
bool _on = false;

/// Forwards worst active-motion frame duration to Android ADPF.
void installPerformanceHintBridge() {
  if (_on || !PlatformCaps.current().isAndroid) return;
  _on = true;
  SchedulerBinding.instance.addTimingsCallback(_onTimings);
}

void _onTimings(List<FrameTiming> ts) {
  if (!AppRootPipelineOwner.isMotionActive) return;
  var d = Duration.zero;
  for (final t in ts) {
    if (t.buildDuration > d) d = t.buildDuration;
    if (t.rasterDuration > d) d = t.rasterDuration;
  }
  final ns = d.inMicroseconds * 1000;
  if (ns > 0) unawaited(_send(ns > 100000000 ? 100000000 : ns));
}

Future<void> _send(int ns) => _ch
    .invokeMethod<void>('reportActualWorkDuration', ns)
    .catchError(
      (Object _) {},
      test: (e) => e is MissingPluginException || e is PlatformException,
    );
