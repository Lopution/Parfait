import '../download/download_destination.dart';
import '../download/naming_rule.dart';
import 'app_settings.dart';
import 'arrangement.dart';

/// Pure JSON field decoders shared by [AppSettings].
bool readSettingsBool(Object? value, bool fallback) =>
    value is bool ? value : fallback;

/// A finite number, or [fallback] for anything else the store may hand
/// over (a string, NaN, an infinity).
double? readSettingsFiniteDouble(Object? value, double? fallback) =>
    value is num && value.isFinite ? value.toDouble() : fallback;

/// A nullable number as a stored field: missing keeps [fallback], an
/// explicit null clears it (a backup without a window place must not
/// inherit the one this device saved), and a damaged value keeps
/// [fallback].
double? readSettingsNullableDouble(
  Map<String, dynamic> json,
  String key,
  double? fallback,
) {
  if (!json.containsKey(key)) return fallback;
  final value = json[key];
  if (value == null) return null;
  return readSettingsFiniteDouble(value, fallback);
}

int readSettingsTheme(
  Object? value,
  int fallback, {
  required Set<int> validCodes,
}) {
  if (value is int && validCodes.contains(value)) return value;
  return fallback;
}

int readSettingsMaxDownloads(Object? value, int fallback) {
  if (value is int && value >= 1 && value <= 10) return value;
  return fallback;
}

List<ArrangedEntry>? readSettingsArrangement(
  Map<String, dynamic> json,
  String key,
  List<ArrangedEntry>? fallback,
) {
  if (!json.containsKey(key)) return fallback;
  final value = json[key];
  if (value == null) return null;
  return Arrangement.decodeEntries(value) ?? fallback;
}

List<Map<String, Object>>? encodeSettingsArrangement(
  List<ArrangedEntry>? entries,
) => entries == null ? null : Arrangement.encodeEntries(entries);

String? readSettingsNullableString(
  Map<String, dynamic> json,
  String key,
  String? fallback,
) {
  if (!json.containsKey(key)) return fallback;
  final value = json[key];
  if (value == null) return null;
  return value is String && value.length <= 512 ? value : fallback;
}

/// Payloads from before the strength setting carry the old on/off
/// switch: off stays off, on becomes [HapticStrength.standard].
HapticStrength readSettingsHapticStrength(
  Map<String, dynamic> json,
  HapticStrength fallback,
) {
  final strength = HapticStrength.tryFromName(json['hapticStrength']);
  if (strength != null) return strength;
  return switch (json['enableHaptics']) {
    false => HapticStrength.off,
    true => HapticStrength.standard,
    _ => fallback,
  };
}

DownloadDestination readSettingsDownloadDestination(
  Map<String, dynamic> json,
  DownloadDestination fallback,
) {
  if (json.containsKey('destinationKind')) {
    return DownloadDestination.fromJson(json, fallback: fallback);
  }
  // Legacy schema v2 stored savePath/saveFolder with no producer and no
  // verifiable semantics. The safe migration is the built-in album; the
  // settings page surfaces the visible state so users can re-choose.
  return fallback;
}

NamingRule readSettingsNamingRule(
  Map<String, dynamic> json,
  Object? legacyNaming,
  NamingRule fallback,
) {
  final rawPreset = json['namingPreset'];
  if (rawPreset != null) {
    final preset = NamingPreset.fromCode(rawPreset);
    if (preset != NamingPreset.custom) {
      return NamingRule(preset: preset);
    }
    final template = json['namingTemplate'];
    if (template is String && NamingRule.isValidTemplate(template)) {
      return NamingRule(preset: NamingPreset.custom, template: template);
    }
    // A saved custom preset with an invalid template falls back to the
    // caller's default rather than silently switching to another preset.
    return fallback;
  }
  // Legacy namingRule string survives only when it is a valid bounded
  // template; anything else falls back to the default preset.
  if (legacyNaming is String && NamingRule.isValidTemplate(legacyNaming)) {
    return NamingRule(preset: NamingPreset.custom, template: legacyNaming);
  }
  return fallback;
}

String? readSettingsNovelExportSafTreeUri(
  Map<String, dynamic> json,
  String? fallback,
) {
  if (!json.containsKey('novelExportSafTreeUri')) return fallback;
  final value = json['novelExportSafTreeUri'];
  if (value == null) return null;
  if (value is String && value.isNotEmpty && value.length <= 4096) {
    return value;
  }
  return fallback;
}

String canonicalSettingsLanguageTag(String value) {
  final normalized = value.replaceAll('_', '-').toLowerCase();
  if (normalized.startsWith('en')) return 'en-US';
  if (normalized.startsWith('ja')) return 'ja-JP';
  if (normalized.startsWith('ru')) return 'ru-RU';
  return 'zh-CN';
}

