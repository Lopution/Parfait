import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/network/data_worker.dart';
import 'package:parfait/core/recommendation/action_probability_model.dart';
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
      final signals = [
        for (var i = 1; i <= 6; i++)
          RecommendationSignal(
            accountId: 'acc',
            contentType: RecommendationContentType.illust,
            workSubtype: WorkSubtype.illust,
            workId: 100 + i,
            authorId: 10 + i,
            authorName: 'artist-$i',
            signalKind: RecommendationSignalKind.bookmark,
            weight: 3.0,
            tags: const ['cyberpunk', 'original'],
            occurredAt: now.subtract(Duration(seconds: i)),
          ),
      ];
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
      const mutes = MuteFilterSnapshot();

      final syncProfile = TasteProfileEngine.buildProfile(
        signals: signals,
        softDislikes: const [],
        suppressions: const [],
        now: now,
        tagFold: fold,
        mutes: mutes,
      );
      final asyncProfile = await runBuildTasteProfile(worker, (
        signals: signals,
        softDislikes: const [],
        suppressions: const [],
        now: now,
        tagFold: fold,
        mutes: mutes,
      ));
      expect(asyncProfile.positiveSignalCount, syncProfile.positiveSignalCount);
      expect(asyncProfile.tagWeights, syncProfile.tagWeights);

      final both = await runBuildProfileAndSkipEvidence(worker, (
        signals: signals,
        softDislikes: const [],
        suppressions: const [],
        impressions: impressions,
        recentViewedIds: const {},
        now: now,
        tagFold: fold,
        mutes: mutes,
      ));
      final syncSkip = NegativeSkipEvidence.fromImpressions(
        impressions: impressions,
        engagedWorkIds: syncProfile.positiveWorkIds,
        profile: syncProfile,
        tagFold: fold,
      );
      expect(both.skipEvidence.authorSkipRates, syncSkip.authorSkipRates);

      final asyncSkip = await runBuildSkipEvidence(worker, (
        impressions: impressions,
        recentViewedIds: const {},
        profile: asyncProfile,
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
        profile: syncProfile,
        tilt: ExplorationTilt.balanced,
        now: now,
        pageSize: 2,
        skipEvidence: syncSkip,
        tagFold: fold,
      );
      final asyncRank = await runRankRecommendationCandidates(worker, (
        candidates: candidates,
        profile: asyncProfile,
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
