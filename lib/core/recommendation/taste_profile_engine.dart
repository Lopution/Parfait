/// Taste profile helpers backed by `parfait-core::recommend` via
/// `parfait_native`: translated-tag folding and dwell weighting.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../entity/illust_entity.dart';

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
  native.RecTagFoldDto? _cachedDto;

  static const _maxEntries = 4096;

  /// Point-in-time copy safe to send across isolate boundaries.
  TagFoldTable snapshot() =>
      TagFoldTable._copied(_translatedToCanonical, _canonicalDisplay);

  /// Projects this fold table into an FRB DTO for `parfait_native` calls,
  /// reusing the cached immutable projection until the table mutates.
  native.RecTagFoldDto toNativeDto() => _cachedDto ??= native.RecTagFoldDto(
    translatedToCanonical: Map<String, String>.unmodifiable(
      _translatedToCanonical,
    ),
    canonicalDisplay: Map<String, String>.unmodifiable(_canonicalDisplay),
  );

  /// Learns canonical/translated pairs from live [IllustEntity] payloads.
  void observeEntities(Iterable<IllustEntity> entities) {
    var changed = false;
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
          changed = true;
        }
        final translated = tag.translatedName?.trim();
        if (translated != null && translated.isNotEmpty) {
          final translatedKey = normalizeTagKey(translated);
          if (translatedKey != canonical &&
              _translatedToCanonical[translatedKey] != canonical) {
            if (_translatedToCanonical.length >= _maxEntries &&
                !_translatedToCanonical.containsKey(translatedKey)) {
              _translatedToCanonical.remove(_translatedToCanonical.keys.first);
            }
            _translatedToCanonical[translatedKey] = canonical;
            changed = true;
          }
        }
      }
    }
    if (changed) _cachedDto = null;
  }

  void clear() {
    if (_translatedToCanonical.isEmpty && _canonicalDisplay.isEmpty) return;
    _translatedToCanonical.clear();
    _canonicalDisplay.clear();
    _cachedDto = null;
  }
}

/// Normalizes a Pixiv tag for case-insensitive matching.
String normalizeTagKey(String raw) => raw.trim().toLowerCase();

/// Base signal weight for a foreground dwell [duration]. Visits under 2 s
/// return `0.0` and are ignored so accidental taps do not pollute the profile.
double dwellWeightForDuration(Duration duration) => native
    .recommendDwellWeightForDurationMs(durationMs: duration.inMilliseconds);
