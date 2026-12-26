import 'package:flutter/rendering.dart' show PipelineOwner;
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/platform/app_root_pipeline_owner.dart';

/// Test binding installing [AppRootPipelineOwner] and draining idle semantic
/// push timers once a test ends with no active motion hold.
final class AppRootTestBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  PipelineOwner createRootPipelineOwner() => AppRootPipelineOwner();

  @override
  Future<void> runTest(
    Future<void> Function() testBody,
    VoidCallback invariantTester, {
    String description = '',
  }) => super.runTest(
    () async {
      await testBody();
      if (!AppRootPipelineOwner.isMotionActive) {
        await delayed(kSemanticsPushInterval * 2);
        await pump();
        await delayed(kSemanticsPushInterval * 2);
      }
    },
    invariantTester,
    description: description,
  );
}
