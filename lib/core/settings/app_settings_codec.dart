import '../download/download_destination.dart';
import '../download/naming_rule.dart';
import 'arrangement.dart';
import 'settings_enums.dart';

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
