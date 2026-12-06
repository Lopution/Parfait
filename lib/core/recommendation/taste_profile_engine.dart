/// Pure-Dart taste profile synthesis: time decay, generic Pixiv stop-tag and
/// IDF dampening, translated-tag folding, and subtype seed selection.
library;

import 'dart:math' as math;

import '../entity/illust_entity.dart';
import '../mute/mute_models.dart';
import 'action_probability_model.dart';
import 'recommendation_models.dart';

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
double dwellWeightForDuration(Duration duration) {
  final seconds = duration.inMilliseconds / 1000.0;
  if (seconds < 2.0) return 0.0;
  if (seconds < 8.0) return 0.4;
  if (seconds < 25.0) return 1.0;
  return math.min(1.8, 1.0 + 0.5 * math.log(seconds / 25.0 + 1.0));
}

/// Exponential half-life time decay clamped for non-negative elapsed time.
double recencyDecay(Duration age, {double halfLifeDays = 21.0}) {
  final days = math.max(0.0, age.inMicroseconds / Duration.microsecondsPerDay);
  return math.pow(2.0, -days / halfLifeDays).toDouble();
}

final RegExp _usersBookmarkTagPattern = RegExp(r'^\d+users入り$');

/// Multi-locale generic Pixiv tags that appear across unrelated styles/themes.
const Set<String> _genericStopTags = {
  'original',
  'オリジナル',
  '原创',
  '原創',
  'оригинал',
  '女の子',
  'girl',
  'girls',
  '女孩子',
  '女孩',
  'девушка',
  '插画',
  '插畫',
  'イラスト',
  'illust',
  'illustration',
  '漫画',
  '漫畫',
  'manga',
  '4コマ',
  '四格漫画',
  '四格漫畫',
  '落書き',
  '涂鸦',
  '塗鴉',
  '練習',
  '练习',
  '練習絵',
  'r-18',
  'r-18g',
  'r18',
  'r18g',
  'aiイラスト',
  'ai生成',
  'ai插画',
  'ai插畫',
  'ai',
  'pixiv',
  'anime',
  '动漫',
  '動漫',
  '二次元',
  'イラストレーション',
  '絵',
  '美少女',
  '少女',
  '女性',
  '可愛い',
  'かわいい',
  'cute',
  'kawaii',
  'らくがき',
  'doodle',
  'sketch',
  'wip',
  'digital',
  'art',
  'artwork',
  'fanart',
  'ファンアート',
  'マンガ',
  'コミック',
};

/// Whether [normalizedKey] is a boilerplate Pixiv tag that should be strongly
/// dampened during taste profiling and scoring.
bool isGenericStopTag(String normalizedKey) {
  return _genericStopTags.contains(normalizedKey) ||
      _usersBookmarkTagPattern.hasMatch(normalizedKey);
}

/// Multiplier applied to [normalizedKey] given corpus document frequency [df]
/// across [corpusSize] observed works.
double tagSpecificityMultiplier(
  String normalizedKey, {
  int df = 0,
  int corpusSize = 0,
}) {
  final stopFactor = isGenericStopTag(normalizedKey) ? 0.08 : 1.0;
  if (corpusSize < 20 || df <= 0) return stopFactor;
  final numerator = math.log(1.0 + corpusSize / (1.0 + df));
  final denominator = math.log(1.0 + corpusSize / 2.0);
  if (denominator <= 0) return stopFactor;
  final idf = (numerator / denominator).clamp(0.15, 1.0);
  return stopFactor * idf;
}

