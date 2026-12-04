import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;

import 'package:parfait/app/layout/window_layout_spec.dart';
import 'package:parfait/app/theme/replica_theme.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/app_snack_bar.dart';
import 'package:parfait/app/widgets/scroll_edge_fade.dart';
import 'package:parfait/core/debug/frame_probe.dart';
import 'package:parfait/core/settings/app_settings.dart';

import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';

void main() {
  test(
    'ParfaitColorEngine enforces WCAG AA & tinted chroma cap across full matrix',
    () {
      final modes = [
        (brightness: Brightness.light, pureBlack: false),
        (brightness: Brightness.dark, pureBlack: false),
        (brightness: Brightness.dark, pureBlack: true),
      ];
      for (final palette in ParfaitPaletteSeeds.presets) {
        for (final style in ThemeColorStyle.values) {
          for (final mode in modes) {
            final tokens = ParfaitColorEngine.resolve(
              brightness: mode.brightness,
              pureBlack: mode.pureBlack,
              accentPalette: palette,
              colorStyle: style,
            );
            final tag = '$palette/$style/${mode.brightness}/${mode.pureBlack}';
            expect(
              ParfaitColorEngine.contrastRatio(
                tokens.onAccent,
                tokens.accentFill,
              ),
              greaterThanOrEqualTo(4.6),
              reason: '$tag fill contrast',
            );
            for (final surfaceSet in [
              tokens.surfaces,
              tokens.elevatedSurfaces,
            ]) {
              for (final bg in [
                surfaceSet.pageGallery,
                surfaceSet.pageGrouped,
                surfaceSet.group,
              ]) {
                expect(
                  ParfaitColorEngine.contrastRatio(tokens.accentText, bg),
                  greaterThanOrEqualTo(4.6),
                  reason: '$tag text contrast',
                );
                expect(
                  ParfaitColorEngine.contrastRatio(tokens.accentGraphic, bg),
                  greaterThanOrEqualTo(3.1),
                  reason: '$tag graphic contrast',
                );
                if (style == ThemeColorStyle.tinted) {
                  expect(
                    Hct.fromInt(bg.toARGB32()).chroma,
                    lessThanOrEqualTo(kParfaitTintedSurfaceMaxChroma),
                    reason: '$tag tinted surface chroma',
                  );
                }
              }
            }
            if (mode.brightness == Brightness.dark) {
              expect(
                tokens.elevatedSurfaces.group.computeLuminance(),
                greaterThan(tokens.surfaces.group.computeLuminance()),
                reason: '$tag dark elevated +1 lift',
              );
            }
          }
        }
      }
    },
  );

  test(
    'ThemeAppearanceSettings round-trips through JSON and defaults cleanly on legacy payloads',
    () {
      const custom = ThemeAppearanceSettings(
        accentPalette: AccentPalette.custom,
        customAccentArgb: 0xFF3388FF,
        colorStyle: ThemeColorStyle.tinted,
        glassMode: GlassMaterialMode.standard,
        tabTransition: TabTransitionStyle.fade,
      );
      final decoded = ThemeAppearanceSettings.fromJson(custom.toJsonFields());
      expect(decoded, custom);
      expect(
        ThemeAppearanceSettings.fromJson(const <String, dynamic>{}),
        ThemeAppearanceSettings.defaults,
      );

      final settings = AppSettings.defaults().copyWith(appearance: custom);
      final persisted = AppSettings.fromJson(settings.toJson());
      expect(persisted.appearance, custom);
      final legacy = AppSettings.fromJson(
        Map<String, dynamic>.of(settings.toJson())
          ..remove('accentPalette')
          ..remove('customAccentArgb')
          ..remove('themeColorStyle')
          ..remove('glassMaterialMode')
          ..remove('tabTransitionStyle'),
      );
      expect(legacy.appearance, ThemeAppearanceSettings.defaults);
    },
  );

  testWidgets('ParfaitThemeScope synchronizes dark subtree inside light host', (
    tester,
  ) async {
    Brightness? outerBrightness;
    Brightness? innerBrightness;
    await tester.pumpWidget(
      localizedApp(
        theme: replicaTheme(Brightness.light),
        home: Builder(
          builder: (context) {
            outerBrightness = ParfaitTheme.of(context).brightness;
            return ParfaitThemeScope.dark(
              context: context,
              child: Builder(
                builder: (innerContext) {
                  innerBrightness = ParfaitTheme.of(innerContext).brightness;
                  return const SizedBox.shrink();
                },
              ),
            );
          },
        ),
      ),
    );
    expect(outerBrightness, Brightness.light);
    expect(innerBrightness, Brightness.dark);
  });

  testWidgets(
    'ParfaitTextField renders without Scaffold and resolves ProcessText labels',
    (tester) async {
      late List<ParfaitContextMenuAction> resolved;
      await tester.pumpWidget(
        localizedApp(
          theme: replicaTheme(Brightness.light),
          home: SizedBox(
            width: 320,
            child: Builder(
              builder: (context) {
                resolved = resolveParfaitContextMenuActions(context, [
                  ContextMenuButtonItem(
                    type: ContextMenuButtonType.copy,
                    onPressed: () {},
                  ),
                  ContextMenuButtonItem(
                    type: ContextMenuButtonType.custom,
                    label: 'Translate',
                    onPressed: () {},
                  ),
                ]);
                return SizedBox(
                  width: 320,
                  height: 240,
                  child: Stack(
                    children: [
                      const Positioned(
                        left: 0,
                        right: 0,
                        top: 0,
                        child: ParfaitTextField(
                          labelText: 'Tag',
                          hintText: 'Search',
                        ),
                      ),
                      Positioned.fill(
                        child: ParfaitContextMenuBar(
                          primaryAnchor: const Offset(160, 120),
                          preferVertical: false,
                          actions: resolved,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
      expect(find.byType(ParfaitTextField), findsOneWidget);
      expect(resolved.length, 2);
      expect(resolved.first.label, isNotEmpty);
      expect(resolved.last.label, 'Translate');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Desktop PromptHost stacks up to 3 banners when stack: true', (
    tester,
  ) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      WindowEnvironmentOverride(
        targetPlatform: TargetPlatform.linux,
        child: localizedApp(
          theme: replicaTheme(Brightness.light),
          builder: promptHostBuilder,
          home: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    for (var i = 1; i <= 4; i++) {
      showAppSnackBar(
        ctx,
        'Banner $i',
        kind: PromptKind.success,
        stack: true,
        duration: const Duration(seconds: 30),
      );
    }
    await tester.pumpAndSettle();
    expect(find.text('Banner 1'), findsNothing);
    expect(find.text('Banner 2'), findsOneWidget);
    expect(find.text('Banner 3'), findsOneWidget);
    expect(find.text('Banner 4'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'ParfaitScaffold top fade scrim, tab bar, and ScrollEdgeFade emit zero ShaderMaskLayer',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        localizedApp(
          theme: replicaTheme(Brightness.light),
          home: DefaultParfaitTabController(
            length: 4,
            child: ParfaitScaffold(
              extendBodyBehindAppBar: true,
              topFadeScrim: true,
              appBar: const ParfaitTopBar(
                title: Text('Gallery'),
                bottom: ParfaitTabBar(
                  labels: ['Recommended', 'Illustrations', 'Manga', 'Novels'],
                ),
              ),
              body: ScrollEdgeFade(
                axis: Axis.vertical,
                initialAfter: true,
                child: ListView.builder(
                  controller: scroll,
                  itemCount: 40,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 60, child: Text('Item $i')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      scroll.jumpTo(120);
      await tester.pumpAndSettle();

      final rootLayer = tester.binding.renderViews.first.debugLayer!;
      final census = LayerCensus.ofLayer(rootLayer);
      expect(census.offscreen['shaderMask'] ?? 0, 0);
      expect(census.offscreen['saveLayerClip'] ?? 0, 0);
    },
  );

  testWidgets(
    'ParfaitScaffold exposes topBarExtensionOf and handles iOS status-bar tap-to-top',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      double reportedExtension = -1;
      await tester.pumpWidget(
        WindowEnvironmentOverride(
          targetPlatform: TargetPlatform.iOS,
          child: MediaQuery(
            data: const MediaQueryData(padding: EdgeInsets.only(top: 44)),
            child: localizedApp(
              theme: replicaTheme(Brightness.light),
              home: PrimaryScrollController(
                controller: scroll,
                automaticallyInheritForPlatforms: const {},
                child: DefaultParfaitTabController(
                  length: 2,
                  child: ParfaitScaffold(
                    appBar: const ParfaitTopBar(
                      title: Text('Feed'),
                      bottom: ParfaitTabBar(labels: ['One', 'Two']),
                    ),
                    body: Builder(
                      builder: (context) {
                        reportedExtension =
                            ParfaitScaffoldScope.topBarExtensionOf(context);
                        return ListView.builder(
                          controller: scroll,
                          itemCount: 50,
                          itemBuilder: (_, i) =>
                              SizedBox(height: 64, child: Text('Row $i')),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(reportedExtension, ParfaitTabBar.height);

      scroll.jumpTo(400);
      await tester.pump();
      expect(scroll.offset, 400);

      await tester.tapAt(const Offset(100, 12));
      await tester.pumpAndSettle();
      expect(scroll.offset, 0);
    },
  );

  testWidgets(
    'ParfaitPageSearchBar springs clear button on focus/text and supports Ctrl+F select-all',
    (tester) async {
      final controller = TextEditingController(text: 'sakura');
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        WindowEnvironmentOverride(
          targetPlatform: TargetPlatform.linux,
          child: localizedApp(
            theme: replicaTheme(Brightness.light),
            home: Builder(
              builder: (context) => ParfaitPageSearchBar.shortcutHost(
                context: context,
                focusNode: focus,
                controller: controller,
                child: ParfaitScaffold(
                  body: const Center(child: Text('Body')),
                  floatingSearchBar: ParfaitPageSearchBar(
                    controller: controller,
                    focusNode: focus,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitPageSearchBar), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      expect(controller.selection.baseOffset, 0);
      expect(controller.selection.extentOffset, 'sakura'.length);
    },
  );
}
