/// Taste profile synthesis backed by `parfait-core::recommend` via
/// `parfait_native`: time decay, generic Pixiv stop-tag and IDF dampening,
/// translated-tag folding, and subtype seed selection.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../entity/illust_entity.dart';
import '../mute/mute_models.dart';
import 'recommendation_models.dart';
import 'recommendation_native_codec.dart';

/// In-memory lookup folding translated Pixiv tag names back to their canonical
/// original tag name so legacy history tags do not duplicate or double-count.
class TagFoldTable {
  TagFoldTable();

  TagFoldTable._copied(
    Map<String, String> translatedToCanonical,
    Map<String, String> canonicalDisplay,
  ) {
    _translatedToCanonical.addAll(translatedToCanonical);
    _canonicalDisplay.addAll(canonicalDisplay);
  }

  final Map<String, String> _translatedToCanonical = {};
  final Map<String, String> _canonicalDisplay = {};

  static const _maxEntries = 4096;

  /// Point-in-time copy safe to send across isolate boundaries.
  TagFoldTable snapshot() =>
      TagFoldTable._copied(_translatedToCanonical, _canonicalDisplay);

  /// Projects this fold table into an FRB DTO for `parfait_native` calls.
  native.RecTagFoldDto toNativeDto() => native.RecTagFoldDto(
    translatedToCanonical: Map<String, String>.of(_translatedToCanonical),
    canonicalDisplay: Map<String, String>.of(_canonicalDisplay),
  );

  /// Learns canonical/translated pairs from live [IllustEntity] payloads.
  void observeEntities(Iterable<IllustEntity> entities) {
    for (final entity in entities) {
      for (final tag in entity.tags) {
        final raw = tag.name.trim();
        if (raw.isEmpty) continue;
        final canonical = normalizeTagKey(raw);
        if (!_canonicalDisplay.containsKey(canonical)) {
          if (_canonicalDisplay.length >= _maxEntries) {
            _canonicalDisplay.remove(_canonicalDisplay.keys.first);
          }
          _canonicalDisplay[canonical] = raw;
        }
        final translated = tag.translatedName?.trim();
        if (translated != null && translated.isNotEmpty) {
          final translatedKey = normalizeTagKey(translated);
          if (translatedKey != canonical) {
            if (_translatedToCanonical.length >= _maxEntries &&
                !_translatedToCanonical.containsKey(translatedKey)) {
              _translatedToCanonical.remove(_translatedToCanonical.keys.first);
            }
            _translatedToCanonical[translatedKey] = canonical;
          }
        }
      }
    }
  }

  /// Resolves [rawTag] to its folded canonical lowercase key.
  String foldKey(String rawTag) {
    final normalized = normalizeTagKey(rawTag);
    return _translatedToCanonical[normalized] ?? normalized;
  }

  /// Preferred human-readable display form for [canonicalKey].
  String displayFor(String canonicalKey, {required String fallback}) {
    return _canonicalDisplay[canonicalKey] ?? fallback;
  }

  void clear() {
    _translatedToCanonical.clear();
    _canonicalDisplay.clear();
  }
}

/// Normalizes a Pixiv tag for case-insensitive matching.
String normalizeTagKey(String raw) => raw.trim().toLowerCase();

/// Base signal weight for a foreground dwell [duration]. Visits under 2 s
/// return `0.0` and are ignored so accidental taps do not pollute the profile.
double dwellWeightForDuration(Duration duration) => native
    .recommendDwellWeightForDurationMs(durationMs: duration.inMilliseconds);

/// Exponential half-life time decay clamped for non-negative elapsed time.
double recencyDecay(Duration age, {double halfLifeDays = 21.0}) =>
    native.recommendRecencyDecayMicros(
      ageMicros: age.inMicroseconds,
      halfLifeDays: halfLifeDays,
    );

/// Whether [normalizedKey] is a boilerplate Pixiv tag that should be strongly
/// dampened during taste profiling and scoring.
bool isGenericStopTag(String normalizedKey) =>
    native.recommendIsGenericStopTag(normalizedKey: normalizedKey);

/// Multiplier applied to [normalizedKey] given corpus document frequency [df]
/// across [corpusSize] observed works.
double tagSpecificityMultiplier(
  String normalizedKey, {
  int df = 0,
  int corpusSize = 0,
}) => native.recommendTagSpecificityMultiplier(
  normalizedKey: normalizedKey,
  df: df,
  corpusSize: corpusSize,
);

/// Selects the top non-generic canonical tags of [entity] (up to [maxCount])
/// to receive a soft penalty when the user marks the work as "not interested".
List<(String canonicalKey, String displayLabel)> extractRareWorkTags(
  IllustEntity entity, {
  TagFoldTable? tagFold,
  int maxCount = 4,
}) {
  final rawTags = [for (final tag in entity.tags) tag.name];
  final items = native.recommendExtractRareWorkTags(
    rawTags: rawTags,
    tagFold: tagFold?.toNativeDto(),
    maxCount: maxCount,
  );
  return [for (final item in items) (item.canonicalKey, item.displayLabel)];
}

/// Synthesizes a [TasteProfile] from persisted local signals, soft dislikes,
/// and explicit user suppressions.
abstract final class TasteProfileEngine {
  static const double signalHalfLifeDays = 21.0;
  static const double seedHalfLifeDays = 14.0;
  static const double softDislikeHalfLifeDays = 30.0;
  static const int workDislikeTtlDays = 90;
  static const int maxProfileTags = 80;
  static const int maxProfileAuthors = 60;
  static const int maxSeedsPerSubtype = 20;

  static TasteProfile buildProfile({
    required List<RecommendationSignal> signals,
    required List<SoftDislikeEntry> softDislikes,
    required List<ProfileSuppression> suppressions,
    required DateTime now,
    TagFoldTable? tagFold,
    MuteFilterSnapshot? mutes,
  }) => recTasteProfileFromDto(
    native.recommendBuildTasteProfile(
      input: recBuildProfileInputToDto(
        signals: signals,
        softDislikes: softDislikes,
        suppressions: suppressions,
        now: now,
        tagFold: tagFold,
        mutes: mutes,
      ),
    ),
  );
}
