import 'package:flutter/foundation.dart';

import '../../app/navigation/route_facade.dart';
import '../../app/widgets/settings/settings_anchor.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/lookup.dart';
import 'settings_helpers.dart' show languageItems;

/// The settings pages the search can open. Each one's row on its parent
/// page (the settings index for the top level) is anchored at it and
/// takes its title from it, so the row and the page cannot disagree.
enum SettingsPageRef implements SettingsEntry {
  account(settingsAccountPath, 'accountManagement'),
  theme('/settings/theme', 'themeSettings'),
  language('/settings/language', 'languageSettings'),
  translate('/settings/translate', 'translateSettings'),
  motion('/settings/motion', 'motionSettings'),
  browse('/settings/browse', 'browseSettings'),
  recommendation(
    settingsRecommendationPath,
    'recommendationProfileSettings',
    parent: SettingsPageRef.browse,
  ),
  navigation('/settings/navigation', 'navigationSettings'),
  bottomBar(
    '/settings/navigation/bottom-bar',
    'bottomBarItems',
    parent: SettingsPageRef.navigation,
    searchAliases: ['底栏', 'bottom bar', 'ボトムバー', 'нижняя панель'],
  ),
  muted('/settings/muted', 'mutedItemsSettings'),
  network('/settings/network', 'networkSettings'),
  networkProbe(
    '/settings/network/probe',
    'networkProbeTitle',
    parent: SettingsPageRef.network,
  ),
  networkAdvanced(
    '/settings/network/advanced',
    'networkAdvanced',
    parent: SettingsPageRef.network,
  ),
  download('/settings/download', 'downloadSettings'),
  downloadDestination(
    '/settings/download/destination',
    'saveLocation',
    parent: SettingsPageRef.download,
  ),
  novelExportDestination(
    '/settings/download/novel-destination',
    'novelExportLocation',
    parent: SettingsPageRef.download,
  ),
  backup('/settings/backup', 'backupSettings'),
  about('/settings/about', 'aboutSettings'),

  /// A diagnostics page behind the developer unlock: anchored like the
  /// others but never offered by the search.
  frameProbe('/settings/frame-probe', 'frameProbeTitle', indexed: false);

  const SettingsPageRef(
    this.path,
    this.titleKey, {
    this.parent,
    this.indexed = true,
    this.searchAliases = const [],
  });

  final String path;
  final String titleKey;

  /// The page its row is on; null for the settings index.
  final SettingsPageRef? parent;
  final bool indexed;
  final List<String> searchAliases;

  @override
  String get id => 'page.$name';

  bool get available =>
      this != novelExportDestination ||
      defaultTargetPlatform != TargetPlatform.iOS;

  @override
  String title(AppLocalizations l10n) => l10nLookup(l10n, titleKey);
}

