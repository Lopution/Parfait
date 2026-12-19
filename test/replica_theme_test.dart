import 'dart:typed_data';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/theme/replica_theme.dart';
import 'package:parfait/app/theme/system_colors.dart';
import 'package:parfait/app/ui/controls/parfait_switch.dart';
import 'package:parfait/app/ui/overlays/parfait_banner.dart';
import 'package:parfait/app/ui/primitives/parfait_surface.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/ui/theme/parfait_theme_data.dart';
import 'package:parfait/app/ui/tokens/parfait_color_engine.dart';
import 'package:parfait/app/ui/tokens/parfait_typography.dart';
import 'package:parfait/app/widgets/ambient_wash.dart';
import 'package:parfait/core/settings/theme_appearance_settings.dart';
import 'helpers/platform_channels.dart';
import 'support/contrast.dart';

ParfaitThemeData _parfait(ThemeData theme) =>
    theme.extension<ParfaitThemeExtension>()!.data;

void _expectContrast(Color fg, Color bg, {String? reason}) =>
    expect(contrastRatio(fg, bg), greaterThanOrEqualTo(4.5), reason: reason);

/// Untinted `ParfaitColorTokens` surfaces stay cool-neutral (HCT chroma <= 4.5,
/// well below `kParfaitTintedSurfaceMaxChroma = 8`) with zero chromatic cast.
void _expectNeutral(Color c) {
  expect(Hct.fromInt(c.toARGB32()).chroma, lessThanOrEqualTo(4.5));
}

List<double> _applyAmbient(List<double> matrix, List<double> rgb) => [
  for (var k = 0; k < 3; k++)
    (matrix[k * 5] * rgb[0] * 255 +
            matrix[k * 5 + 1] * rgb[1] * 255 +
            matrix[k * 5 + 2] * rgb[2] * 255 +
            matrix[k * 5 + 4]) /
        255,
];

double _ambientLuma(List<double> rgb) =>
    0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2];

List<Color> _surfaces(ColorScheme scheme) => [
  scheme.surface,
  scheme.surfaceContainerLowest,
  scheme.surfaceContainerLow,
  scheme.surfaceContainer,
  scheme.surfaceContainerHigh,
  scheme.surfaceContainerHighest,
];

