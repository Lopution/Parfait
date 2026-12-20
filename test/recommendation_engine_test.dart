import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/recommendation/recommendation_compute.dart';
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
    'profile_image_urls': {'medium': 'https://i.pximg.net/u/$authorId.jpg'},
  };
  json['tags'] = [
    for (final (name, translated) in tags)
      {'name': name, 'translated_name': ?translated},
  ];
  json['create_date'] = createDate;
  return parseIllust(json);
}

typedef _Ranked = ({
  List<ScoredCandidate> selected,
  List<ScoredCandidate> remaining,
});

final _now = DateTime.utc(2026, 12, 3, 12);

RecommendationCandidate _cand(
  int id, {
  int authorId = 99,
  List<String> tags = const [],
  CandidateSource source = CandidateSource.officialRecommended,
  int relatedHitCount = 0,
  int totalBookmarks = 120,
  int totalView = 1000,
}) => RecommendationCandidate(
  entity: _work(
    id,
    authorId: authorId,
    tags: [for (final t in tags) (t, null)],
    totalBookmarks: totalBookmarks,
    totalView: totalView,
  ),
  source: source,
  relatedHitCount: relatedHitCount,
);

void main() {
  final now = _now;

  group('dwellWeightForDuration', () {
    test('tiers foreground dwell weights and ignores taps under 2 seconds', () {
      expect(dwellWeightForDuration(const Duration(milliseconds: 1999)), 0.0);
      expect(dwellWeightForDuration(const Duration(seconds: 5)), 0.4);
      expect(dwellWeightForDuration(const Duration(seconds: 15)), 1.0);
      expect(
        dwellWeightForDuration(const Duration(seconds: 60)),
        greaterThan(1.0),
      );
    });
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
          _cand(999, authorId: 100, tags: const ['cyberpunk']),
          // Four works by the same top author to verify author diversity decay.
          for (var i = 1; i <= 4; i++)
            _cand(i, authorId: 100, tags: const ['cyberpunk']),
          // Strong matches by two other authors.
          _cand(
            10,
            authorId: 200,
            tags: const ['cyberpunk', 'mecha'],
            source: CandidateSource.relatedSeed,
          ),
          _cand(12, authorId: 202, tags: const ['cyberpunk', 'mecha']),
          // Recently viewed match (should be strongly demoted).
          _cand(11, authorId: 201, tags: const ['cyberpunk']),
          // Out-of-bubble high-quality explore candidates.
          for (var i = 20; i < 25; i++)
            _cand(
              i,
              authorId: 300 + i,
              tags: ['watercolor_$i'],
              totalBookmarks: 4000,
              totalView: 18000,
            ),
        ];

        _Ranked rankWith(ExplorationTilt tilt) => RecommendationScorer.rank(
          candidates,
          profile: warmProfile(),
          tilt: tilt,
          now: now,
          pageSize: 8,
          recentViewedIds: const {11},
        );
        final balanced = rankWith(ExplorationTilt.balanced);
        final explore = rankWith(ExplorationTilt.explore);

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

        int exploreCount(_Ranked page) => page.selected
            .where((s) => s.reason == RecommendationReasonKind.explorePick)
            .length;
        expect(exploreCount(explore), greaterThan(exploreCount(balanced)));
      },
    );

    test(
      'negative diversity decay demotes repeated tags/authors symmetrically',
      () {
        // All works have negative rawScore (e.g. recently viewed + blur-muted).
        final candidates = [
          for (var i = 1; i <= 3; i++)
            _cand(i, authorId: 500, tags: const ['gore']),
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
      'skip evidence, multi-head predictions, CF co-occurrence and OON tilt follow X pipeline',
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
        final skipEvidence = buildSkipEvidence(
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

        // Multi-head predictions surfaced through RecommendationScorer.rank.
        final rankedHeads = RecommendationScorer.rank(
          [
            _cand(1, authorId: 10, tags: const ['bookmarked_tag']),
            _cand(2, authorId: 20, tags: const ['downloaded_tag']),
            _cand(
              3,
              authorId: 700,
              tags: const ['disliked_tag', 'ignored_theme'],
            ),
          ],
          profile: profile,
          tilt: ExplorationTilt.focused,
          now: now,
          pageSize: 3,
          skipEvidence: skipEvidence,
        );
        final byId = {
          for (final s in rankedHeads.selected) s.candidate.entity.id: s,
        };
        final bmPred = byId[1]!.predictions!;
        final dlPred = byId[2]!.predictions!;
        final negPred = byId[3]!.predictions!;

        expect(bmPred.pBookmark, inExclusiveRange(0.0, 1.0));
        expect(dlPred.pDownload, inExclusiveRange(0.0, 1.0));
        expect(negPred.pNegative, inExclusiveRange(0.0, 1.0));
        expect(bmPred.pBookmark, greaterThan(dlPred.pBookmark));
        expect(dlPred.pDownload, greaterThan(bmPred.pDownload));
        expect(negPred.pNegative, greaterThan(bmPred.pNegative * 5));

        // Multi-seed CF co-occurrence: 3-seed endorsement beats 1-seed match.
        final cfRanked = RecommendationScorer.rank(
          [
            _cand(
              10,
              authorId: 1,
              tags: const ['unseen'],
              source: CandidateSource.relatedSeed,
              relatedHitCount: 1,
            ),
            _cand(
              11,
              authorId: 2,
              tags: const ['unseen'],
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
          _cand(
            20,
            authorId: 30,
            tags: const ['other'],
            source: CandidateSource.inNetworkFollow,
          ),
          _cand(21, authorId: 31, tags: const ['other']),
        ];
        _Ranked rankOon(ExplorationTilt tilt) => RecommendationScorer.rank(
          oonPair,
          profile: TasteProfile.empty,
          tilt: tilt,
          now: now,
          pageSize: 2,
        );
        final focusedOon = rankOon(ExplorationTilt.focused);
        final exploreOon = rankOon(ExplorationTilt.explore);
        expect(focusedOon.selected.first.candidate.entity.id, 20);
        expect(
          focusedOon.selected.first.reason,
          RecommendationReasonKind.inNetworkFollow,
        );
        expect(exploreOon.selected.first.candidate.entity.id, 21);
      },
    );
  });
}