/// Every setting the search can find, with the page it lives on. The
/// settings rows take their entry as `setting:` and their title from it;
/// this enum is the whole index, so a new setting is added here and
/// nowhere else.
///
/// A choice group lists its options, and a block whose rows only exist in
/// some states (a credential row under its provider, the server settings
/// once they load) is anchored as a group whose [extraKeys] name those
/// rows.
enum Setting implements SettingsEntry {
  accountTransferExport(SettingsPageRef.account, 'accountTransferExportTitle'),
  serverDisplay(
    SettingsPageRef.account,
    'serverDisplaySettings',
    extraKeys: ['serverShowAi', 'serverRestrictedMode'],
  ),
  themeMode(
    SettingsPageRef.theme,
    null,
    optionKeys: ['system', 'light', 'dark'],
  ),
  accentPalette(
    SettingsPageRef.theme,
    'themeAccentPalette',
    optionKeys: [
      'themePaletteSakura',
      'themePaletteAzure',
      'themePaletteAmber',
      'themePaletteEmerald',
      'themePaletteIris',
      'themePaletteMonochrome',
    ],
  ),
  colorStyle(
    SettingsPageRef.theme,
    'themeColorStyle',
    optionKeys: [
      'themeColorStyleVivid',
      'themeColorStyleTinted',
      'themeColorStyleSoft',
      'themeColorStyleMonochrome',
    ],
  ),
  glassMaterial(
    SettingsPageRef.theme,
    'themeGlassMaterial',
    optionKeys: ['themeGlassNone', 'themeGlassStandard', 'themeGlassUltra'],
  ),
  tabTransition(
    SettingsPageRef.theme,
    'themeTabTransition',
    optionKeys: [
      'themeTabTransitionSlide',
      'themeTabTransitionFade',
      'themeTabTransitionNone',
    ],
  ),
  followSystemColors(SettingsPageRef.theme, 'followSystemColors'),
  pureBlackDarkMode(SettingsPageRef.theme, 'pureBlackDarkMode'),
  floatingBottomBar(SettingsPageRef.theme, 'floatingBottomBar'),
  appLanguage(SettingsPageRef.language, null),
  translationProvider(
    SettingsPageRef.translate,
    null,
    optionKeys: [
      'translateDisabled',
      'translateBaidu',
      'translateLlm',
      'translateIndex',
      'translateGoogle',
    ],
    extraKeys: ['translateBaiduCredential', 'translateLlmCredential'],
  ),
  indexTranslateModel(
    SettingsPageRef.translate,
    'translateIndexModel',
    optionKeys: [
      'translateIndexModel2B',
      'translateIndexModel9B',
      'translateIndexModel35B',
    ],
  ),
  indexTranslateThinking(SettingsPageRef.translate, 'translateIndexThinking'),
  animationSpeed(
    SettingsPageRef.motion,
    'animationSpeed',
    optionKeys: [
      'animationSpeedFast',
      'animationSpeedNormal',
      'animationSpeedSlow',
    ],
  ),
  reduceMotion(SettingsPageRef.motion, 'reduceMotion'),
  pressFeedback(SettingsPageRef.motion, 'pressFeedback'),
  hapticStrength(
    SettingsPageRef.motion,
    'hapticStrength',
    optionKeys: [
      'hapticStrengthOff',
      'hapticStrengthLight',
      'hapticStrengthStandard',
      'hapticStrengthStrong',
    ],
  ),
  blockR18(SettingsPageRef.browse, 'blockR18'),
  blockAI(SettingsPageRef.browse, 'blockAI'),
  hideMuted(SettingsPageRef.browse, 'hideMuted'),
  feedDensity(
    SettingsPageRef.browse,
    'feedDensity',
    optionKeys: [
      'feedDensityCompact',
      'feedDensityStandard',
      'feedDensityComfortable',
    ],
  ),
  desktopDetailMode(
    SettingsPageRef.browse,
    'desktopDetailMode',
    optionKeys: ['desktopDetailModeModal', 'desktopDetailModeInspector'],
  ),
  previewQuality(
    SettingsPageRef.browse,
    'previewQuality',
    optionKeys: ['qualityMedium', 'qualityLarge'],
  ),
  detailQuality(
    SettingsPageRef.browse,
    'detailQuality',
    optionKeys: ['qualityLarge', 'qualityOriginal'],
  ),
  viewQuality(
    SettingsPageRef.browse,
    'viewQuality',
    optionKeys: ['qualityLarge', 'qualityOriginal'],
  ),
  novelImageQuality(
    SettingsPageRef.browse,
    'novelImageQuality',
    optionKeys: ['qualityLarge', 'qualityOriginal'],
  ),
  defaultBookmarkRestrict(
    SettingsPageRef.browse,
    'bookmarkDefaultRestrict',
    optionKeys: ['restrictPublic', 'restrictPrivate'],
  ),
  bookmarkAttachWorkTags(SettingsPageRef.browse, 'bookmarkAttachWorkTags'),
  recommendationMode(
    SettingsPageRef.recommendation,
    'recommendationMode',
    optionKeys: [
      'recommendationModeOfficial',
      'recommendationModePersonalized',
    ],
  ),
  recommendationExploration(
    SettingsPageRef.recommendation,
    'recommendationExploration',
    optionKeys: [
      'recommendationExplorationFocused',
      'recommendationExplorationBalanced',
      'recommendationExplorationExplore',
    ],
  ),
  recommendationProfileTags(
    SettingsPageRef.recommendation,
    'recommendationProfileTagsSection',
  ),
  recommendationProfileAuthors(
    SettingsPageRef.recommendation,
    'recommendationProfileAuthorsSection',
  ),
  recommendationProfileDislikes(
    SettingsPageRef.recommendation,
    'recommendationProfileDislikesSection',
  ),
  recommendationRebuildProfile(
    SettingsPageRef.recommendation,
    'recommendationRebuildProfile',
  ),
  recommendationClearData(
    SettingsPageRef.recommendation,
    'recommendationClearData',
  ),
  interfaceForm(
    SettingsPageRef.navigation,
    'interfaceForm',
    optionKeys: ['interfaceFormAuto', 'interfaceFormTouch', 'interfaceFormPc'],
  ),
  closeToTray(SettingsPageRef.navigation, 'closeToTray'),
  homeStartPage(
    SettingsPageRef.navigation,
    'homeStartPage',
    optionKeys: [
      'homeStartFirstVisible',
      'homeStartLastUsed',
      'homeRecommended',
      'homeRanking',
      'newTitle',
      'searchTitle',
      'homeMe',
    ],
  ),
  illustRankingCategories(
    SettingsPageRef.navigation,
    'illustRankingCategories',
  ),
  novelRankingCategories(SettingsPageRef.navigation, 'novelRankingCategories'),
  mutedTags(SettingsPageRef.muted, 'mutedTagsSection'),
  mutedUsers(SettingsPageRef.muted, 'mutedUsersSection'),
  mutedWorks(SettingsPageRef.muted, 'mutedWorksSection'),
  networkMode(
    SettingsPageRef.network,
    'networkModeListTitle',
    optionKeys: [
      'networkModeAutomatic',
      'networkModeCompatPrefer',
      'networkModeDirectOnly',
    ],
  ),
  imageSource(
    SettingsPageRef.network,
    'imageSource',
    optionKeys: [
      'imageSourceAuto',
      'imageSourceNormal',
      'imageSourcePixivCat',
      'imageSourcePixivRe',
      'imageSourcePixivNl',
      'imageSourceCustom',
    ],
  ),
  networkThirdParty(SettingsPageRef.network, 'networkThirdParty'),
  networkEffectiveRoutes(SettingsPageRef.network, 'networkEffectiveRoutes'),
  dohEnabled(SettingsPageRef.networkAdvanced, 'networkDoh'),
  dohEndpoints(SettingsPageRef.networkAdvanced, 'networkDohEndpoints'),
  echFrontHost(SettingsPageRef.networkAdvanced, 'networkEchFrontHost'),
  networkAdvancedReset(SettingsPageRef.networkAdvanced, 'networkAdvancedReset'),
  maxDownloadCount(SettingsPageRef.download, 'maxDownloadCount'),
  downloadCaption(SettingsPageRef.download, 'downloadCaption'),
  downloadSubfolderMode(
    SettingsPageRef.download,
    'downloadSubfolderMode',
    optionKeys: [
      'downloadSubfolderNone',
      'downloadSubfolderByArtist',
      'downloadSubfolderByArtistAndSeries',
    ],
  ),
  downloadMultiPageSubfolder(
    SettingsPageRef.download,
    'downloadMultiPageSubfolder',
  ),
  downloadPadPageNumbers(SettingsPageRef.download, 'downloadPadPageNumbers'),
  namingPreset(
    SettingsPageRef.download,
    'namingPreset',
    optionKeys: [
      'namingPresetId',
      'namingPresetArtistTitleId',
      'namingPresetTitleId',
      'namingPresetCustom',
    ],
    extraKeys: ['namingTemplate'],
  ),
  saveLocationAlbum(
    SettingsPageRef.downloadDestination,
    'saveLocationAlbum',
    extraKeys: ['saveLocationCustomAlbum'],
  ),
  saveLocationSafFolder(
    SettingsPageRef.downloadDestination,
    'saveLocationSafFolder',
    extraKeys: ['saveLocationDesktopCustomFolder'],
  ),
  novelExportFollowDownload(
    SettingsPageRef.novelExportDestination,
    'novelExportFollowDownload',
  ),
  novelExportCustomFolder(
    SettingsPageRef.novelExportDestination,
    'novelExportCustomFolder',
    extraKeys: ['saveLocationSafFolder', 'saveLocationDesktopCustomFolder'],
  ),
  backupExport(SettingsPageRef.backup, 'backupExport'),
  backupImport(SettingsPageRef.backup, 'backupImport'),
  aboutVersion(SettingsPageRef.about, 'aboutVersion'),
  aboutLicense(SettingsPageRef.about, 'aboutLicense'),
  aboutSource(SettingsPageRef.about, 'aboutSource'),
  aboutExportLogs(SettingsPageRef.about, 'aboutExportLogs'),
  aboutDisplayRefreshRate(SettingsPageRef.about, 'aboutDisplayRefreshRate'),
  aboutCheckUpdate(
    SettingsPageRef.about,
    'aboutCheckUpdate',
    extraKeys: ['aboutUpdateSource'],
  );