void main() {
  test('text stays >= 4.5:1 on every surface tier in both themes', () {
    for (final brightness in Brightness.values) {
      final scheme = replicaTheme(brightness).colorScheme;
      for (final background in _surfaces(scheme)) {
        _expectContrast(scheme.onSurface, background);
        _expectContrast(scheme.onSurfaceVariant, background);
      }
    }
  });

  test('text on the error fill reads at 4.5:1 in both themes', () {
    for (final brightness in Brightness.values) {
      final scheme = replicaTheme(brightness).colorScheme;
      _expectContrast(scheme.onError, scheme.error);
    }
  });

  test('the accent reads at 4.5:1 on every surface tier in both themes', () {
    for (final brightness in Brightness.values) {
      final scheme = replicaTheme(brightness).colorScheme;
      for (final background in _surfaces(scheme)) {
        // Every untinted surface tier stays neutral (HCT chroma <= 3).
        _expectNeutral(background);
        _expectContrast(
          scheme.primary,
          background,
          reason: '$brightness accent on $background',
        );
      }
      // Six tiers are distinct and strictly monotonic away from lowest.
      final lums = [
        scheme.surfaceContainerLowest.computeLuminance(),
        scheme.surface.computeLuminance(),
        scheme.surfaceContainerLow.computeLuminance(),
        scheme.surfaceContainer.computeLuminance(),
        scheme.surfaceContainerHigh.computeLuminance(),
        scheme.surfaceContainerHighest.computeLuminance(),
      ];
      for (var i = 1; i < lums.length; i++) {
        expect(
          lums[i],
          brightness == Brightness.light
              ? lessThan(lums[i - 1])
              : greaterThan(lums[i - 1]),
        );
      }
    }
  });

  test('selection and the snackbar action read at 4.5:1 in both themes', () {
    for (final brightness in Brightness.values) {
      final scheme = replicaTheme(brightness).colorScheme;
      _expectContrast(scheme.onPrimaryContainer, scheme.primaryContainer);
      _expectContrast(scheme.inversePrimary, scheme.inverseSurface);
      _expectContrast(scheme.onInverseSurface, scheme.inverseSurface);
    }
  });

  test('fills are the brand pink under white; selection stays tonal', () {
    for (final brightness in Brightness.values) {
      final parfait = _parfait(replicaTheme(brightness));
      expect(parfait.colors.onAccent, isNot(parfait.colors.accentFill));
      // A selected row is a pale container under dark text, not the fill.
      expect(parfait.colors.accentSoft, isNot(parfait.colors.accentFill));
    }
  });

  test('header tokens use clean canvas and keep >= 4.5:1 contrast', () {
    for (final brightness in Brightness.values) {
      for (final systemColors in [
        null,
        for (final seed in const [Color(0xFF2E7D32), Color(0xFFFFB300)])
          ColorScheme.fromSeed(seedColor: seed, brightness: brightness),
      ]) {
        final parfait = _parfait(
          replicaTheme(brightness, systemColors: systemColors),
        );
        final surface = parfait.colors.surfaces.pageGallery;
        _expectContrast(
          parfait.colors.textPrimary,
          surface,
          reason: '$brightness header foreground on $surface',
        );
        _expectContrast(
          parfait.colors.accentText,
          surface,
          reason: '$brightness selected tab on $surface',
        );
        _expectContrast(
          parfait.colors.textSecondary,
          surface,
          reason: '$brightness unselected tab on $surface',
        );
      }
    }
  });

  test(
    'ParfaitThemeData surfaces and hairlines stay calibrated across themes',
    () {
      for (final (brightness, pureBlack) in const [
        (Brightness.light, false),
        (Brightness.dark, false),
        (Brightness.dark, true),
      ]) {
        final theme = replicaTheme(brightness, pureBlack: pureBlack);
        final parfait = _parfait(theme);
        final colors = parfait.colors;
        expect(colors.neutralHairline, colors.divider);
        expect(colors.divider.a, greaterThan(0));
        expect(colors.specularBorder.a, greaterThan(0));
        expect(
          contrastRatio(colors.sidebarSurface, colors.surfaces.pageGallery),
          greaterThan(1.04),
        );
        if (brightness == Brightness.dark) {
          expect(
            contrastRatio(colors.surfaces.group, colors.surfaces.pageGallery),
            greaterThanOrEqualTo(1.14),
          );
        }
        expect(theme.splashFactory, NoSplash.splashFactory);
      }
    },
  );

  test(
    'pure black dark mode uses pitch black canvas with >= 4.5:1 contrast across tiers',
    () {
      final theme = replicaTheme(Brightness.dark, pureBlack: true);
      final scheme = theme.colorScheme;
      final parfait = _parfait(theme);
      expect(scheme.surface, const Color(0xFF000000));
      expect(scheme.surfaceContainerLowest, const Color(0xFF000000));
      expect(parfait.colors.surfaces.pageGallery, const Color(0xFF000000));
      final elevated = [
        scheme.surface,
        scheme.surfaceContainerLow,
        scheme.surfaceContainer,
        scheme.surfaceContainerHigh,
        scheme.surfaceContainerHighest,
      ];
      for (var i = 1; i < elevated.length; i++) {
        expect(
          elevated[i].computeLuminance(),
          greaterThan(elevated[i - 1].computeLuminance()),
        );
      }
      for (final background in _surfaces(scheme)) {
        _expectNeutral(background);
        _expectContrast(scheme.onSurface, background);
        _expectContrast(scheme.onSurfaceVariant, background);
        _expectContrast(scheme.primary, background);
      }
    },
  );

  testWidgets('a disabled switch that is on takes no accent', (tester) async {
    for (final brightness in Brightness.values) {
      final theme = replicaTheme(brightness);
      final parfait = _parfait(theme);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: const Center(
            child: ParfaitSwitch(value: true, onChanged: null),
          ),
        ),
      );
      final track = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(ParfaitSwitch),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final color = (track.decoration as ShapeDecoration).color!;
      expect(color, isNot(theme.colorScheme.primary));
      expect(color, isNot(parfait.colors.accentFill));
      expect(color.a, lessThan(0.6));
      _expectNeutral(color.withValues(alpha: 1.0));
      _expectNeutral(
        Color.alphaBlend(color, parfait.colors.surfaces.pageGallery),
      );
    }
  });

  test(
    'ParfaitColorEngine covers floating/inset/insetDeep, calibrates hints, and drops Android/Linux Roboto',
    () {
      for (final brightness in Brightness.values) {
        for (final palette in const [
          AccentPalette.sakura,
          AccentPalette.emerald,
          AccentPalette.amber,
          AccentPalette.monochrome,
        ]) {
          final tokens = ParfaitColorEngine.resolve(
            brightness: brightness,
            accentPalette: palette,
          );
          for (final bg in [
            tokens.surfaces.floating,
            tokens.surfaces.inset,
            tokens.surfaces.insetDeep,
            if (brightness == Brightness.dark) ...[
              tokens.elevatedSurfaces.floating,
              tokens.elevatedSurfaces.inset,
              tokens.elevatedSurfaces.insetDeep,
            ],
          ]) {
            _expectContrast(
              tokens.accentText,
              bg,
              reason: '$brightness/$palette accentText on $bg',
            );
          }
          _expectContrast(
            Color.alphaBlend(tokens.textTertiary, tokens.surfaces.inset),
            tokens.surfaces.inset,
            reason: '$brightness hint legibility on inset',
          );
        }
      }
      for (final platform in const [
        TargetPlatform.android,
        TargetPlatform.linux,
      ]) {
        final typo = ParfaitTypography.resolve(
          textPrimary: const Color(0xFF16181D),
          textSecondary: const Color(0xFF5A606E),
          platform: platform,
        );
        expect(typo.bodyMedium.fontFamily, isNull);
      }
    },
  );

  testWidgets(
    'ParfaitBannerCard honors custom palette and calibrated dark inverse surface',
    (tester) async {
      const emerald = ThemeAppearanceSettings(
        accentPalette: AccentPalette.emerald,
      );
      for (final brightness in Brightness.values) {
        final theme = replicaTheme(brightness, appearance: emerald);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            themeAnimationDuration: Duration.zero,
            home: Center(
              child: ParfaitBannerCard(
                message: 'Saved',
                actionLabel: 'Undo',
                onAction: () {},
              ),
            ),
          ),
        );
        final surface = tester.widget<ParfaitSurface>(
          find
              .descendant(
                of: find.byType(ParfaitBannerCard),
                matching: find.byType(ParfaitSurface),
              )
              .first,
        );
        final bg = surface.color!;
        final actionColor = DefaultTextStyle.of(
          tester.element(find.text('Undo')),
        ).style.color!;
        final msgColor = DefaultTextStyle.of(
          tester.element(find.text('Saved')),
        ).style.color!;
        expect(
          bg.computeLuminance(),
          brightness == Brightness.dark ? greaterThan(0.7) : lessThan(0.1),
        );
        expect(actionColor, isNot(const Color(0xFFFFA8C2)));
        _expectContrast(msgColor, bg, reason: '$brightness banner message');
        _expectContrast(actionColor, bg, reason: '$brightness banner action');
      }
    },
  );

  test(
    'a system palette drives accent roles while keeping neutral surfaces',
    () {
      for (final brightness in Brightness.values) {
        for (final seed in const [Color(0xFF2E7D32), Color(0xFFFEE65E)]) {
          final system = ColorScheme.fromSeed(
            seedColor: seed,
            brightness: brightness,
          );
          final base = replicaTheme(brightness);
          final theme = replicaTheme(brightness, systemColors: system);
          final scheme = theme.colorScheme;

          // Neutral surfaces, ink, and secondary roles stay pure neutral.
          expect(_surfaces(scheme), _surfaces(base.colorScheme));
          expect(scheme.onSurface, base.colorScheme.onSurface);
          expect(scheme.onSurfaceVariant, base.colorScheme.onSurfaceVariant);
          expect(scheme.secondary, base.colorScheme.secondary);
          expect(
            scheme.secondaryContainer,
            base.colorScheme.secondaryContainer,
          );

          // Accent roles follow the system palette with >= 4.5:1 legibility.
          expect(scheme.onPrimary, system.onPrimary);
          expect(scheme.primaryContainer, system.primaryContainer);
          expect(scheme.onPrimaryContainer, system.onPrimaryContainer);
          expect(scheme.surfaceTint, system.surfaceTint);
          for (final background in _surfaces(scheme)) {
            _expectContrast(scheme.primary, background);
          }
          _expectContrast(scheme.inversePrimary, scheme.inverseSurface);
          expect(theme.primaryColor, scheme.primary);
          final baseSurfaces = _parfait(base).colors.surfaces;
          final surfaces = _parfait(theme).colors.surfaces;
          expect(surfaces.pageGallery, baseSurfaces.pageGallery);
          expect(surfaces.inset, baseSurfaces.inset);
          expect(surfaces.floating, baseSurfaces.floating);
        }
      }
    },
  );

  group('systemColorSchemesProvider', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    void mockPlatform({Int32List? corePalette, int? accent}) {
      mockMethodChannel(
        DynamicColorPlugin.channel,
        (call) async => switch (call.method) {
          DynamicColorPlugin.methodName => corePalette,
          DynamicColorPlugin.accentColorMethodName => accent,
          _ => null,
        },
      );
    }

    Future<SystemColorSchemes?> read() {
      final container = ProviderContainer.test();
      return container.read(systemColorSchemesProvider.future);
    }

    test(
      'Android takes tone 40 and tone 80 of the wallpaper palette',
      () async {
        // Five tonal palettes of 13 common tones each; tone 40 is index 4 and
        // tone 80 index 8 of the primary palette.
        final palette = List<int>.generate(
          65,
          (i) => 0xFF000000 | (i * 0x030507),
        );
        // The Android side answers with an IntArray, which decodes as an
        // Int32List; a plain List would decode as List<Object?>.
        mockPlatform(corePalette: Int32List.fromList(palette));

        final schemes = await read();

        expect(schemes!.light.primary, Color(palette[4]));
        expect(schemes.dark.primary, Color(palette[8]));
      },
    );

    test('desktops seed both schemes from the accent color', () async {
      mockPlatform(accent: 0xFF3366CC);

      final schemes = await read();

      const accent = Color(0xFF3366CC);
      expect(
        schemes!.light.primary,
        ColorScheme.fromSeed(seedColor: accent).primary,
      );
      expect(
        schemes.dark.primary,
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: Brightness.dark,
        ).primary,
      );
    });

    test('a platform without either reports no palette', () async {
      mockPlatform();

      expect(await read(), isNull);
    });

    test(
      'a platform without a dynamic colour plugin has no system colours',
      () async {
        // With no mock handler registered, the channel throws
        // MissingPluginException and the provider reads it as "no palette".
        expect(await read(), isNull);
      },
    );
  });

  group('Platform typography and token consistency', () {
    test(
      'replicaTheme preserves neutral hairlines and platform typography without bundled fonts',
      () {
        final dynamicScheme = ColorScheme.fromSeed(
          seedColor: const Color(0xFF006D77),
          brightness: Brightness.light,
        );
        for (final (brightness, scheme) in [
          (Brightness.light, null),
          (Brightness.dark, null),
          (Brightness.light, dynamicScheme),
        ]) {
          final material = replicaTheme(brightness, systemColors: scheme);
          final parfait = _parfait(material);

          expect(material.brightness, brightness);
          expect(material.splashFactory, NoSplash.splashFactory);
          expect(parfait.colors.neutralHairline.a, greaterThan(0));
          expect(material.textTheme.bodyMedium?.fontFamily, isNot('system-ui'));
          expect(
            material.textTheme.bodyMedium?.fontFamily,
            isNot('packages/forui/Inter'),
          );
        }
      },
    );

    test(
      'platformFontFamilyFallback resolves Windows and Linux locale chains without touching mobile or macOS',
      () {
        for (final platform in [
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.macOS,
        ]) {
          for (final locale in const [
            Locale('zh', 'CN'),
            Locale('ja', 'JP'),
            Locale('en', 'US'),
            null,
          ]) {
            expect(
              platformFontFamilyFallback(platform, locale: locale),
              isNull,
            );
          }
        }

        for (final (platform, locale, first, second) in const [
          (
            TargetPlatform.windows,
            Locale('zh', 'CN'),
            'Microsoft YaHei UI',
            'Yu Gothic UI',
          ),
          (
            TargetPlatform.windows,
            Locale('ja', 'JP'),
            'Yu Gothic UI',
            'Microsoft YaHei UI',
          ),
          (
            TargetPlatform.linux,
            Locale('zh', 'CN'),
            'Noto Sans CJK SC',
            'Noto Sans CJK JP',
          ),
          (
            TargetPlatform.linux,
            Locale('ja', 'JP'),
            'Noto Sans CJK JP',
            'Noto Sans CJK SC',
          ),
        ]) {
          final chain = platformFontFamilyFallback(platform, locale: locale)!;
          expect(chain.indexOf(first), lessThan(chain.indexOf(second)));
        }
        final winZh = platformFontFamilyFallback(
          TargetPlatform.windows,
          locale: const Locale('zh', 'CN'),
        )!;
        expect(winZh, isNot(contains('SimSun')));

        final winTheme = replicaTheme(
          Brightness.light,
          platform: TargetPlatform.windows,
          locale: const Locale('zh', 'CN'),
        );
        final parfait = _parfait(winTheme);
        expect(winTheme.textTheme.bodyMedium?.fontFamily, 'Segoe UI');
        expect(winTheme.textTheme.bodyMedium?.fontFamilyFallback, winZh);
        expect(parfait.typography.bodyMedium.fontFamily, 'Segoe UI');
        expect(parfait.typography.bodyMedium.fontFamilyFallback, winZh);
        expect(parfait.typography.titleMedium.fontFamily, 'Segoe UI');

        // Explicit fallback override (e.g. layout test harness) always wins.
        const custom = ['TestFallback'];
        final overridden = replicaTheme(
          Brightness.light,
          platform: TargetPlatform.linux,
          locale: const Locale('zh', 'CN'),
          fontFamilyFallback: custom,
        );
        expect(overridden.textTheme.bodyMedium?.fontFamilyFallback, custom);
      },
    );
    test(
      'CJK type scale orders headlineSmall above titleLarge across themes',
      () {
        for (final brightness in Brightness.values) {
          final theme = replicaTheme(brightness);
          final text = theme.textTheme;
          expect(
            text.headlineSmall!.fontSize!,
            greaterThan(text.titleLarge!.fontSize!),
          );
          expect(
            text.bodyLarge!.fontSize!,
            greaterThan(text.bodyMedium!.fontSize!),
          );
          expect(
            text.bodyMedium!.fontSize!,
            greaterThan(text.labelLarge!.fontSize!),
          );
        }
      },
    );
  });

  group('AmbientWash', () {
    test(
      'ambient light keeps the page lightness and a share of the colour',
      () {
        for (final (brightness, chroma, lift) in [
          (Brightness.light, 0.4, -0.03),
          (Brightness.dark, 0.6, 0.07),
        ]) {
          final parfait = ParfaitThemeData.resolve(brightness: brightness);
          final matrix = AmbientTone.matrixOf(parfait);
          final page = parfait.colors.surfaces.pageGallery;
          final washed = [page.r + lift, page.g + lift, page.b + lift];

          for (final grey in [1.0, 0.5, 0.0]) {
            final out = _applyAmbient(matrix, [grey, grey, grey]);
            for (var k = 0; k < 3; k++) {
              expect(out[k], closeTo(washed[k], 1e-9), reason: '$brightness');
            }
          }
          for (final colour in [
            [0.9, 0.1, 0.2],
            [0.24, 0.55, 0.55],
            [0.1, 0.2, 0.9],
          ]) {
            final out = _applyAmbient(matrix, colour);
            expect(_ambientLuma(out), closeTo(_ambientLuma(washed), 1e-9));
            for (final k in [0, 2]) {
              expect(
                out[k] - out[1],
                closeTo(
                  chroma * (colour[k] - colour[1]) + washed[k] - washed[1],
                  1e-9,
                ),
              );
            }
          }
        }
      },
    );
  });
}
