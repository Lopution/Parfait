import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/network/data_worker.dart';
import 'package:parfait/core/recommendation/recommendation_compute.dart';
import 'package:parfait/core/recommendation/recommendation_models.dart';
import 'package:parfait/core/recommendation/recommendation_scorer.dart';
import 'package:parfait/core/recommendation/taste_profile_engine.dart';

import 'helpers/illust_fixtures.dart';

IllustEntity _illust({
  required int id,
  required int authorId,
  required List<String> tags,
}) {
  final json = illustJson(id, totalBookmarks: 500, totalView: 2000);
  json['user'] = {
    'id': authorId,
    'name': 'artist-$authorId',
    'account': 'artist_$authorId',
    'profile_image_urls': {'medium': 'https://i.pximg.net/u/$authorId.jpg'},
  };
  json['tags'] = [
    for (final t in tags) {'name': t},
  ];
  json['create_date'] = '2023-11-14T00:00:00+09:00';
  return parseIllust(json);
}

void main() {
  test(
    'IsolateDataWorker routes recommend tasks to async Rust spawn_blocking with sync parity',
    () async {
      final worker = IsolateDataWorker(debugName: 'rec-async-parity');
      addTearDown(worker.close);

      final now = DateTime.fromMicrosecondsSinceEpoch(
        1700000000000000,
        isUtc: true,
      );
      final profile = TasteProfile(
        positiveSignalCount: 6,
        tagWeights: const {'cyberpunk': 1.0, 'original': 0.2},
        authorWeights: const {11: 1.0},
        positiveWorkIds: const {101, 102, 103, 104, 105, 106},
      );
      final impressions = [
        for (var i = 1; i <= 4; i++)
          ImpressionRecord(
            workId: 500 + i,
            showCount: 2,
            authorId: 99,
            tags: const ['mecha'],
          ),
      ];
      final fold = TagFoldTable();

      final syncSkip = buildSkipEvidence(
        impressions: impressions,
        engagedWorkIds: profile.positiveWorkIds,
        profile: profile,
        tagFold: fold,
      );
      final asyncSkip = await runBuildSkipEvidence(worker, (
        impressions: impressions,
        recentViewedIds: const {},
        profile: profile,
        tagFold: fold,
      ));
      expect(asyncSkip.authorSkipRates[99], greaterThan(0.0));
      expect(asyncSkip.authorSkipRates, syncSkip.authorSkipRates);

      final candidates = [
        RecommendationCandidate(
          entity: _illust(id: 901, authorId: 11, tags: const ['cyberpunk']),
          source: CandidateSource.officialRecommended,
        ),
        RecommendationCandidate(
          entity: _illust(id: 902, authorId: 99, tags: const ['mecha']),
          source: CandidateSource.officialRecommended,
        ),
      ];
      final syncRank = RecommendationScorer.rank(
        candidates,
        profile: profile,
        tilt: ExplorationTilt.balanced,
        now: now,
        pageSize: 2,
        skipEvidence: syncSkip,
        tagFold: fold,
      );
      final asyncRank = await runRankRecommendationCandidates(worker, (
        candidates: candidates,
        profile: profile,
        tilt: ExplorationTilt.balanced,
        now: now,
        pageSize: 2,
        recentViewedIds: const {},
        recentImpressionCounts: const {},
        skipEvidence: asyncSkip,
        followedAuthorIds: const {},
        blurMutes: null,
        tagFold: fold,
      ));
      expect(
        asyncRank.selected.map((s) => s.candidate.entity.id).toList(),
        syncRank.selected.map((s) => s.candidate.entity.id).toList(),
      );
      expect(asyncRank.selected.first.candidate.entity.id, 901);
      expect(
        asyncRank.selected.first.finalScore,
        closeTo(syncRank.selected.first.finalScore, 1e-12),
      );
    },
  );
}
