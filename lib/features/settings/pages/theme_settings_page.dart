import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/theme/replica_theme.dart';
import '../../../app/theme/system_colors.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/theme_preview_cards.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../l10n/context.dart';
import '../settings_helpers.dart';
import '../settings_catalog.dart';
import '../../../app/layout/content_widths.dart';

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
    final systemColors = settings.followSystemColors
        ? ref.watch(systemColorSchemesProvider).value
        : null;
    final lightAccent = replicaAccentFor(
      Brightness.light,
      systemColors: systemColors?.light,
    );
    final darkAccent = replicaAccentFor(
      Brightness.dark,
      systemColors: systemColors?.dark,
      pureBlack: settings.pureBlackDarkMode,
    );
    final paperSurface = settingsPageSurface(context);
    return Scaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: ContentWidths.settings,
        title: Text(context.l10n.themeSettings),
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
              children: [
                SettingsControl(
                  setting: Setting.pureBlackDarkMode,
                  subtitle: Text(context.l10n.pureBlackDarkModeHint),
                  value: settings.pureBlackDarkMode,
                  onChanged: (value) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setPureBlackDarkMode(value),
                  ),
                ),
                if (Theme.of(context).platform != TargetPlatform.iOS)
                  _FollowSystemColorsTile(enabled: settings.followSystemColors),
                SettingsControl(
                  setting: Setting.floatingBottomBar,
                  subtitle: Text(context.l10n.floatingBottomBarHint),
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

/// Only the platform palette's availability gates the switch: while it is
/// still being read the row stays disabled without a reason, and a platform
/// without one (Android below 12, desktops without an accent) says so.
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
