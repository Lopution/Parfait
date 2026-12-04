import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/recommendation/action_probability_model.dart';
import 'package:parfait/core/recommendation/recommendation_models.dart';
import 'package:parfait/core/recommendation/recommendation_scorer.dart';
import 'package:parfait/core/recommendation/taste_profile_engine.dart';

import 'helpers/illust_fixtures.dart';

IllustEntity _work(
  int id, {
  int authorId = 99,
  String authorName = 'author',
  List<(String, String?)> tags = const [('風景', 'scenery')],
  int totalBookmarks = 120,
  int totalView = 1000,
  String createDate = '2026-12-01T10:00:00Z',
  String type = 'illust',
}) {
  final json = illustJson(
    id,
    type: type,
    totalBookmarks: totalBookmarks,
    totalView: totalView,
  );
  json['user'] = {
    'id': authorId,
    'name': authorName,
    'account': 'u$authorId',
    'profile_image_urls': {'medium': 'https://i.pximg.net/u$authorId.jpg'},
  };
  json['tags'] = [
    for (final (name, translated) in tags)
      {'name': name, 'translated_name': ?translated},
  ];
  json['create_date'] = createDate;
  return parseIllust(json);
}

void main() {
  final now = DateTime.utc(2026, 12, 3, 12);

  group('TasteProfileEngine', () {
    test(
      'tiers dwell weights, dampens stop-tags and folds translated tags',
      () {
        expect(dwellWeightForDuration(const Duration(milliseconds: 1999)), 0.0);
        expect(dwellWeightForDuration(const Duration(seconds: 5)), 0.4);
        expect(dwellWeightForDuration(const Duration(seconds: 15)), 1.0);
        expect(
          dwellWeightForDuration(const Duration(seconds: 60)),
          greaterThan(1.0),
        );

        expect(isGenericStopTag('10000users入り'), isTrue);
        expect(isGenericStopTag('オリジナル'), isTrue);
        expect(isGenericStopTag('原创'), isTrue);
        expect(isGenericStopTag('девушка'), isTrue);
        expect(isGenericStopTag('初音ミク'), isFalse);

        final fold = TagFoldTable()
          ..observeEntities([
            _work(1, tags: const [('初音ミク', '初音未来'), ('オリジナル', '原创')]),
          ]);
        final profile = TasteProfileEngine.buildProfile(
          signals: [
            RecommendationSignal(
              accountId: 'a1',
              contentType: RecommendationContentType.illust,
              workSubtype: WorkSubtype.illust,
              workId: 1,
              authorId: 10,
              authorName: 'Alice',
              signalKind: RecommendationSignalKind.bookmark,
              weight: 3.0,
              // Legacy history-style mixed raw + translated tags.
              tags: const ['初音ミク', '初音未来', '10000users入り', 'オリジナル'],
              occurredAt: now.subtract(const Duration(days: 1)),
            ),
            RecommendationSignal(
              accountId: 'a1',
              contentType: RecommendationContentType.illust,
              workSubtype: WorkSubtype.manga,
              workId: 2,
              authorId: 0, // Legacy null author_id fallback
              authorName: '',
              signalKind: RecommendationSignalKind.dwell,
              weight: 1.0,
              tags: const ['サイバーパンク'],
              occurredAt: now.subtract(const Duration(days: 22)),
            ),
          ],
          softDislikes: const [],
          suppressions: const [],
          now: now,
          tagFold: fold,
        );

        // Translated '初音未来' folds into '初音ミク' without creating a second tag.
        final keys = [for (final t in profile.topTags) t.canonicalKey];
        expect(keys, contains('初音ミク'));
        expect(keys, isNot(contains('初音未来')));
        expect(
          profile.tagWeights['初音ミク']!,
          greaterThan(profile.tagWeights['オリジナル']! * 5),
        );
        // Author id 0 is excluded; Alice is kept.
        expect(profile.authorWeights.keys, [10]);
        // Subtype seeds separate illust vs manga.
        expect(
          profile.seedsBySubtype[WorkSubtype.illust]!.map((s) => s.workId),
          [1],
        );
        expect(
          profile.seedsBySubtype[WorkSubtype.manga]!.map((s) => s.workId),
          [2],
        );
      },
    );

    test('respects suppressions and decays older signals', () {
      final profile = TasteProfileEngine.buildProfile(
        signals: [
          RecommendationSignal(
            accountId: 'a1',
            contentType: RecommendationContentType.illust,
            workSubtype: WorkSubtype.illust,
            workId: 1,
            authorId: 11,
            authorName: 'Recent',
            signalKind: RecommendationSignalKind.bookmark,
            weight: 3.0,
            tags: const ['recent_tag', 'suppressed_tag'],
            occurredAt: now.subtract(const Duration(days: 1)),
          ),
          RecommendationSignal(
            accountId: 'a1',
            contentType: RecommendationContentType.illust,
            workSubtype: WorkSubtype.illust,
            workId: 2,
            authorId: 12,
            authorName: 'Stale',
            signalKind: RecommendationSignalKind.bookmark,
            weight: 3.0,
            tags: const ['stale_tag'],
            occurredAt: now.subtract(const Duration(days: 42)),
          ),
        ],
        softDislikes: const [],
        suppressions: [
          ProfileSuppression(
            contentType: RecommendationContentType.illust,
            targetKind: ProfileSuppressionKind.tag,
            targetKey: 'suppressed_tag',
            displayLabel: 'suppressed_tag',
            createdAt: now,
          ),
          ProfileSuppression(
            contentType: RecommendationContentType.illust,
            targetKind: ProfileSuppressionKind.author,
            targetKey: '11',
            displayLabel: 'Recent',
            createdAt: now,
          ),
        ],
        now: now,
      );

      expect(profile.tagWeights.containsKey('suppressed_tag'), isFalse);
      expect(profile.authorWeights.containsKey(11), isFalse);
      expect(
        profile.tagWeights['recent_tag']!,
        greaterThan(profile.tagWeights['stale_tag']! * 3),
      );
    });

    test(
      'folds co-occurring aliases, excludes stop-tags from topTags, separates action heads and diversifies author seeds',
      () {
        final profile = TasteProfileEngine.buildProfile(
          signals: [
            // Same author 11 has two top bookmark signals -> seed picker must
            // spread distinct authors before repeating author 11.
            for (var i = 1; i <= 2; i++)
              RecommendationSignal(
                accountId: 'a1',
                contentType: RecommendationContentType.illust,
                workSubtype: WorkSubtype.illust,
                workId: i,
                authorId: 11,
                authorName: 'BA11',
                signalKind: RecommendationSignalKind.bookmark,
                weight: 3.0,
                tags: const ['ブルーアーカイブ', 'ブルアカ', 'BlueArchive', 'イラスト', '女の子'],
                occurredAt: now.subtract(Duration(hours: i)),
              ),
            RecommendationSignal(
              accountId: 'a1',
              contentType: RecommendationContentType.illust,
              workSubtype: WorkSubtype.illust,
              workId: 3,
              authorId: 12,
              authorName: 'BA12',
              signalKind: RecommendationSignalKind.bookmark,
              weight: 2.5,
              tags: const ['ブルーアーカイブ', 'ブルアカ', 'BlueArchive'],
              occurredAt: now.subtract(const Duration(hours: 3)),
            ),
            RecommendationSignal(
              accountId: 'a1',
              contentType: RecommendationContentType.illust,
              workSubtype: WorkSubtype.illust,
              workId: 4,
              authorId: 21,
              authorName: 'DLArtist',
              signalKind: RecommendationSignalKind.download,
              weight: 2.5,
              tags: const ['夕焼け', '風景画'],
              occurredAt: now.subtract(const Duration(hours: 4)),
            ),
          ],
          softDislikes: const [],
          suppressions: const [],
          now: now,
        );

        final topKeys = [for (final t in profile.topTags) t.canonicalKey];
        // Boilerplate stop-tags never clutter user-facing topTags.
        expect(topKeys, isNot(contains('イラスト')));
        expect(topKeys, isNot(contains('女の子')));
        // Bilingual/abbreviated synonyms collapse into one canonical root.
        final baMatches = topKeys.where(
          (k) => k == 'ブルーアーカイブ' || k == 'ブルアカ' || k == 'bluearchive',
        );
        expect(baMatches.length, 1);

        // Per-action heads track bookmark vs download evidence separately.
        final baRoot = baMatches.single;
        expect(
          profile.bookmarkEvidence.tagWeights[baRoot] ?? 0,
          greaterThan(profile.bookmarkEvidence.tagWeights['夕焼け'] ?? 0),
        );
        expect(
          profile.downloadEvidence.tagWeights['夕焼け'] ?? 0,
          greaterThan(profile.downloadEvidence.tagWeights[baRoot] ?? 0),
        );
        expect(profile.downloadEvidence.authorWeights[21], 1.0);
        expect(profile.bookmarkEvidence.authorWeights[11], 1.0);

        // First three seeds cover all three distinct authors before repeating 11.
        final topSeeds = profile.seedsBySubtype[WorkSubtype.illust]!;
        expect(topSeeds.length, 4);
        expect(topSeeds.take(3).map((s) => s.authorId).toSet(), {11, 12, 21});
      },
    );
  });

  group('RecommendationScorer', () {
    TasteProfile warmProfile() => TasteProfile(
      positiveSignalCount: 10,
      tagWeights: const {'cyberpunk': 1.0, 'mecha': 0.8},
      authorWeights: const {100: 0.9},
      dislikedWorkIds: const {999},
      dislikedTagPenalties: const {'gore': 1.5},
      dislikedAuthorPenalties: const {500: 1.5},
    );

    test(
      'applies author diversity, seen suppression, dislikes and explore slots',
      () {
        final candidates = [
          // Hard-excluded disliked work.
          RecommendationCandidate(
            entity: _work(
              999,
              authorId: 100,
              tags: const [('cyberpunk', null)],
            ),
            source: CandidateSource.officialRecommended,
          ),
          // Four works by the same top author to verify author diversity decay.
          for (var i = 1; i <= 4; i++)
            RecommendationCandidate(
              entity: _work(
                i,
                authorId: 100,
                tags: const [('cyberpunk', null)],
              ),
              source: CandidateSource.officialRecommended,
            ),
          // Strong matches by two other authors.
          RecommendationCandidate(
            entity: _work(
              10,
              authorId: 200,
              tags: const [('cyberpunk', null), ('mecha', null)],
            ),
            source: CandidateSource.relatedSeed,
          ),
          RecommendationCandidate(
            entity: _work(
              12,
              authorId: 202,
              tags: const [('cyberpunk', null), ('mecha', null)],
            ),
            source: CandidateSource.officialRecommended,
          ),
          // Recently viewed match (should be strongly demoted).
          RecommendationCandidate(
            entity: _work(11, authorId: 201, tags: const [('cyberpunk', null)]),
            source: CandidateSource.officialRecommended,
          ),
          // Out-of-bubble high-quality explore candidates.
          for (var i = 20; i < 25; i++)
            RecommendationCandidate(
              entity: _work(
                i,
                authorId: 300 + i,
                tags: [('watercolor_$i', null)],
                totalBookmarks: 4000,
                totalView: 18000,
              ),
              source: CandidateSource.officialRecommended,
            ),
        ];

        final balanced = RecommendationScorer.rank(
          candidates,
          profile: warmProfile(),
          tilt: ExplorationTilt.balanced,
          now: now,
          pageSize: 8,
          recentViewedIds: const {11},
        );
        final explore = RecommendationScorer.rank(
          candidates,
          profile: warmProfile(),
          tilt: ExplorationTilt.explore,
          now: now,
          pageSize: 8,
          recentViewedIds: const {11},
        );

        final ids = [for (final s in balanced.selected) s.candidate.entity.id];
        expect(ids, isNot(contains(999)));
        // Author 100 should not sweep the top 3 consecutive slots.
        final top3Authors = [
          for (final s in balanced.selected.take(3)) s.candidate.entity.user.id,
        ];
        expect(top3Authors.where((a) => a == 100).length, lessThanOrEqualTo(1));
        // Recently viewed work 11 must not outrank fresh unseen matches.
        expect(
          ids.indexOf(10),
          lessThan(ids.contains(11) ? ids.indexOf(11) : 99),
        );

        final balancedExploreCount = balanced.selected
            .where((s) => s.reason == RecommendationReasonKind.explorePick)
            .length;
        final exploreModeCount = explore.selected
            .where((s) => s.reason == RecommendationReasonKind.explorePick)
            .length;
        expect(exploreModeCount, greaterThan(balancedExploreCount));
      },
    );

    test(
      'negative diversity decay demotes repeated tags/authors symmetrically',
      () {
        // All works have negative rawScore (e.g. recently viewed + blur-muted).
        final candidates = [
          for (var i = 1; i <= 3; i++)
            RecommendationCandidate(
              entity: _work(i, authorId: 500, tags: const [('gore', null)]),
              source: CandidateSource.officialRecommended,
            ),
        ];
        final ranked = RecommendationScorer.rank(
          candidates,
          profile: warmProfile(),
          tilt: ExplorationTilt.focused,
          now: now,
          pageSize: 3,
          blurMutes: const MuteFilterSnapshot(tags: {'gore'}),
        );
        expect(ranked.selected.length, 3);
        expect(ranked.selected[0].finalScore, lessThan(0));
        // Subsequent repeated author/tag picks must score LOWER, never higher.
        expect(
          ranked.selected[1].finalScore,
          lessThan(ranked.selected[0].finalScore),
        );
        expect(
          ranked.selected[2].finalScore,
          lessThan(ranked.selected[1].finalScore),
        );
      },
    );

    test(
      'ActionProbabilityModel, OonScorer, AuthorDiversityScorer and implicit skip evidence follow X pipeline',
      () {
        final profile = TasteProfile(
          positiveSignalCount: 12,
          tagWeights: const {
            'bookmarked_tag': 1.0,
            'downloaded_tag': 0.9,
            'ignored_theme': 0.3,
          },
          authorWeights: const {10: 1.0, 20: 0.9},
          dwellEvidence: const ActionHeadEvidence(
            tagWeights: {'bookmarked_tag': 0.9, 'downloaded_tag': 0.9},
            authorWeights: {10: 0.9, 20: 0.9},
          ),
          bookmarkEvidence: const ActionHeadEvidence(
            tagWeights: {'bookmarked_tag': 1.0},
            authorWeights: {10: 1.0},
          ),
          downloadEvidence: const ActionHeadEvidence(
            tagWeights: {'downloaded_tag': 1.0},
            authorWeights: {20: 1.0},
          ),
          dislikedTagPenalties: const {'disliked_tag': 1.2},
          positiveWorkIds: const {1},
        );

        // Implicit CTR skip evidence feeds P(negative) for tags skipped >= 4 times.
        final skipEvidence = NegativeSkipEvidence.fromImpressions(
          impressions: [
            for (var i = 100; i < 105; i++)
              ImpressionRecord(
                workId: i,
                showCount: 1,
                authorId: 700,
                tags: const ['ignored_theme'],
              ),
          ],
          engagedWorkIds: const {1},
          profile: profile,
        );
        expect(skipEvidence.tagSkipRates['ignored_theme'] ?? 0, greaterThan(0));
        expect(skipEvidence.authorSkipRates[700] ?? 0, greaterThan(0));

        // Multi-head predictions: bounded in (0, 1) and head-specific.
        final bmPred = ActionProbabilityModel.predict(
          candidate: RecommendationCandidate(
            entity: _work(
              1,
              authorId: 10,
              tags: const [('bookmarked_tag', null)],
            ),
            source: CandidateSource.officialRecommended,
          ),
          canonicalTags: const ['bookmarked_tag'],
          profile: profile,
          skipEvidence: skipEvidence,
          followedAuthorIds: const {},
          dfMap: const {},
          corpusSize: 10,
          now: now,
        ).predictions;
        final dlPred = ActionProbabilityModel.predict(
          candidate: RecommendationCandidate(
            entity: _work(
              2,
              authorId: 20,
              tags: const [('downloaded_tag', null)],
            ),
            source: CandidateSource.officialRecommended,
          ),
          canonicalTags: const ['downloaded_tag'],
          profile: profile,
          skipEvidence: skipEvidence,
          followedAuthorIds: const {},
          dfMap: const {},
          corpusSize: 10,
          now: now,
        ).predictions;
        final negPred = ActionProbabilityModel.predict(
          candidate: RecommendationCandidate(
            entity: _work(
              3,
              authorId: 700,
              tags: const [('disliked_tag', null), ('ignored_theme', null)],
            ),
            source: CandidateSource.officialRecommended,
          ),
          canonicalTags: const ['disliked_tag', 'ignored_theme'],
          profile: profile,
          skipEvidence: skipEvidence,
          followedAuthorIds: const {},
          dfMap: const {},
          corpusSize: 10,
          now: now,
        ).predictions;

        expect(bmPred.pBookmark, inExclusiveRange(0.0, 1.0));
        expect(dlPred.pDownload, inExclusiveRange(0.0, 1.0));
        expect(negPred.pNegative, inExclusiveRange(0.0, 1.0));
        expect(bmPred.pBookmark, greaterThan(dlPred.pBookmark));
        expect(dlPred.pDownload, greaterThan(bmPred.pDownload));
        expect(negPred.pNegative, greaterThan(bmPred.pNegative * 5));

        // Multi-seed CF co-occurrence: 3-seed endorsement beats 1-seed match.
        final cfRanked = RecommendationScorer.rank(
          [
            RecommendationCandidate(
              entity: _work(10, authorId: 1, tags: const [('unseen', null)]),
              source: CandidateSource.relatedSeed,
              relatedHitCount: 1,
            ),
            RecommendationCandidate(
              entity: _work(11, authorId: 2, tags: const [('unseen', null)]),
              source: CandidateSource.relatedSeed,
              relatedHitCount: 3,
            ),
          ],
          profile: profile,
          tilt: ExplorationTilt.focused,
          now: now,
          pageSize: 2,
        );
        expect(cfRanked.selected.first.candidate.entity.id, 11);
        expect(cfRanked.selected.first.predictions, isNotNull);

        // OonScorer: focused favors In-Network follow; explore favors OON.
        final oonPair = [
          RecommendationCandidate(
            entity: _work(20, authorId: 30, tags: const [('other', null)]),
            source: CandidateSource.inNetworkFollow,
          ),
          RecommendationCandidate(
            entity: _work(21, authorId: 31, tags: const [('other', null)]),
            source: CandidateSource.officialRecommended,
          ),
        ];
        final focusedOon = RecommendationScorer.rank(
          oonPair,
          profile: TasteProfile.empty,
          tilt: ExplorationTilt.focused,
          now: now,
          pageSize: 2,
        );
        final exploreOon = RecommendationScorer.rank(
          oonPair,
          profile: TasteProfile.empty,
          tilt: ExplorationTilt.explore,
          now: now,
          pageSize: 2,
        );
        expect(focusedOon.selected.first.candidate.entity.id, 20);
        expect(
          focusedOon.selected.first.reason,
          RecommendationReasonKind.inNetworkFollow,
        );
        expect(exploreOon.selected.first.candidate.entity.id, 21);

        // AuthorDiversityScorer follows `(1 - floor) * decay^k + floor`.
        final base = 2.0;
        final k1 = RecommendationScorer.applyAuthorDiversity(
          base,
          priorCount: 1,
        );
        final k2 = RecommendationScorer.applyAuthorDiversity(
          base,
          priorCount: 2,
        );
        final k20 = RecommendationScorer.applyAuthorDiversity(
          base,
          priorCount: 20,
        );
        expect(k1, closeTo(base * (0.75 * 0.45 + 0.25), 1e-9));
        expect(k2, lessThan(k1));
        expect(k20, greaterThanOrEqualTo(base * 0.25));
      },
    );
  });
}