  const Setting(
    this.page,
    this.titleKey, {
    this.optionKeys = const [],
    this.extraKeys = const [],
  });

  final SettingsPageRef page;

  /// Null for a choice group shown without a title.
  final String? titleKey;
  final List<String> optionKeys;

  /// Rows of the block that only exist in some states.
  final List<String> extraKeys;

  /// Whether the setting exists on this platform; the page shows the row
  /// under the same condition.
  bool get available => switch (this) {
    hapticStrength =>
      defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS,
    followSystemColors ||
    saveLocationSafFolder ||
    novelExportFollowDownload ||
    novelExportCustomFolder ||
    downloadSubfolderMode ||
    downloadMultiPageSubfolder => defaultTargetPlatform != TargetPlatform.iOS,
    interfaceForm || closeToTray || desktopDetailMode => _desktop,
    aboutDisplayRefreshRate =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
    _ => true,
  };

  static bool get _desktop => switch (defaultTargetPlatform) {
    TargetPlatform.windows ||
    TargetPlatform.linux ||
    TargetPlatform.macOS => true,
    _ => false,
  };

  @override
  String get id => name;

  /// The link that opens the setting's page with it revealed.
  String get location =>
      Uri(path: page.path, queryParameters: {focusQuery: id}).toString();

  @override
  String? title(AppLocalizations l10n) {
    final key = titleKey;
    return key == null ? null : l10nLookup(l10n, key);
  }

