import 'dart:convert';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/account_store.dart';
import '../settings/preference_keys.dart';
import '../settings/shared_preferences.dart';

/// Reader surface preset. `system` follows the app theme; the
/// others pin a paper/eye-care/night palette inside the reader only.
enum NovelReaderTheme {
  system,
  paper,
  sepia,
  night;

  static NovelReaderTheme parse(String? raw) =>
      NovelReaderTheme.values.asNameMap()[raw] ?? NovelReaderTheme.system;
}

/// How the reader moves through the text: one column scrolled up and down,
/// or screenfuls turned left and right.
enum NovelPageTurn {
  scroll,
  pages;

  static NovelPageTurn parse(String? raw) =>
      NovelPageTurn.values.asNameMap()[raw] ?? NovelPageTurn.scroll;
}

/// Strategy for rendering two-page spreads in paginated mode.
enum NovelSpreadMode {
  off,
  auto,
  landscape,
  always;

  static NovelSpreadMode parse(String? raw) =>
      NovelSpreadMode.values.asNameMap()[raw] ?? NovelSpreadMode.auto;
}

/// Resolved colors for one [NovelReaderTheme]. `null` fields mean "inherit
/// the app theme" (the `system` preset).
class NovelReaderPalette {
  const NovelReaderPalette({this.background, this.foreground, this.brightness});

  final Color? background;
  final Color? foreground;

  /// Brightness of [background]; null (the `system` preset) follows the
  /// app theme. Drives the system-bar icons over the reader.
  final Brightness? brightness;
}

NovelReaderPalette novelReaderPalette(NovelReaderTheme theme) =>
    switch (theme) {
      NovelReaderTheme.system => const NovelReaderPalette(),
      // Warm paper white — closest to a printed page in daylight.
      NovelReaderTheme.paper => const NovelReaderPalette(
        background: Color(0xFFF5F0E6),
        foreground: Color(0xFF2B2620),
        brightness: Brightness.light,
      ),
      // Classic 绿豆沙 eye-care green used by reading apps.
      NovelReaderTheme.sepia => const NovelReaderPalette(
        background: Color(0xFFC7E5C8),
        foreground: Color(0xFF22331F),
        brightness: Brightness.light,
      ),
      NovelReaderTheme.night => const NovelReaderPalette(
        background: Color(0xFF101318),
        foreground: Color(0xFFC9CDD4),
        brightness: Brightness.dark,
      ),
    };

/// Persistent typography/surface choices for the novel reader. The type and
/// palette fields map onto `NovelLayoutStyle` inputs — changing any of them
/// triggers a relayout; [pageTurn] and [spreadMode] only adjust presentation
/// or spread layout without altering typography preferences.
class NovelReaderSettings {
  const NovelReaderSettings({
    this.fontSize = 17,
    this.lineHeight = 1.7,
    this.theme = NovelReaderTheme.system,
    this.pageTurn = NovelPageTurn.scroll,
    this.spreadMode = NovelSpreadMode.auto,
  });

  final double fontSize;
  final double lineHeight;
  final NovelReaderTheme theme;
  final NovelPageTurn pageTurn;
  final NovelSpreadMode spreadMode;

  static const minFontSize = 12.0;
  static const maxFontSize = 30.0;
  static const minLineHeight = 1.3;
  static const maxLineHeight = 2.4;

  NovelReaderSettings copyWith({
    double? fontSize,
    double? lineHeight,
    NovelReaderTheme? theme,
    NovelPageTurn? pageTurn,
    NovelSpreadMode? spreadMode,
  }) => NovelReaderSettings(
    fontSize: (fontSize ?? this.fontSize).clamp(minFontSize, maxFontSize),
    lineHeight: (lineHeight ?? this.lineHeight).clamp(
      minLineHeight,
      maxLineHeight,
    ),
    theme: theme ?? this.theme,
    pageTurn: pageTurn ?? this.pageTurn,
    spreadMode: spreadMode ?? this.spreadMode,
  );

  Map<String, Object?> toJson() => {
    'fontSize': fontSize,
    'lineHeight': lineHeight,
    'theme': theme.name,
    'pageTurn': pageTurn.name,
    'spreadMode': spreadMode.name,
  };

  @override
  bool operator ==(Object other) =>
      other is NovelReaderSettings &&
      other.fontSize == fontSize &&
      other.lineHeight == lineHeight &&
      other.theme == theme &&
      other.pageTurn == pageTurn &&
      other.spreadMode == spreadMode;

  @override
  int get hashCode =>
      Object.hash(fontSize, lineHeight, theme, pageTurn, spreadMode);

  static NovelReaderSettings fromJson(Map<String, Object?> json) =>
      NovelReaderSettings(
        fontSize: (json['fontSize'] as num?)?.toDouble() ?? 17,
        lineHeight: (json['lineHeight'] as num?)?.toDouble() ?? 1.7,
        theme: NovelReaderTheme.parse(json['theme'] as String?),
        pageTurn: NovelPageTurn.parse(json['pageTurn'] as String?),
        spreadMode: NovelSpreadMode.parse(json['spreadMode'] as String?),
      ).copyWith();
}

/// SharedPreferences-backed store for [NovelReaderSettings] — one global
/// reader preference, not account-scoped (reading comfort is a device
/// choice, like the theme setting).
class NovelReaderSettingsStore {
  NovelReaderSettingsStore(this._preferences);

  final SharedPreferencesAsync _preferences;

  Future<NovelReaderSettings> load() async {
    final decoded = await _readMap(
      _preferences,
      PreferenceKeys.novelReaderSettings,
    );
    return decoded.isEmpty
        ? const NovelReaderSettings()
        : NovelReaderSettings.fromJson(decoded);
  }