/// Selects the top non-generic canonical tags of [entity] (up to [maxCount])
/// to receive a soft penalty when the user marks the work as "not interested".
List<(String canonicalKey, String displayLabel)> extractRareWorkTags(
  IllustEntity entity, {
  TagFoldTable? tagFold,
  int maxCount = 4,
}) {
  final seen = <String>{};
  final result = <(String, String)>[];
  for (final tag in entity.tags) {
    final raw = tag.name.trim();
    if (raw.isEmpty) continue;
    final key = tagFold?.foldKey(raw) ?? normalizeTagKey(raw);
    if (isGenericStopTag(key) || !seen.add(key)) continue;
    final display = tagFold?.displayFor(key, fallback: raw) ?? raw;
    result.add((key, display));
    if (result.length >= maxCount) break;
  }
  return result;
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
  }) {
    final suppressedTags = <String>{};
    final suppressedAuthors = <int>{};
    for (final item in suppressions) {
      switch (item.targetKind) {
        case ProfileSuppressionKind.tag:
          suppressedTags.add(
            tagFold?.foldKey(item.targetKey) ?? normalizeTagKey(item.targetKey),
          );
        case ProfileSuppressionKind.author:
          final id = int.tryParse(item.targetKey);
          if (id != null && id > 0) suppressedAuthors.add(id);
      }
    }

    // Parse active soft dislikes.
    final dislikedWorkIds = <int>{};
    final dislikedTagPenalties = <String, double>{};
    final dislikedAuthorPenalties = <int, double>{};
    for (final item in softDislikes) {
      final age = now.difference(item.createdAt);
      switch (item.targetKind) {
        case SoftDislikeTargetKind.work:
          if (age.inDays <= workDislikeTtlDays) {
            final id = int.tryParse(item.targetKey);
            if (id != null && id > 0) dislikedWorkIds.add(id);
          }
        case SoftDislikeTargetKind.tag:
          final key =
              tagFold?.foldKey(item.targetKey) ??
              normalizeTagKey(item.targetKey);
          final decayed =
              item.penalty *
              recencyDecay(age, halfLifeDays: softDislikeHalfLifeDays);
          if (decayed > 0.05) {
            dislikedTagPenalties[key] =
                (dislikedTagPenalties[key] ?? 0.0) + decayed;
          }
        case SoftDislikeTargetKind.author:
          final id = int.tryParse(item.targetKey);
          if (id != null && id > 0) {
            final decayed =
                item.penalty *
                recencyDecay(age, halfLifeDays: softDislikeHalfLifeDays);
            if (decayed > 0.05) {
              dislikedAuthorPenalties[id] =
                  (dislikedAuthorPenalties[id] ?? 0.0) + decayed;
            }
          }
      }
    }

    // Track per-work document frequency for IDF dampening.
    final workTags = <int, Set<String>>{};
    final displayLabels = <String, String>{};
    for (final signal in signals) {
      if (signal.weight <= 0) continue;
      final set = workTags.putIfAbsent(signal.workId, () => <String>{});
      for (final raw in signal.tags) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) continue;
        final key = tagFold?.foldKey(trimmed) ?? normalizeTagKey(trimmed);
        set.add(key);
        displayLabels.putIfAbsent(
          key,
          () => tagFold?.displayFor(key, fallback: trimmed) ?? trimmed,
        );
      }
    }
    final dfMap = <String, int>{};
    for (final tags in workTags.values) {
      for (final tag in tags) {
        dfMap[tag] = (dfMap[tag] ?? 0) + 1;
      }
    }
    final observedWorkCount = workTags.length;

    // Aggregate decayed weights overall and per prediction head (`dwell`,
    // `bookmark`, `download`) from the user's chronological action sequence.
    final rawTagScores = <String, double>{};
    final rawAuthorScores = <int, double>{};
    final rawDwellTags = <String, double>{};
    final rawDwellAuthors = <int, double>{};
    final rawBookmarkTags = <String, double>{};
    final rawBookmarkAuthors = <int, double>{};
    final rawDownloadTags = <String, double>{};
    final rawDownloadAuthors = <int, double>{};
    final authorNames = <int, String>{};
    final workSeedScores = <int, double>{};
    final workSubtypes = <int, WorkSubtype>{};
    final workAuthors = <int, int>{};

    var positiveSignalCount = 0;
    for (final signal in signals) {
      if (signal.weight <= 0) continue;
      positiveSignalCount++;
      final age = now.difference(signal.occurredAt);
      final decay = recencyDecay(age, halfLifeDays: signalHalfLifeDays);
      final decayed = signal.weight * decay;
      if (decayed <= 0.001) continue;

      final dwellWeight = signal.signalKind == RecommendationSignalKind.dwell
          ? decayed
          : 1.0 * decay;
      final bookmarkWeight = switch (signal.signalKind) {
        RecommendationSignalKind.bookmark ||
        RecommendationSignalKind.bookmarkWarmup => decayed,
        _ => 0.0,
      };
      final downloadWeight = switch (signal.signalKind) {
        RecommendationSignalKind.download => decayed,
        RecommendationSignalKind.watchLater => 0.5 * decayed,
        _ => 0.0,
      };

      // Deduplicate folded tags per signal so translated+original lines from
      // legacy history rows never double-count.
      final seenTagsInSignal = <String>{};
      for (final raw in signal.tags) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) continue;
        final key = tagFold?.foldKey(trimmed) ?? normalizeTagKey(trimmed);
        if (!seenTagsInSignal.add(key)) continue;
        if (suppressedTags.contains(key)) continue;
        if (mutes != null && mutes.isTagMuted(key)) continue;
        final specificity = tagSpecificityMultiplier(
          key,
          df: dfMap[key] ?? 0,
          corpusSize: observedWorkCount,
        );
        final contribution = decayed * specificity;
        if (contribution > 0.001) {
          rawTagScores[key] = (rawTagScores[key] ?? 0.0) + contribution;
        }
        final dwellContrib = dwellWeight * specificity;
        if (dwellContrib > 0.001) {
          rawDwellTags[key] = (rawDwellTags[key] ?? 0.0) + dwellContrib;
        }
        if (bookmarkWeight > 0) {
          final bookmarkContrib = bookmarkWeight * specificity;
          if (bookmarkContrib > 0.001) {
            rawBookmarkTags[key] =
                (rawBookmarkTags[key] ?? 0.0) + bookmarkContrib;
          }
        }
        if (downloadWeight > 0) {
          final downloadContrib = downloadWeight * specificity;
          if (downloadContrib > 0.001) {
            rawDownloadTags[key] =
                (rawDownloadTags[key] ?? 0.0) + downloadContrib;
          }
        }
      }

      if (signal.authorId > 0 &&
          !suppressedAuthors.contains(signal.authorId) &&
          !(mutes?.isUserMuted(signal.authorId) ?? false)) {
        rawAuthorScores[signal.authorId] =
            (rawAuthorScores[signal.authorId] ?? 0.0) + decayed;
        rawDwellAuthors[signal.authorId] =
            (rawDwellAuthors[signal.authorId] ?? 0.0) + dwellWeight;
        if (bookmarkWeight > 0) {
          rawBookmarkAuthors[signal.authorId] =
              (rawBookmarkAuthors[signal.authorId] ?? 0.0) + bookmarkWeight;
        }
        if (downloadWeight > 0) {
          rawDownloadAuthors[signal.authorId] =
              (rawDownloadAuthors[signal.authorId] ?? 0.0) + downloadWeight;
        }
        if (signal.authorName.isNotEmpty) {
          authorNames[signal.authorId] = signal.authorName;
        }
      }

      final seedContribution =
          signal.weight * recencyDecay(age, halfLifeDays: seedHalfLifeDays);
      workSeedScores[signal.workId] =
          (workSeedScores[signal.workId] ?? 0.0) + seedContribution;
      final existingSubtype = workSubtypes[signal.workId];
      if (existingSubtype == null || existingSubtype == WorkSubtype.unknown) {
        workSubtypes[signal.workId] = signal.workSubtype;
      }
      if (signal.authorId > 0) {
        workAuthors[signal.workId] = signal.authorId;
      }
    }

    // Discover co-occurrence synonym aliases (e.g. `bluearchive` -> `ブルーアーカイブ`)
    // and fold raw tag scores (overall + per-action heads) into canonical roots.
    final aliasToCanonical = buildTagAliasMap(
      workTags: workTags,
      dfMap: dfMap,
      rawTagScores: rawTagScores,
    );
    final canonicalTagScores = _foldCanonicalTags(
      rawTagScores,
      aliasToCanonical: aliasToCanonical,
      suppressedTags: suppressedTags,
      mutes: mutes,
    );
    final dwellEvidence = _normalizeHead(
      rawTags: _foldCanonicalTags(
        rawDwellTags,
        aliasToCanonical: aliasToCanonical,
        suppressedTags: suppressedTags,
        mutes: mutes,
      ),
      rawAuthors: rawDwellAuthors,
    );
    final bookmarkEvidence = _normalizeHead(
      rawTags: _foldCanonicalTags(
        rawBookmarkTags,
        aliasToCanonical: aliasToCanonical,
        suppressedTags: suppressedTags,
        mutes: mutes,
      ),
      rawAuthors: rawBookmarkAuthors,
    );
    final downloadEvidence = _normalizeHead(
      rawTags: _foldCanonicalTags(
        rawDownloadTags,
        aliasToCanonical: aliasToCanonical,
        suppressedTags: suppressedTags,
        mutes: mutes,
      ),
      rawAuthors: rawDownloadAuthors,
    );

    // Normalize top tags to (0, 1]. Generic stop-tags stay dampened in
    // [tagWeights] for scoring fallback but are excluded from user-facing
    // [topTags] so boilerplate like `イラスト` / `女の子` never pollutes the UI.
    final sortedTagEntries = canonicalTagScores.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final keptTags = sortedTagEntries.take(maxProfileTags).toList();
    final maxTagScore = keptTags.isEmpty ? 1.0 : keptTags.first.value;
    final topTags = <RankedTag>[];
    final tagWeights = <String, double>{};
    for (final entry in keptTags) {
      final norm = (entry.value / maxTagScore).clamp(0.0, 1.0);
      tagWeights[entry.key] = norm;
      if (!isGenericStopTag(entry.key)) {
        topTags.add(
          RankedTag(
            canonicalKey: entry.key,
            displayLabel: displayLabels[entry.key] ?? entry.key,
            weight: norm,
          ),
        );
      }
    }

    // Normalize top authors to (0, 1].
    final sortedAuthorEntries = rawAuthorScores.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final keptAuthors = sortedAuthorEntries.take(maxProfileAuthors).toList();
    final maxAuthorScore = keptAuthors.isEmpty ? 1.0 : keptAuthors.first.value;
    final topAuthors = <RankedAuthor>[];
    final authorWeights = <int, double>{};
    for (final entry in keptAuthors) {
      final norm = (entry.value / maxAuthorScore).clamp(0.0, 1.0);
      authorWeights[entry.key] = norm;
      topAuthors.add(
        RankedAuthor(
          authorId: entry.key,
          authorName: authorNames[entry.key] ?? '#${entry.key}',
          weight: norm,
        ),
      );
    }

    // Select distinct-author seeds per subtype for Out-of-Network retrieval.
    final illustSeeds = <SeedCandidate>[];
    final mangaSeeds = <SeedCandidate>[];
    for (final entry in workSeedScores.entries) {
      final workId = entry.key;
      if (dislikedWorkIds.contains(workId)) continue;
      if (mutes != null && mutes.isWorkMuted(workId)) continue;
      final authorId = workAuthors[workId] ?? 0;
      if (authorId > 0) {
        if (suppressedAuthors.contains(authorId)) continue;
        if (dislikedAuthorPenalties.containsKey(authorId)) continue;
        if (mutes != null && mutes.isUserMuted(authorId)) continue;
      }
      final subtype = workSubtypes[workId] ?? WorkSubtype.unknown;
      final seed = SeedCandidate(
        workId: workId,
        subtype: subtype,
        score: entry.value,
        authorId: authorId,
      );
      if (subtype == WorkSubtype.illust) {
        illustSeeds.add(seed);
      } else if (subtype == WorkSubtype.manga) {
        mangaSeeds.add(seed);
      }
    }

    return TasteProfile(
      positiveSignalCount: positiveSignalCount,
      topTags: topTags,
      tagWeights: tagWeights,
      topAuthors: topAuthors,
      authorWeights: authorWeights,
      dwellEvidence: dwellEvidence,
      bookmarkEvidence: bookmarkEvidence,
      downloadEvidence: downloadEvidence,
      dislikedWorkIds: dislikedWorkIds,
      dislikedTagPenalties: dislikedTagPenalties,
      dislikedAuthorPenalties: dislikedAuthorPenalties,
      seedsBySubtype: {
        WorkSubtype.illust: selectDiverseAuthorSeeds(
          illustSeeds,
          maxSeeds: maxSeedsPerSubtype,
        ),
        WorkSubtype.manga: selectDiverseAuthorSeeds(
          mangaSeeds,
          maxSeeds: maxSeedsPerSubtype,
        ),
      },
      tagDocumentFrequency: dfMap,
      observedWorkCount: observedWorkCount,
      aliasToCanonical: aliasToCanonical,
      positiveWorkIds: workTags.keys.toSet(),
    );
  }

  static Map<String, double> _foldCanonicalTags(
    Map<String, double> rawScores, {
    required Map<String, String> aliasToCanonical,
    required Set<String> suppressedTags,
    required MuteFilterSnapshot? mutes,
  }) {
    final folded = <String, double>{};
    for (final entry in rawScores.entries) {
      final root = aliasToCanonical[entry.key] ?? entry.key;
      if (suppressedTags.contains(root)) continue;
      if (mutes != null && mutes.isTagMuted(root)) continue;
      folded[root] = (folded[root] ?? 0.0) + entry.value;
    }
    return folded;
  }

  static ActionHeadEvidence _normalizeHead({
    required Map<String, double> rawTags,
    required Map<int, double> rawAuthors,
  }) {
    final sortedTags = rawTags.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final keptTags = sortedTags.take(maxProfileTags).toList();
    final maxTag = keptTags.isEmpty ? 1.0 : keptTags.first.value;
    final tagWeights = <String, double>{
      for (final entry in keptTags)
        entry.key: (entry.value / maxTag).clamp(0.0, 1.0),
    };

    final sortedAuthors = rawAuthors.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final keptAuthors = sortedAuthors.take(maxProfileAuthors).toList();
    final maxAuthor = keptAuthors.isEmpty ? 1.0 : keptAuthors.first.value;
    final authorWeights = <int, double>{
      for (final entry in keptAuthors)
        entry.key: (entry.value / maxAuthor).clamp(0.0, 1.0),
    };

    return ActionHeadEvidence(
      tagWeights: tagWeights,
      authorWeights: authorWeights,
    );
  }
}