  /// The option labels as the page shows them.
  List<String> options(AppLocalizations l10n) => switch (this) {
    // Language names are written in their own language on purpose.
    appLanguage => [for (final (name, _) in languageItems) name],
    _ => [for (final key in optionKeys) l10nLookup(l10n, key)],
  };

  List<String> extras(AppLocalizations l10n) => [
    for (final key in extraKeys) l10nLookup(l10n, key),
  ];
}

/// The page of all settings, with their search.
const settingsIndexPath = '/settings/all';

/// The query parameter of a settings route naming the entry to reveal.
const focusQuery = 'focus';

/// One search hit: the [entry], the text that matched and where it lives.
@immutable
class SettingsSearchResult {
  const SettingsSearchResult({
    required this.entry,
    required this.label,
    required this.location,
    required this.path,
  });

  final SettingsEntry entry;

  /// The matched text: the title, or the option or row that matched.
  final String label;

  /// Route that opens it.
  final String location;

  /// Where it is, for the result's second line: page names, and the
  /// setting's own title when an option matched.
  final List<String> path;
}

final RegExp _whitespacePattern = RegExp(r'\s+');

String? _cachedSearchLocale;
List<_IndexedSettingPage>? _cachedSearchPages;
List<_IndexedSettingItem>? _cachedSearchItems;

class _IndexedSettingPage {
  const _IndexedSettingPage({
    required this.page,
    required this.title,
    required this.normalizedTitle,
    required this.normalizedAliases,
    required this.path,
  });

