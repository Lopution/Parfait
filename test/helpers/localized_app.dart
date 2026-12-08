import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/ui/ui.dart' show ParfaitButton;
import 'package:parfait/l10n/app_localizations.dart';
import 'package:parfait/l10n/app_localizations_delegates.dart';

/// Shared tap + settle shortcuts for widget tests importing [localizedApp].
extension WidgetTesterTapX on WidgetTester {
  Future<void> tapAndSettle(Finder finder) async {
    await tap(finder);
    await pumpAndSettle();
  }

  Future<void> tapText(String text) => tapAndSettle(find.text(text));

  Future<void> tapButton(String label) =>
      tapAndSettle(find.widgetWithText(ParfaitButton, label));
}

/// The locale widget tests render in unless they test another.
const zhCN = Locale('zh', 'CN');

/// A [MaterialApp] with the app's localizations, in [locale]: under
/// [container], or under a [ProviderScope] with [overrides], when given.
/// [body] stands for a [home] that is a [Scaffold] with that body.
Widget localizedApp({
  ProviderContainer? container,
  List<Override>? overrides,
  Widget? home,
  Widget? body,
  Locale? locale = zhCN,
  TransitionBuilder? builder,
  ThemeData? theme,
  GlobalKey<NavigatorState>? navigatorKey,
  ScrollBehavior? scrollBehavior,
}) {
  assert(home == null || body == null, 'a home or a body, not both');
  ensureParfaitMaterialFallbackRegistered();
  return _scoped(
    container,
    overrides,
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      builder: builder,
      theme: theme,
      navigatorKey: navigatorKey,
      scrollBehavior: scrollBehavior,
      home: body == null ? home : Scaffold(body: body),
    ),
  );
}

/// [localizedApp] over [router].
Widget localizedRouterApp(
  RouterConfig<Object> router, {
  ProviderContainer? container,
  List<Override>? overrides,
  Locale? locale = zhCN,
  TransitionBuilder? builder,
  ThemeData? theme,
  ScrollBehavior? scrollBehavior,
}) {
  ensureParfaitMaterialFallbackRegistered();
  return _scoped(
    container,
    overrides,
    MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      builder: builder,
      theme: theme,
      scrollBehavior: scrollBehavior,
      routerConfig: router,
    ),
  );
}

Widget _scoped(
  ProviderContainer? container,
  List<Override>? overrides,
  Widget app,
) {
  assert(container == null || overrides == null, 'one scope, not two');
  if (container != null) {
    return UncontrolledProviderScope(
      // A scope registers with its container once, at mount: a new
      // container needs a new scope, or its disposals fall back to timers.
      key: ObjectKey(container),
      container: container,
      child: app,
    );
  }
  if (overrides != null) return ProviderScope(overrides: overrides, child: app);
  return app;
}
