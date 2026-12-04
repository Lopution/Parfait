import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/icons/ui_icons.dart';
import '../../../app/layout/content_widths.dart';
import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/theme/replica_theme.dart';
import '../../../app/theme/system_colors.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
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
    return Scaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: ContentWidths.settings,
        title: Text(l10n.themeSettings),
      ),
      body: settingsNarrowBody(
        ListView(
          padding: const EdgeInsets.only(
            top: FuncSpacing.sm,
            bottom: FuncSpacing.xl,
          ),
          children: [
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
                    () => ref.read(settingsProvider.notifier).selectTheme(code),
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
                  onSelected: (palette) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setAccentPalette(palette),
                  ),
                ),
              ],
            ),
            SettingsGroup(
              setting: Setting.colorStyle,
              title: Text(l10n.themeColorStyle),
              children: [
                Padding(
                  padding: ParfaitSpacing.allMd,
                  child: ParfaitSegmented<ThemeColorStyle>(
                    selected: appearance.colorStyle,
                    options: [
                      ParfaitSegmentOption(
                        value: ThemeColorStyle.vivid,
                        label: l10n.themeColorStyleVivid,
                      ),
                      ParfaitSegmentOption(
                        value: ThemeColorStyle.tinted,
                        label: l10n.themeColorStyleTinted,
                      ),
                      ParfaitSegmentOption(
                        value: ThemeColorStyle.soft,
                        label: l10n.themeColorStyleSoft,
                      ),
                      ParfaitSegmentOption(
                        value: ThemeColorStyle.monochrome,
                        label: l10n.themeColorStyleMonochrome,
                      ),
                    ],
                    onSelected: (style) => persistSettings(
                      context,
                      () => ref
                          .read(settingsProvider.notifier)
                          .setThemeColorStyle(style),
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
                  _FollowSystemColorsTile(enabled: settings.followSystemColors),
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
    );
  }
}

class _AccentPalettePicker extends StatelessWidget {
  const _AccentPalettePicker({
    required this.selected,
    required this.onSelected,
  });

  final AccentPalette selected;
  final ValueChanged<AccentPalette> onSelected;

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
        ],
      ),
    );
  }
}

class _PaletteSwatch extends StatelessWidget {
  const _PaletteSwatch({
    required this.seed,
    required this.label,
    required this.selected,
    required this.textColor,
    required this.ringColor,
    required this.hoverColor,
    required this.pressColor,
    required this.onTap,
  });

  final Color seed;
  final String label;
  final bool selected;
  final Color textColor;
  final Color ringColor;
  final Color hoverColor;
  final Color pressColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final checkColor = seed.computeLuminance() > 0.45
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
                        child: Icon(UiIcons.check, size: 13, color: checkColor),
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
