import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// Minimal [GoRouter] for single-feature widget tests, disposed when the test
/// ends. Keeps tests decoupled from `lib/app/navigation/routes.dart` (which
/// compiles all 150 feature files).
GoRouter stubGoRouter(
  String initialLocation, {
  required List<RouteBase> routes,
}) {
  final router = GoRouter(initialLocation: initialLocation, routes: routes);
  addTearDown(router.dispose);
  return router;
}

/// Destination stub for routes asserted by URI/navigation only.
GoRoute stubRoute(String path, [List<RouteBase> routes = const []]) => GoRoute(
  path: path,
  builder: (_, _) => const SizedBox.shrink(),
  routes: routes,
);