  Future<void> save(NovelReaderSettings settings) => _preferences.setString(
    PreferenceKeys.novelReaderSettings,
    jsonEncode(settings.toJson()),
  );
}

/// Entries beyond this cap are evicted oldest-first so bounded resume maps
/// never grow without limit.
const _maxRecentEntries = 200;

String _accountEntryKey(String accountId, int id) => '$accountId:$id';

/// Per-novel reading position, account-scoped like browsing history: the
/// key is `<accountId>:<novelId>` so an account switch never restores a
/// foreign position.
class NovelProgressStore {
  NovelProgressStore(this._preferences);

  final SharedPreferencesAsync _preferences;

  /// Returns the saved `NovelAnchor` payload as primitives — the typed
  /// `NovelAnchor` lives in the features layer (novel_layout), so the store
  /// hands back a record and the caller rebuilds the anchor.
  Future<({String paragraphId, int offset})?> read(
    String accountId,
    int novelId,
  ) async {
    final all = await _readMap(_preferences, PreferenceKeys.novelProgress);
    final entry = all[_accountEntryKey(accountId, novelId)];
    if (entry is! Map<String, Object?>) return null;
    final paragraphId = entry['p'];
    final offset = entry['o'];
    if (paragraphId is! String || offset is! int || offset < 0) return null;
    return (paragraphId: paragraphId, offset: offset);
  }

  Future<void> write(
    String accountId,
    int novelId, {
    required String paragraphId,
    required int offset,
  }) => _putRecent(
    _preferences,
    PreferenceKeys.novelProgress,
    _accountEntryKey(accountId, novelId),
    {'p': paragraphId, 'o': offset},
    skipIfUnchanged: true,
  );
}

/// The novel of each series an account opened last, for the series page's
/// 「继续」: `<accountId>:<seriesId>` to a novel id. Kept across restarts and
/// bounded like [NovelProgressStore], and, like it, written whatever the
/// history setting.
class NovelSeriesLastReadStore {
  NovelSeriesLastReadStore(this._preferences);

  final SharedPreferencesAsync _preferences;

  Future<Map<int, int>> readAll(String accountId) async {
    final all = await _readMap(
      _preferences,
      PreferenceKeys.novelSeriesLastRead,
    );
    final prefix = '$accountId:';
    final result = <int, int>{};
    for (final entry in all.entries) {
      if (!entry.key.startsWith(prefix)) continue;
      final value = entry.value;
      if (value is! int || value <= 0) continue;
      final seriesId = int.tryParse(entry.key.substring(prefix.length));
      if (seriesId != null) result[seriesId] = value;
    }
    return result;
  }

  Future<int?> read(String accountId, int seriesId) async {
    final novelId = (await _readMap(
      _preferences,
      PreferenceKeys.novelSeriesLastRead,
    ))[_accountEntryKey(accountId, seriesId)];
    return novelId is int && novelId > 0 ? novelId : null;
  }

  Future<void> write(String accountId, int seriesId, int novelId) => _putRecent(
    _preferences,
    PreferenceKeys.novelSeriesLastRead,
    _accountEntryKey(accountId, seriesId),
    novelId,
    skipIfUnchanged: true,
  );
}

/// The JSON map saved under [key]; a corrupt one reads as empty instead of
/// failing every reader open.
Future<Map<String, Object?>> _readMap(
  SharedPreferencesAsync preferences,
  String key,
) async {
  final raw = await preferences.getString(key);
  if (raw == null) return {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) return decoded;
  } on FormatException {
    // Corrupt state: start clean.
  }
  return {};
}

/// Updates [entryKey] in the recency-ordered JSON map at [key] and trims the
/// oldest entries beyond [_maxRecentEntries].
Future<void> _putRecent(
  SharedPreferencesAsync preferences,
  String key,
  String entryKey,
  Object value, {
  bool skipIfUnchanged = false,
}) async {
  final all = await _readMap(preferences, key);
  if (skipIfUnchanged &&
      all.containsKey(entryKey) &&
      jsonEncode(all[entryKey]) == jsonEncode(value)) {
    return;
  }
  // Reinserted at the end so trimming from the front drops the stalest.
  all.remove(entryKey);
  all[entryKey] = value;
  while (all.length > _maxRecentEntries) {
    all.remove(all.keys.first);
  }
  await preferences.setString(key, jsonEncode(all));
}

final novelReaderSettingsStoreProvider = Provider<NovelReaderSettingsStore>(
  (ref) => NovelReaderSettingsStore(ref.watch(sharedPreferencesProvider)),
);

final novelProgressStoreProvider = Provider<NovelProgressStore>(
  (ref) => NovelProgressStore(ref.watch(sharedPreferencesProvider)),
);

final novelSeriesLastReadStoreProvider = Provider<NovelSeriesLastReadStore>(
  (ref) => NovelSeriesLastReadStore(ref.watch(sharedPreferencesProvider)),
);

/// Batched account-scoped map of series id -> last-opened novel id so list
/// screens decode `novelSeriesLastRead` once instead of once per visible tile.
final novelSeriesLastReadMapProvider =
    FutureProvider.autoDispose<Map<int, int>>((ref) async {
      final accountId = ref.watch(
        accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
      );
      if (accountId == null) return const {};
      return ref.read(novelSeriesLastReadStoreProvider).readAll(accountId);
    });

/// The current account's last-opened novel of a series; the reader
/// invalidates it when it records one.
final novelSeriesLastReadProvider = FutureProvider.autoDispose
    .family<int?, int>((ref, seriesId) async {
      final accountId = ref.watch(
        accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
      );
      if (accountId == null) return null;
      return ref
          .read(novelSeriesLastReadStoreProvider)
          .read(accountId, seriesId);
    });
