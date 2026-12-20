import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/haptics/app_haptics.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/theme/replica_theme.dart';
import '../../../app/theme/system_colors.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/theme_custom_color_sheet.dart';
import '../../../app/widgets/settings/theme_preview_cards.dart';
import '../../../app/widgets/smooth_wheel_scroll.dart';
import '../../../core/settings/appearance_providers.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/settings/theme_appearance_settings.dart';
import '../../../l10n/app_localizations.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';

Widget _segmentedGroup<T>({
  required Setting setting,
  required String title,
  String? footer,
  required T selected,
  required List<(T, String)> options,
  required ValueChanged<T> onSelected,
}) => SettingsGroup(
  setting: setting,
  title: Text(title),
  footer: footer == null ? null : Text(footer),
  children: [
    Padding(
      padding: ParfaitSpacing.allMd,
      child: ParfaitSegmented<T>(
        selected: selected,
        options: [
          for (final (value, label) in options)
            ParfaitSegmentOption(value: value, label: label),
        ],
        onSelected: onSelected,
      ),
    ),
  ],
);

class ThemeSettingsPage extends ConsumerWidget {
  const ThemeSettingsPage({super.key});

  Future<void> _openCustomColorPicker(
    BuildContext context,
    WidgetRef ref,
    ThemeAppearanceSettings appearance,
    bool pureBlackDarkMode,
  ) async {
    final initial = ParfaitPaletteSeeds.seedFor(
      appearance.accentPalette,
      customAccentArgb: appearance.customAccentArgb,
    );
    final result = await showCustomAccentColorSheet(
      context,
      initialColor: initial,
      colorStyle: appearance.colorStyle,
      pureBlackDarkMode: pureBlackDarkMode,
    );
    if (!context.mounted || result == null) return;
    AppHaptics.select();
    await persistSettings(
      context,
      () => ref.read(settingsProvider.notifier).patch((s) {
        final appearance = switch (result) {
          CustomAccentPicked(:final argb) => s.appearance.copyWith(
            accentPalette: AccentPalette.custom,
            customAccentArgb: argb,
          ),
          CustomAccentReset() => s.appearance.copyWith(
            accentPalette: AccentPalette.sakura,
          ),
        };
        return s.copyWith(followSystemColors: false, appearance: appearance);
      }),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsLoadedPage(
    titleKey: 'themeSettings',
    bodyBuilder: (context, ref, settings) {
      final l10n = context.l10n;
      final appearance = settings.appearance;
      final systemColors = settings.followSystemColors
          ? ref.watch(systemColorSchemesProvider).value
          : null;
      final lightAccent = replicaAccentFor(
        Brightness.light,
        systemAccent: systemColors?.light.primary,
        appearance: appearance,
      );
      final darkAccent = replicaAccentFor(
        Brightness.dark,
        systemAccent: systemColors?.dark.primary,
        pureBlack: settings.pureBlackDarkMode,
        appearance: appearance,
      );
      return SmoothWheelScroll(
        builder: (_, controller, physics) => SingleChildScrollView(
          controller: controller,
          physics: physics,
          padding: const EdgeInsets.only(
            top: ParfaitSpacing.sm,
            bottom: ParfaitSpacing.xl,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsGroup(
                children: [
                  ThemeStudioPhonePreview(
                    appearance: appearance,
                    themeCode: settings.themeCode,
                    pureBlackDarkMode: settings.pureBlackDarkMode,
                    floatingBottomBar: settings.floatingBottomBar,
                    systemAccentLight: systemColors?.light.primary,
                    systemAccentDark: systemColors?.dark.primary,
                  ),
                ],
              ),
              SettingsGroup(
                setting: Setting.themeMode,
                children: [
                  ThemeModePreviewPicker(
                    selectedThemeCode: settings.themeCode,
                    pureBlackDarkMode: settings.pureBlackDarkMode,
                    floatingBottomBar: settings.floatingBottomBar,
                    lightAccent: lightAccent,
                    darkAccent: darkAccent,
                    colorStyle: appearance.colorStyle,
                    glassMode: appearance.glassMode,
                    onSelected: persistSetting(
                      context,
                      ref,
                      (n, code) => n.selectTheme(code),
                    ),
                  ),
                ],
              ),
              SettingsGroup(
                setting: Setting.accentPalette,
                title: Text(l10n.themeAccentPalette),
                children: [
                  _buildAccentPalettePicker(
                    context,
                    selected: systemColors != null
                        ? null
                        : appearance.accentPalette,
                    customArgb: appearance.customAccentArgb,
                    onSelected: persistSettingUpdate(
                      context,
                      ref,
                      (s, palette) => s.copyWith(
                        followSystemColors: false,
                        appearance: s.appearance.copyWith(
                          accentPalette: palette,
                        ),
                      ),
                    ),
                    onPickCustom: () => unawaited(
                      _openCustomColorPicker(
                        context,
                        ref,
                        appearance,
                        settings.pureBlackDarkMode,
                      ),
                    ),
                  ),
                ],
              ),
              SettingsGroup(
                setting: Setting.colorStyle,
                title: Text(l10n.themeColorStyle),
                children: [
                  _buildColorStyleStrip(
                    context,
                    selected: appearance.colorStyle,
                    palette: appearance.accentPalette,
                    customAccentArgb: appearance.customAccentArgb,
                    pureBlack: settings.pureBlackDarkMode,
                    systemAccentSeed:
                        ParfaitTheme.of(context).brightness == Brightness.dark
                        ? systemColors?.dark.primary
                        : systemColors?.light.primary,
                    onSelected: persistSetting(
                      context,
                      ref,
                      (n, style) => n.setThemeColorStyle(style),
                    ),
                  ),
                ],
              ),
              _segmentedGroup<GlassMaterialMode>(
                setting: Setting.glassMaterial,
                title: l10n.themeGlassMaterial,
                footer: l10n.themeGlassMaterialHint,
                selected: appearance.glassMode,
                options: [
                  (GlassMaterialMode.none, l10n.themeGlassNone),
                  (GlassMaterialMode.standard, l10n.themeGlassStandard),
                ],
                onSelected: persistSetting(
                  context,
                  ref,
                  (n, mode) => n.setGlassMaterialMode(mode),
                ),
              ),
              _segmentedGroup<TabTransitionStyle>(
                setting: Setting.tabTransition,
                title: l10n.themeTabTransition,
                selected: appearance.tabTransition,
                options: [
                  (TabTransitionStyle.slide, l10n.themeTabTransitionSlide),
                  (TabTransitionStyle.fade, l10n.themeTabTransitionFade),
                  (TabTransitionStyle.none, l10n.themeTabTransitionNone),
                ],
                onSelected: persistSetting(
                  context,
                  ref,
                  (n, style) => n.setTabTransitionStyle(style),
                ),
              ),
              SettingsGroup(
                children: [
                  SettingsControl(
                    setting: Setting.pureBlackDarkMode,
                    subtitle: Text(l10n.pureBlackDarkModeHint),
                    value: settings.pureBlackDarkMode,
                    onChanged: persistSettingUpdate(
                      context,
                      ref,
                      (s, v) => s.copyWith(pureBlackDarkMode: v),
                    ),
                  ),
                  if (settingsPlatformCaps(context).supportsDynamicColor)
                    _FollowSystemColorsTile(
                      enabled: settings.followSystemColors,
                    ),
                  SettingsControl(
                    setting: Setting.floatingBottomBar,
                    subtitle: Text(l10n.floatingBottomBarHint),
                    value: settings.floatingBottomBar,
                    onChanged: persistSettingUpdate(
                      context,
                      ref,
                      (s, v) => s.copyWith(floatingBottomBar: v),
                    ),
                  ),
                  SettingsControl(
                    setting: Setting.autoHideFloatingChrome,
                    subtitle: Text(l10n.autoHideFloatingChromeHint),
                    value: settings.autoHideFloatingChrome,
                    onChanged: persistSettingUpdate(
                      context,
                      ref,
                      (s, v) => s.copyWith(autoHideFloatingChrome: v),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

Widget _buildColorStyleStrip(
  BuildContext context, {
  required ThemeColorStyle selected,
  required AccentPalette palette,
  required int? customAccentArgb,
  required bool pureBlack,
  Color? systemAccentSeed,
  required ValueChanged<ThemeColorStyle> onSelected,
}) {
  final l10n = context.l10n;
  final brightness = ParfaitTheme.of(context).brightness;
  final entries = <(ThemeColorStyle, String)>[
    (ThemeColorStyle.vivid, l10n.themeColorStyleVivid),
    (ThemeColorStyle.tinted, l10n.themeColorStyleTinted),
    (ThemeColorStyle.soft, l10n.themeColorStyleSoft),
    (ThemeColorStyle.monochrome, l10n.themeColorStyleMonochrome),
  ];
  return Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: ParfaitSpacing.sm,
      vertical: ParfaitSpacing.sm,
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (style, label) in entries)
          Expanded(
            child: MiniScreenThumb(
              label: label,
              selected: selected == style,
              onTap: () {
                if (selected != style) AppHaptics.select();
                onSelected(style);
              },
              preview: _colorStylePreview(
                ParfaitColorEngine.resolve(
                  brightness: brightness,
                  pureBlack: pureBlack,
                  accentPalette: palette,
                  customAccentArgb: customAccentArgb,
                  colorStyle: style,
                  systemAccentSeed: systemAccentSeed,
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

Widget _colorStylePreview(ParfaitColorTokens tokens) => ColoredBox(
  color: tokens.surfaces.pageGrouped,
  child: Padding(
    padding: const EdgeInsets.all(ParfaitSpacing.xs),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.surfaces.group,
            borderRadius: ParfaitShape.chip,
          ),
          child: const SizedBox(height: 11),
        ),
        Row(
          children: [
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.accentFill,
                  borderRadius: ParfaitShape.pill,
                ),
                child: const SizedBox(height: 8),
              ),
            ),
            const SizedBox(width: ParfaitSpacing.xs),
            DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.accentSoft,
                borderRadius: ParfaitShape.pill,
              ),
              child: const SizedBox(width: 14, height: 8),
            ),
          ],
        ),
      ],
    ),
  ),
);

String _paletteLabel(AppLocalizations l10n, AccentPalette palette) =>
    switch (palette) {
      AccentPalette.sakura => l10n.themePaletteSakura,
      AccentPalette.azure => l10n.themePaletteAzure,
      AccentPalette.amber => l10n.themePaletteAmber,
      AccentPalette.emerald => l10n.themePaletteEmerald,
      AccentPalette.iris => l10n.themePaletteIris,
      AccentPalette.monochrome => l10n.themePaletteMonochrome,
      AccentPalette.custom => l10n.themePaletteCustom,
    };

Widget _buildAccentPalettePicker(
  BuildContext context, {
  required AccentPalette? selected,
  required int? customArgb,
  required ValueChanged<AccentPalette> onSelected,
  required VoidCallback onPickCustom,
}) {
  final l10n = context.l10n;
  final isDark = ParfaitTheme.of(context).isDark;
  return Padding(
    padding: ParfaitSpacing.allMd,
    child: Wrap(
      spacing: ParfaitSpacing.sm,
      runSpacing: ParfaitSpacing.sm,
      children: [
        for (final palette in ParfaitPaletteSeeds.presets)
          _PaletteSwatch(
            seed: isDark && palette == AccentPalette.monochrome
                ? const Color(0xFFE4E7EC)
                : ParfaitPaletteSeeds.seedFor(palette),
            label: _paletteLabel(l10n, palette),
            selected: selected == palette,
            onTap: () {
              if (selected != palette) AppHaptics.select();
              onSelected(palette);
            },
          ),
        _PaletteSwatch(
          key: const ValueKey('theme-palette-custom-button'),
          seed: customArgb != null ? Color(0xFF000000 | customArgb) : null,
          label: l10n.themePaletteCustom,
          selected: selected == AccentPalette.custom,
          showPaletteIcon: true,
          onTap: onPickCustom,
        ),
      ],
    ),
  );
}

class _PaletteSwatch extends StatelessWidget {
  const _PaletteSwatch({
    super.key,
    required this.seed,
    required this.label,
    required this.selected,
    required this.onTap,
    this.showPaletteIcon = false,
  });

  final Color? seed;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool showPaletteIcon;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final fill = seed ?? colors.surfaces.inset;
    final iconColor = seed == null
        ? colors.textPrimary
        : ParfaitColorEngine.contrastRatio(const Color(0xFF14161A), fill) >=
              ParfaitColorEngine.contrastRatio(const Color(0xFFFFFFFF), fill)
        ? const Color(0xFF14161A)
        : const Color(0xFFFFFFFF);
    final icon = selected
        ? UiIcons.check
        : showPaletteIcon
        ? UiIcons.add
        : null;
    return ParfaitTappable(
      onTap: onTap,
      selected: selected,
      scaleOnPress: true,
      semanticLabel: label,
      minHitSize: const Size.square(ParfaitSpacing.touchMin),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.sm,
          vertical: ParfaitSpacing.xs + ParfaitSpacing.xxs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            DecoratedBox(
              decoration: ShapeDecoration(
                color: fill,
                shape: CircleBorder(
                  side: BorderSide(color: colors.divider, width: 0.75),
                ),
              ),
              child: SizedBox.square(
                dimension: 22,
                child: icon == null
                    ? null
                    : Center(child: Icon(icon, size: 13, color: iconColor)),
              ),
            ),
            const SizedBox(width: ParfaitSpacing.sm),
            Text(
              label,
              style: theme.typography.labelMedium.copyWith(
                color: colors.textPrimary,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FollowSystemColorsTile extends ConsumerWidget {
  const _FollowSystemColorsTile({required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final palette = ref.watch(systemColorSchemesProvider);
    final available = palette.hasValue && palette.value != null;
    final String? subtitle = switch (palette) {
      AsyncLoading() => null,
      _ when available => l10n.followSystemColorsHint,
      _ => l10n.followSystemColorsUnavailable,
    };
    return SettingsControl(
      setting: Setting.followSystemColors,
      subtitle: subtitle == null ? null : Text(subtitle),
      value: enabled,
      onChanged: available
          ? persistSettingUpdate(
              context,
              ref,
              (s, v) => s.copyWith(followSystemColors: v),
            )
          : null,
    );
  }
}