  final SettingsPageRef page;
  final String title;
  final String normalizedTitle;
  final List<String> normalizedAliases;
  final List<String> path;
}

class _IndexedSettingItem {
  const _IndexedSettingItem({
    required this.setting,
    required this.title,
    required this.normalizedTitle,
    required this.others,
    required this.path,
  });

  final Setting setting;
  final String? title;
  final String? normalizedTitle;
  final List<(String label, String normalized)> others;
  final List<String> path;
}

(List<_IndexedSettingPage>, List<_IndexedSettingItem>) _searchIndexFor(
  AppLocalizations l10n,
) {
  if (_cachedSearchLocale == l10n.localeName &&
      _cachedSearchPages != null &&
      _cachedSearchItems != null) {
    return (_cachedSearchPages!, _cachedSearchItems!);
  }
  List<String> pathOf(SettingsPageRef? page) => [
    for (var p = page; p != null; p = p.parent) p.title(l10n),
  ].reversed.toList(growable: false);

  final pages = [
    for (final page in SettingsPageRef.values)
      if (page.indexed && page.available)
        _IndexedSettingPage(
          page: page,
          title: page.title(l10n),
          normalizedTitle: _normalize(page.title(l10n)),
          normalizedAliases: [
            for (final alias in page.searchAliases) _normalize(alias),
          ],
          path: pathOf(page.parent),
        ),
  ];
  final items = [
    for (final setting in Setting.values)
      if (setting.available)
        () {
          final title = setting.title(l10n);
          return _IndexedSettingItem(
            setting: setting,
            title: title,
            normalizedTitle: title == null ? null : _normalize(title),
            others: [
              for (final text in [
                ...setting.options(l10n),
                ...setting.extras(l10n),
              ])
                (text, _normalize(text)),
            ],
            path: pathOf(setting.page),
          );
        }(),
  ];
  _cachedSearchLocale = l10n.localeName;
  _cachedSearchPages = pages;
  _cachedSearchItems = items;
  return (pages, items);
}

/// Settings and pages whose text contains [query] in [l10n]'s language,
/// case- and space-insensitively. Title hits come first, prefix hits
/// before the rest; ties keep catalog order.
List<SettingsSearchResult> searchSettings(AppLocalizations l10n, String query) {
  final needle = _normalize(query);
  if (needle.isEmpty) return const [];
  final (pages, items) = _searchIndexFor(l10n);
  final ranked = <(int, SettingsSearchResult)>[];

  int? matchRank(String haystack) {
    if (haystack.startsWith(needle)) return 0;
    if (haystack.contains(needle)) return 1;
    return null;
  }

  for (final entry in pages) {
    final rank =
        matchRank(entry.normalizedTitle) ??
        entry.normalizedAliases.map(matchRank).nonNulls.firstOrNull;
    if (rank == null) continue;
    ranked.add((
      rank,
      SettingsSearchResult(
        entry: entry.page,
        label: entry.title,
        location: entry.page.path,
        path: entry.path,
      ),
    ));
  }

  for (final entry in items) {
    final normTitle = entry.normalizedTitle;
    final rank = normTitle == null ? null : matchRank(normTitle);
    if (rank != null) {
      ranked.add((
        rank,
        SettingsSearchResult(
          entry: entry.setting,
          label: entry.title!,
          location: entry.setting.location,
          path: entry.path,
        ),
      ));
      continue;
    }
    String? other;
    for (final (label, normalized) in entry.others) {
      if (normalized.contains(needle)) {
        other = label;
        break;
      }
    }
    if (other == null) continue;
    ranked.add((
      2,
      SettingsSearchResult(
        entry: entry.setting,
        label: other,
        location: entry.setting.location,
        path: [...entry.path, ?entry.title],
      ),
    ));
  }

  // List.sort is not stable; the index keeps catalog order within a rank.
  final indexed = ranked.indexed.toList()
    ..sort((a, b) {
      final byRank = a.$2.$1.compareTo(b.$2.$1);
      return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
    });
  return [for (final (_, (_, result)) in indexed) result];
}

String _normalize(String text) =>
    text.toLowerCase().replaceAll(_whitespacePattern, '');