(String, String?) readSettingsUpdateSourcePair(
  Map<String, dynamic> json,
  String fallbackSource,
  String? fallbackCustom,
) {
  final persisted = json['updateSource'];
  final updateSource =
      persisted is String && UpdateMirror.isValidSetting(persisted)
      ? persisted
      : fallbackSource;
  final rawCustom = readSettingsNullableString(
    json,
    'customUpdateSource',
    fallbackCustom,
  );
  final normalizedCustom = !json.containsKey('customUpdateSource')
      ? fallbackCustom
      : json['customUpdateSource'] == null
      ? null
      : (rawCustom == null
            ? fallbackCustom
            : UpdateMirror.normalizePrefix(rawCustom) ?? fallbackCustom);
  final customUpdateSource =
      normalizedCustom ??
      (persisted is String && UpdateMirror.isCustomSetting(persisted)
          ? persisted
          : null);
  return (updateSource, customUpdateSource);
}

RecommendationMode readSettingsRecommendationMode(
  Object? value,
  RecommendationMode fallback,
) {
  for (final mode in RecommendationMode.values) {
    if (mode.storageValue == value) return mode;
  }
  return fallback;
}

ExplorationTilt readSettingsExplorationTilt(
  Object? value,
  ExplorationTilt fallback,
) {
  for (final tilt in ExplorationTilt.values) {
    if (tilt.storageValue == value) return tilt;
  }
  return fallback;
}

Map<String, dynamic> encodeAppSettingsToJson(AppSettings s) => {
  'schemaVersion': AppSettings.currentSchemaVersion,
  'guideCompleted': s.guideCompleted,
  'languageTag': s.languageTag,
  'themeCode': s.themeCode,
  'followSystemColors': s.followSystemColors,
  'pureBlackDarkMode': s.pureBlackDarkMode,
  'floatingBottomBar': s.floatingBottomBar,
  'autoHideFloatingChrome': s.autoHideFloatingChrome,
  'imageSource': s.imageSource,
  'customImageSource': s.customImageSource,
  'updateSource': s.updateSource,
  'customUpdateSource': s.customUpdateSource,
  'enableDoh': s.enableDoh,
  'dohEndpointOverride': s.dohEndpointOverride,
  'echFrontHost': s.echFrontHost,
  'previewQualityCode': s.previewQuality.code,
  'feedDensity': s.feedDensity.name,
  'desktopDetailMode': s.desktopDetailMode.name,
  'viewQualityCode': s.viewQuality.code,
  'detailQualityCode': s.detailQuality.code,
  'novelImageQualityCode': s.novelImageQuality.code,
  'networkModeCode': s.networkMode.code,
  'enableHistory': s.enableHistory,
  'enablePixivHistory': s.enablePixivHistory,
  'enableLocalBlockR18': s.enableLocalBlockR18,
  'enableLocalBlockAI': s.enableLocalBlockAI,
  'hideMuted': s.hideMuted,
  'reduceMotion': s.reduceMotion,
  'pageTransitionSpeedCode': s.animationSpeed.code,
  'pressFeedback': s.pressFeedback,
  'hapticStrength': s.hapticStrength.name,
  'translateIndex': s.translateIndex,
  'indexTranslateModel': s.indexTranslateModel.code,
  'indexTranslateThinking': s.indexTranslateThinking,
  'maxDownloadCount': s.maxDownloadCount,
  ...s.downloadDestination.toJson(),
  if (s.novelExportSafTreeUri != null)
    'novelExportSafTreeUri': s.novelExportSafTreeUri,
  'downloadCaption': s.downloadCaption,
  'downloadSubfolderMode': s.downloadSubfolderMode.name,
  'downloadMultiPageSubfolder': s.downloadMultiPageSubfolder,
  'downloadPadPageNumbers': s.downloadPadPageNumbers,
  'namingPreset': s.namingRule.preset.code,
  if (s.namingRule.preset == NamingPreset.custom)
    'namingTemplate': s.namingRule.template,
  'reverseImageEngine': s.reverseImageEngine.name,
  'searchIllustFilters': s.searchIllustFilters.toJson(),
  'searchNovelFilters': s.searchNovelFilters.toJson(),
  'illustRankingArrangement': encodeSettingsArrangement(
    s.illustRankingArrangement,
  ),
  'novelRankingArrangement': encodeSettingsArrangement(
    s.novelRankingArrangement,
  ),
  'illustRankingLastMode': s.illustRankingLastMode,
  'novelRankingLastMode': s.novelRankingLastMode,
  'homeArrangement': encodeSettingsArrangement(s.homeArrangement),
  'homeStartPage': s.homeStartPage,
  'lastHomeDestination': s.lastHomeDestination,
  'interfaceForm': s.interfaceForm.name,
  'railExpanded': s.railExpanded,
  'windowWidth': s.windowWidth,
  'windowHeight': s.windowHeight,
  'windowX': s.windowX,
  'windowY': s.windowY,
  'windowMaximized': s.windowMaximized,
  'closeToTray': s.closeToTray,
  'loginProxyNoticeAcknowledged': s.loginProxyNoticeAcknowledged,
  'defaultBookmarkRestrict': s.defaultBookmarkRestrict.name,
  'bookmarkAttachWorkTags': s.bookmarkAttachWorkTags,
  ...s.appearance.toJsonFields(),
  'recommendationMode': s.recommendationMode.storageValue,
  'recommendationExploration': s.recommendationExploration.storageValue,
};
