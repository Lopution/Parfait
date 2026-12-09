import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait_native/parfait_native.dart';

import 'helpers/leak_tracking.dart';
import 'helpers/test_preferences.dart';

/// Initializes native Rust storage/recommend bindings (`ParfaitNative.init()`)
/// and gives each test case empty in-memory preferences (`TEST-09`).
///
/// Under `FLUTTER_TEST`, `SqliteDatabase` opens private `:memory:` databases
/// synchronously by default (`TEST-07`), isolating every test file and case.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  ensureParfaitMaterialFallbackRegistered();
  enableLeakTracking();
  await ParfaitNative.init();
  setUp(installMemoryPreferences);
  await testMain();
}
