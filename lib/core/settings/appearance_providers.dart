import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_settings.dart';
import 'settings_controller.dart';

/// Fine-grained appearance providers isolated from [settings_controller.dart]
/// so toggling glass mode or tab transitions never rebuilds unrelated subtrees.
final appearanceSettingsProvider = Provider<ThemeAppearanceSettings>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.appearance ?? ThemeAppearanceSettings.defaults,
    ),
  );
});

final glassMaterialModeProvider = Provider<GlassMaterialMode>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.appearance.glassMode ?? GlassMaterialMode.none,
    ),
  );
});

final tabTransitionStyleProvider = Provider<TabTransitionStyle>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.appearance.tabTransition ?? TabTransitionStyle.slide,
    ),
  );
});

extension AppearanceSettingsMutations on SettingsController {
  Future<void> setAccentPalette(AccentPalette palette) =>
      updateAppearance((current) => current.copyWith(accentPalette: palette));

  Future<void> setCustomAccentArgb(int? argb) => updateAppearance(
    (current) => current.copyWith(
      accentPalette: argb != null
          ? AccentPalette.custom
          : current.accentPalette,
      customAccentArgb: argb,
    ),
  );

  Future<void> setThemeColorStyle(ThemeColorStyle style) =>
      updateAppearance((current) => current.copyWith(colorStyle: style));

  Future<void> setGlassMaterialMode(GlassMaterialMode mode) =>
      updateAppearance((current) => current.copyWith(glassMode: mode));

  Future<void> setTabTransitionStyle(TabTransitionStyle style) =>
      updateAppearance((current) => current.copyWith(tabTransition: style));
}
