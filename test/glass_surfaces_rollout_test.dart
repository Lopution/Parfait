import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;

import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/offline_status_pill.dart';
import 'package:parfait/app/widgets/settings/theme_studio_preview.dart';
import 'package:parfait/core/actionqueue/action_bootstrap.dart';
import 'package:parfait/core/network/network_restore_signal.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/features/illust/detail/widgets/detail_action_bar.dart';
import 'package:parfait/features/settings/settings_page_scaffold.dart';

import 'helpers/detail_world.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';

Widget _glassHost({
  required Widget child,
  GlassMaterialMode mode = GlassMaterialMode.standard,
  Brightness brightness = Brightness.light,
  ProviderContainer? container,
}) => localizedApp(
  container: container,
  home: ParfaitTheme(
    data: ParfaitThemeData.resolve(brightness: brightness),
    child: GlassScope(
      mode: mode,
      child: LiquidGlassHost(child: Center(child: child)),
    ),
  ),
);

void main() {
  testWidgets(
    'DetailActionBar switches between live pill glass and opaque fallback',
    (tester) async {
      final (container, _, _) = await makeWorld();
      final entity = parseIllust(illustJson(42));
      final colors = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;

      await tester.pumpWidget(
        _glassHost(
          container: container,
          child: DetailActionBar(
            entity: entity,
            visibility: kAlwaysCompleteAnimation,
            onDownload: () {},
          ),
        ),
      );
      final glass = tester.widget<LiquidGlassSurface>(
        find.descendant(
          of: find.byType(DetailActionBar),
          matching: find.byType(LiquidGlassSurface),
        ),
      );
      expect(glass.modeOverride, isNull);
      expect(glass.style, LiquidGlassStyle.pill(colors));
      expect(glass.shadows, ParfaitElevation.none);
      expect(
        tester
            .widget<ElasticPress>(
              find.descendant(
                of: find.byType(DetailActionBar),
                matching: find.byType(ElasticPress),
              ),
            )
            .enabled,
        isTrue,
      );

      final g = await tester.startGesture(
        tester.getCenter(find.byType(DetailActionBar)),
        buttons: kPrimaryButton,
      );
      await tester.pump();
      expect(
        tester
            .widget<LiquidGlassSurface>(
              find.descendant(
                of: find.byType(DetailActionBar),
                matching: find.byType(LiquidGlassSurface),
              ),
            )
            .pressed,
        isTrue,
      );
      await g.up();
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        _glassHost(
          container: container,
          mode: GlassMaterialMode.none,
          child: DetailActionBar(
            entity: entity,
            visibility: kAlwaysCompleteAnimation,
            onDownload: () {},
          ),
        ),
      );
      expect(
        tester
            .widget<LiquidGlassSurface>(
              find.descendant(
                of: find.byType(DetailActionBar),
                matching: find.byType(LiquidGlassSurface),
              ),
            )
            .shadows,
        ParfaitElevation.floatingLight,
      );
    },
  );

  testWidgets(
    'ParfaitPageSearchBar uses pill glass and settings scrim hides in glass',
    (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final colors = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;

      await tester.pumpWidget(
        _glassHost(
          child: settingsBottomSearchScrimBody(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ParfaitPageSearchBar(controller: controller),
            ),
          ),
        ),
      );
      final pill = tester.widget<LiquidGlassSurface>(
        find.byType(LiquidGlassSurface),
      );
      expect(pill.style, LiquidGlassStyle.pill(colors));
      expect(pill.shadows, ParfaitElevation.none);
      expect(find.byType(ElasticPress), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).gradient != null,
        ),
        findsNothing,
      );

      await tester.pumpWidget(
        _glassHost(
          mode: GlassMaterialMode.none,
          child: settingsBottomSearchScrimBody(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ParfaitPageSearchBar(controller: controller),
            ),
          ),
        ),
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).gradient != null,
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'floating buttons use regular glass, ElasticPress, and LiquidGlassGroup',
    (tester) async {
      final colors = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;
      await tester.pumpWidget(
        _glassHost(
          child: ParfaitTonalButtonGroup(
            floating: true,
            children: [
              ParfaitButton.iconCircle(
                icon: const IconData(0xe000),
                tooltip: 'One',
                floating: true,
                onPressed: () {},
              ),
              ParfaitButton.iconCircle(
                icon: const IconData(0xe001),
                tooltip: 'Two',
                onPressed: () {},
              ),
            ],
          ),
        ),
      );
      expect(find.byType(LiquidGlassGroup), findsOneWidget);
      final glass = tester.widget<LiquidGlassSurface>(
        find.byType(LiquidGlassSurface).first,
      );
      expect(glass.style, LiquidGlassStyle.regular(colors));
      expect(glass.shadows, ParfaitElevation.none);
      final circleTappable = tester.widget<ParfaitTappable>(
        find.byType(ParfaitTappable).first,
      );
      expect(circleTappable.scaleOnPress, isFalse);

      await tester.pumpWidget(
        _glassHost(
          mode: GlassMaterialMode.none,
          child: ParfaitTonalButtonGroup(
            floating: true,
            children: [
              ParfaitButton.iconCircle(
                icon: const IconData(0xe000),
                tooltip: 'One',
                floating: true,
                onPressed: () {},
              ),
            ],
          ),
        ),
      );
      expect(find.byType(LiquidGlassGroup), findsNothing);
      expect(
        tester
            .widget<ParfaitTappable>(find.byType(ParfaitTappable).first)
            .scaleOnPress,
        isTrue,
      );
    },
  );

  testWidgets('OfflineStatusPill routes through banner LiquidGlassSurface', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        actionQueuePendingCountProvider.overrideWith((_) => Stream.value(2)),
      ],
    );
    addTearDown(container.dispose);
    container
        .read(networkRestoreSignalProvider.notifier)
        .observe(offlineNetworkIdentity);
    final colors = ParfaitThemeData.resolve(
      brightness: Brightness.light,
    ).colors;

    await tester.pumpWidget(
      _glassHost(
        container: container,
        child: const OfflineStatusPill(currentBranch: 0),
      ),
    );
    await tester.pumpAndSettle();
    final surface = tester.widget<LiquidGlassSurface>(
      find.descendant(
        of: find.byType(OfflineStatusPill),
        matching: find.byType(LiquidGlassSurface),
      ),
    );
    expect(surface.style, LiquidGlassStyle.banner(colors));
  });

  testWidgets('ParfaitMenu uses menu glass, rim, hold, and LiquidGlassFade', (
    tester,
  ) async {
    final colors = ParfaitThemeData.resolve(
      brightness: Brightness.light,
    ).colors;
    await tester.pumpWidget(
      _glassHost(
        child: Builder(
          builder: (context) => ParfaitButton.primary(
            onPressed: () => showParfaitMenu<String>(
              context: context,
              anchorRect: const Rect.fromLTWH(20, 20, 40, 40),
              items: const [
                ParfaitMenuItem(value: 'a', label: 'Alpha'),
                ParfaitMenuItem(value: 'b', label: 'Beta'),
              ],
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(LiquidGlassFade), findsOneWidget);
    final card = tester.widget<LiquidGlassSurface>(
      find.byType(LiquidGlassSurface),
    );
    expect(card.style, LiquidGlassStyle.menu(colors));
    expect(card.rim, LiquidGlassRim.menu(colors));
    expect(card.shadows, glassMenuShadows(colors));
    expect(card.steadyFrost, isTrue);
    expect(card.hold, isNotNull);
    await tester.pumpAndSettle();
  });

  testWidgets(
    'ParfaitDialog glass route uses alert glass, LiquidGlassVeil, LiquidGlassFade, and suppresses button scaleOnPress',
    (tester) async {
      await tester.pumpWidget(
        _glassHost(
          brightness: Brightness.dark,
          child: Builder(
            builder: (context) => ParfaitButton.primary(
              onPressed: () => showAppDialog<void>(
                context: context,
                builder: (_) => ParfaitDialog(
                  title: const Text('Glass'),
                  actions: [
                    ParfaitButton.primary(
                      onPressed: () {},
                      child: const Text('Confirm'),
                    ),
                  ],
                ),
              ),
              child: const Text('Launch'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Launch'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(LiquidGlassFade), findsOneWidget);
      final veil = tester.widget<LiquidGlassVeil>(find.byType(LiquidGlassVeil));
      expect(veil.color.value?.a, greaterThan(0));
      final dialogElastic = find.descendant(
        of: find.byType(ParfaitDialog),
        matching: find.byType(ElasticPress),
      );
      expect(dialogElastic, findsOneWidget);
      final confirmTappable = tester.widget<ParfaitTappable>(
        find.descendant(
          of: find.widgetWithText(ParfaitButton, 'Confirm'),
          matching: find.byType(ParfaitTappable),
        ),
      );
      expect(confirmTappable.scaleOnPress, isFalse);
      await tester.pumpAndSettle();
      expect(veil.color.value?.a, closeTo(0.48, 0.01));
    },
  );

  testWidgets(
    'ParfaitSwitch lifts thumb into LensGlass and disposes timer cleanly',
    (tester) async {
      var value = false;
      await tester.pumpWidget(
        _glassHost(
          child: StatefulBuilder(
            builder: (_, setState) => ParfaitSwitch(
              value: value,
              onChanged: (next) => setState(() => value = next),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(ParfaitSwitch));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(LensGlass), findsOneWidget);
      expect(
        tester.widget<LensGlass>(find.byType(LensGlass)).lift,
        greaterThan(0),
      );
      // Dispose mid-hold to ensure timer is cancelled with no leak/assertion.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(MotionTokens.chrome);

      await tester.pumpWidget(
        _glassHost(
          mode: GlassMaterialMode.none,
          child: ParfaitSwitch(value: false, onChanged: (_) {}),
        ),
      );
      expect(find.byType(LensGlass), findsNothing);
    },
  );

  testWidgets(
    'ThemeStudioPhonePreview renders FlClash glass presets and HCT dock platter',
    (tester) async {
      final lightTheme = ParfaitThemeData.resolve(brightness: Brightness.light);
      const appearance = ThemeAppearanceSettings(
        glassMode: GlassMaterialMode.standard,
      );
      await tester.pumpWidget(
        _glassHost(
          child: ThemeStudioPhonePreview(
            appearance: appearance,
            themeCode: AppSettings.lightTheme,
            pureBlackDarkMode: false,
            floatingBottomBar: true,
          ),
        ),
      );
      final surfaces = tester
          .widgetList<LiquidGlassSurface>(find.byType(LiquidGlassSurface))
          .toList();
      expect(
        surfaces.any(
          (s) => s.style == LiquidGlassStyle.pill(lightTheme.colors),
        ),
        isTrue,
      );
      expect(
        surfaces.any(
          (s) => s.style == LiquidGlassStyle.regular(lightTheme.colors),
        ),
        isTrue,
      );
      final selectedTab = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byKey(const ValueKey('theme-studio-preview-tab-0')),
          matching: find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).color != null,
          ),
        ),
      );
      final color = (selectedTab.decoration as BoxDecoration).color!;
      final hct = Hct.fromInt(color.toARGB32());
      expect(color.a, closeTo(0.85, 0.01));
      expect(hct.chroma, lessThanOrEqualTo(18.5));
      expect(hct.tone, closeTo(90.0, 1.5));

      await tester.tap(
        find.byKey(const ValueKey('theme-studio-preview-tab-1')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(LiquidGlassFade), findsWidgets);
      await tester.pumpAndSettle();
    },
  );
}
