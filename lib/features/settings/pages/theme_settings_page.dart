import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/icons/ui_icons.dart';
import '../../../app/layout/content_widths.dart';
import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/theme/replica_theme.dart';
import '../../../app/theme/system_colors.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/theme_custom_color_sheet.dart';
import '../../../app/widgets/settings/theme_preview_cards.dart';
import '../../../core/settings/appearance_providers.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/settings/theme_appearance_settings.dart';
import '../../../l10n/app_localizations.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';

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
    switch (result) {
      case CustomAccentPicked(:final argb):
        await persistSettings(context, () async {
          final notifier = ref.read(settingsProvider.notifier);
          if (ref.read(settingsProvider).value?.followSystemColors ?? false) {
            await notifier.setFollowSystemColors(false);
          }
          await notifier.setCustomAccentArgb(argb);
        });
      case CustomAccentReset():
        await persistSettings(context, () async {
          final notifier = ref.read(settingsProvider.notifier);
          if (ref.read(settingsProvider).value?.followSystemColors ?? false) {
            await notifier.setFollowSystemColors(false);
          }
          await notifier.setAccentPalette(AccentPalette.sakura);
        });
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(settingsProvider);
    final settings = state.value;
    if (settings == null) {
      return settingsUnavailable(
        context,
        ref,
        state,
        titleKey: 'themeSettings',
      );
    }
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
    final paperSurface = settingsPageSurface(context);
    return ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: ContentWidths.settings,
        title: Text(l10n.themeSettings),
      ),
      body: settingsNarrowBody(
        SingleChildScrollView(
          padding: const EdgeInsets.only(
            top: FuncSpacing.sm,
            bottom: FuncSpacing.xl,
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
                    onSelected: (code) => persistSettings(
                      context,
                      () =>
                          ref.read(settingsProvider.notifier).selectTheme(code),
                    ),
                  ),
                ],
              ),
              SettingsGroup(
                setting: Setting.accentPalette,
                title: Text(l10n.themeAccentPalette),
                children: [
                  _AccentPalettePicker(
                    selected: appearance.accentPalette,
                    customArgb: appearance.customAccentArgb,
                    onSelected: (palette) => persistSettings(context, () async {
                      final notifier = ref.read(settingsProvider.notifier);
                      if (settings.followSystemColors) {
                        await notifier.setFollowSystemColors(false);
                      }
                      await notifier.setAccentPalette(palette);
                    }),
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
                  _ColorStyleThumbStrip(
                    selected: appearance.colorStyle,
                    palette: appearance.accentPalette,
                    customAccentArgb: appearance.customAccentArgb,
                    pureBlack: settings.pureBlackDarkMode,
                    systemAccentSeed:
                        ParfaitTheme.of(context).brightness == Brightness.dark
                        ? systemColors?.dark.primary
                        : systemColors?.light.primary,
                    onSelected: (style) => persistSettings(
                      context,
                      () => ref
                          .read(settingsProvider.notifier)
                          .setThemeColorStyle(style),
                    ),
                  ),
                ],
              ),
              SettingsGroup(
                setting: Setting.glassMaterial,
                title: Text(l10n.themeGlassMaterial),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      ParfaitSpacing.md,
                      ParfaitSpacing.md,
                      ParfaitSpacing.md,
                      ParfaitSpacing.xs,
                    ),
                    child: ParfaitSegmented<GlassMaterialMode>(
                      selected: appearance.glassMode,
                      options: [
                        ParfaitSegmentOption(
                          value: GlassMaterialMode.none,
                          label: l10n.themeGlassNone,
                        ),
                        ParfaitSegmentOption(
                          value: GlassMaterialMode.standard,
                          label: l10n.themeGlassStandard,
                        ),
                        ParfaitSegmentOption(
                          value: GlassMaterialMode.ultra,
                          label: l10n.themeGlassUltra,
                        ),
                      ],
                      onSelected: (mode) => persistSettings(
                        context,
                        () => ref
                            .read(settingsProvider.notifier)
                            .setGlassMaterialMode(mode),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      ParfaitSpacing.md,
                      ParfaitSpacing.xs,
                      ParfaitSpacing.md,
                      ParfaitSpacing.md,
                    ),
                    child: Text(
                      l10n.themeGlassMaterialHint,
                      style: ParfaitTheme.of(context).typography.bodySmall,
                    ),
                  ),
                ],
              ),
              SettingsGroup(
                setting: Setting.tabTransition,
                title: Text(l10n.themeTabTransition),
                children: [
                  Padding(
                    padding: ParfaitSpacing.allMd,
                    child: ParfaitSegmented<TabTransitionStyle>(
                      selected: appearance.tabTransition,
                      options: [
                        ParfaitSegmentOption(
                          value: TabTransitionStyle.slide,
                          label: l10n.themeTabTransitionSlide,
                        ),
                        ParfaitSegmentOption(
                          value: TabTransitionStyle.fade,
                          label: l10n.themeTabTransitionFade,
                        ),
                        ParfaitSegmentOption(
                          value: TabTransitionStyle.none,
                          label: l10n.themeTabTransitionNone,
                        ),
                      ],
                      onSelected: (style) => persistSettings(
                        context,
                        () => ref
                            .read(settingsProvider.notifier)
                            .setTabTransitionStyle(style),
                      ),
                    ),
                  ),
                ],
              ),
              SettingsGroup(
                children: [
                  SettingsControl(
                    setting: Setting.pureBlackDarkMode,
                    subtitle: Text(l10n.pureBlackDarkModeHint),
                    value: settings.pureBlackDarkMode,
                    onChanged: (value) => persistSettings(
                      context,
                      () => ref
                          .read(settingsProvider.notifier)
                          .setPureBlackDarkMode(value),
                    ),
                  ),
                  if (ParfaitTheme.platformOf(context) != TargetPlatform.iOS)
                    _FollowSystemColorsTile(
                      enabled: settings.followSystemColors,
                    ),
                  SettingsControl(
                    setting: Setting.floatingBottomBar,
                    subtitle: Text(l10n.floatingBottomBarHint),
                    value: settings.floatingBottomBar,
                    onChanged: (value) => persistSettings(
                      context,
                      () => ref
                          .read(settingsProvider.notifier)
                          .setFloatingBottomBar(value),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ColorStyleThumbStrip extends StatelessWidget {
  const _ColorStyleThumbStrip({
    required this.selected,
    required this.palette,
    required this.customAccentArgb,
    required this.pureBlack,
    this.systemAccentSeed,
    required this.onSelected,
  });

  final ThemeColorStyle selected;
  final AccentPalette palette;
  final int? customAccentArgb;
  final bool pureBlack;
  final Color? systemAccentSeed;
  final ValueChanged<ThemeColorStyle> onSelected;

  @override
  Widget build(BuildContext context) {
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
                onTap: () => onSelected(style),
                preview: _ColorStylePreviewBox(
                  tokens: ParfaitColorEngine.resolve(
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
}

class _ColorStylePreviewBox extends StatelessWidget {
  const _ColorStylePreviewBox({required this.tokens});

  final ParfaitColorTokens tokens;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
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
  }
}

class _AccentPalettePicker extends StatelessWidget {
  const _AccentPalettePicker({
    required this.selected,
    required this.customArgb,
    required this.onSelected,
    required this.onPickCustom,
  });

  final AccentPalette selected;
  final int? customArgb;
  final ValueChanged<AccentPalette> onSelected;
  final VoidCallback onPickCustom;

  static String _labelFor(AppLocalizations l10n, AccentPalette palette) =>
      switch (palette) {
        AccentPalette.sakura => l10n.themePaletteSakura,
        AccentPalette.azure => l10n.themePaletteAzure,
        AccentPalette.amber => l10n.themePaletteAmber,
        AccentPalette.emerald => l10n.themePaletteEmerald,
        AccentPalette.iris => l10n.themePaletteIris,
        AccentPalette.monochrome => l10n.themePaletteMonochrome,
        AccentPalette.custom => l10n.themePaletteCustom,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final customSeed = customArgb != null
        ? Color(0xFF000000 | customArgb!)
        : ParfaitPaletteSeeds.sakura;

    return Padding(
      padding: ParfaitSpacing.allMd,
      child: Wrap(
        spacing: ParfaitSpacing.sm,
        runSpacing: ParfaitSpacing.sm,
        children: [
          for (final palette in ParfaitPaletteSeeds.presets)
            _PaletteSwatch(
              seed: ParfaitPaletteSeeds.seedFor(palette),
              label: _labelFor(l10n, palette),
              selected: selected == palette,
              textColor: colors.textPrimary,
              ringColor: colors.focusRing,
              hoverColor: colors.hoverOverlay,
              pressColor: colors.pressOverlay,
              onTap: () => onSelected(palette),
            ),
          _PaletteSwatch(
            key: const ValueKey('theme-palette-custom-button'),
            seed: customSeed,
            label: l10n.themePaletteCustom,
            selected: selected == AccentPalette.custom,
            showPaletteIcon: true,
            textColor: colors.textPrimary,
            ringColor: colors.focusRing,
            hoverColor: colors.hoverOverlay,
            pressColor: colors.pressOverlay,
            onTap: onPickCustom,
          ),
        ],
      ),
    );
  }
}

class _PaletteSwatch extends StatelessWidget {
  const _PaletteSwatch({
    super.key,
    required this.seed,
    required this.label,
    required this.selected,
    required this.textColor,
    required this.ringColor,
    required this.hoverColor,
    required this.pressColor,
    required this.onTap,
    this.showPaletteIcon = false,
  });

  final Color seed;
  final String label;
  final bool selected;
  final Color textColor;
  final Color ringColor;
  final Color hoverColor;
  final Color pressColor;
  final VoidCallback onTap;
  final bool showPaletteIcon;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final iconColor = seed.computeLuminance() > 0.45
        ? const Color(0xFF14161A)
        : const Color(0xFFFFFFFF);
    return ParfaitTappable(
      onTap: onTap,
      selected: selected,
      scaleOnPress: true,
      semanticLabel: label,
      borderRadius: ParfaitShape.control,
      hoverColor: hoverColor,
      highlightColor: pressColor,
      focusRingColor: ringColor,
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
                color: seed,
                shape: const CircleBorder(),
              ),
              child: SizedBox.square(
                dimension: 22,
                child: selected
                    ? Center(
                        child: Icon(UiIcons.check, size: 13, color: iconColor),
                      )
                    : showPaletteIcon
                    ? Center(
                        child: Icon(UiIcons.add, size: 13, color: iconColor),
                      )
                    : null,
              ),
            ),
            const SizedBox(width: ParfaitSpacing.sm),
            Text(
              label,
              style: theme.typography.labelMedium.copyWith(
                color: textColor,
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
          ? (value) => persistSettings(
              context,
              () => ref
                  .read(settingsProvider.notifier)
                  .setFollowSystemColors(value),
            )
          : null,
    );
  }
}
