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
