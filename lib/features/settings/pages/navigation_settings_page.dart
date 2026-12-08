import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/widgets/app_menu_button.dart';
import '../../../app/widgets/func_bottom_nav.dart';
import '../../../app/widgets/ranking_category_sheet.dart';
import '../../../app/widgets/settings/settings_choice_tile.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_menu_tile.dart';
import '../../../app/widgets/settings/settings_tile.dart';
import '../../../core/navigation/home_destination.dart';
import '../../../core/ranking/ranking_catalog.dart';
import '../../../core/ranking/ranking_category.dart';
import '../../../core/settings/app_settings.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';

/// Where the app's navigation is arranged: the bottom bar and the page the
/// app opens on, then the ranking categories, each row opening that
/// ranking's category editor.
class NavigationSettingsPage extends ConsumerWidget {
  const NavigationSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsLoadedPage(
    titleKey: 'navigationSettings',
    childrenBuilder: (context, ref, settings) => [
      // Desktop only: phones and Android tablets get their own shell.
      if (Setting.interfaceForm.available || Setting.closeToTray.available)
        SettingsGroup(
          children: [
            if (Setting.interfaceForm.available)
              _InterfaceFormTile(form: settings.interfaceForm),
            if (Setting.closeToTray.available)
              _CloseToTrayTile(closeToTray: settings.closeToTray),
          ],
        ),
      SettingsGroup(
        title: Text(context.l10n.navigationBottomBar),
        children: const [_BottomBarTile()],
      ),
      _StartPageGroup(startPage: settings.homeStartPage),
      SettingsGroup(
        title: Text(context.l10n.navigationRanking),
        children: [
          _CategoriesTile(
            setting: Setting.illustRankingCategories,
            catalog: illustRankingCatalog,
          ),
          _CategoriesTile(
            setting: Setting.novelRankingCategories,
            catalog: novelRankingCatalog,
          ),
        ],
      ),
    ],
  );
}

class _CategoriesTile<M extends RankingCategory> extends ConsumerWidget {
  const _CategoriesTile({required this.setting, required this.catalog});

  final Setting setting;
  final RankingCatalog<M> catalog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final arrangement = ref.watch(catalog.arrangementProvider);
    return SettingsTile(
      setting: setting,
      subtitle: Text(
        context.l10n.shownOfTotal(
          arrangement.shown.length,
          arrangement.shown.length + arrangement.hidden.length,
        ),
      ),
      onTap: () =>
          unawaited(showRankingCategorySheet(context, catalog: catalog)),
    );
  }
}

/// The shell a desktop shows: its own (a PC) or the touch large-screen
/// one. Takes effect at once; the open pages stay (NAV-21).
class _InterfaceFormTile extends ConsumerWidget {
  const _InterfaceFormTile({required this.form});

  final InterfaceForm form;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return SettingsMenuTile<InterfaceForm>(
      setting: Setting.interfaceForm,
      value: form,
      options: [
        for (final (value, label) in [
          (InterfaceForm.auto, l10n.interfaceFormAuto),
          (InterfaceForm.touch, l10n.interfaceFormTouch),
          (InterfaceForm.pc, l10n.interfaceFormPc),
        ])
          AppMenuEntry<InterfaceForm>(value: value, label: label),
      ],
      onChanged: persistSettingUpdate(
        context,
        ref,
        (s, v) => s.copyWith(interfaceForm: v),
      ),
    );
  }
}

class _CloseToTrayTile extends ConsumerWidget {
  const _CloseToTrayTile({required this.closeToTray});

  final bool closeToTray;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsControl(
      setting: Setting.closeToTray,
      subtitle: Text(context.l10n.closeToTrayHint),
      value: closeToTray,
      onChanged: persistSettingUpdate(
        context,
        ref,
        (s, v) => s.copyWith(closeToTray: v),
      ),
    );
  }
}

class _BottomBarTile extends ConsumerWidget {
  const _BottomBarTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final arrangement = ref.watch(homeArrangementProvider);
    return SettingsTile(
      setting: SettingsPageRef.bottomBar,
      subtitle: Text(
        context.l10n.shownOfTotal(
          arrangement.shown.length,
          HomeDestination.values.length,
        ),
      ),
      onTap: () => openSettingsPage(context, SettingsPageRef.bottomBar.path),
    );
  }
}

/// The page the app opens on: the first on the bar, the one used last, or
/// one of those on the bar.
class _StartPageGroup extends ConsumerWidget {
  const _StartPageGroup({required this.startPage});

  /// As saved; one taken off the bar shows as the first on the bar.
  final String? startPage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final arrangement = ref.watch(homeArrangementProvider);
    final effective = effectiveHomeStartPage(arrangement, startPage);
    Widget choice(String? value, String title, {String? subtitle}) =>
        SettingsChoiceTile(
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
          selected: effective == value,
          onTap: persistSettingTap(
            context,
            ref,
            (s) => s.copyWith(homeStartPage: value),
          ),
        );
    return SettingsGroup(
      setting: Setting.homeStartPage,
      title: Text(l10n.homeStartPage),
      children: [
        choice(
          null,
          l10n.homeStartFirstVisible,
          subtitle: homeDestinationLabel(context, arrangement.shown.first),
        ),
        choice(homeStartLastUsed, l10n.homeStartLastUsed),
        for (final destination in arrangement.shown)
          choice(destination.name, homeDestinationLabel(context, destination)),
      ],
    );
  }
}
