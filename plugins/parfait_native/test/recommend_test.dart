import 'package:flutter_test/flutter_test.dart';
import 'package:parfait_native/parfait_native.dart';

void main() {
  setUpAll(() async {
    await ParfaitNative.init();
  });

  test('async spawn_blocking recommend endpoints match sync results', () async {
    const nowMicros = 1700000000000000;
    final signals = [
      for (var i = 1; i <= 6; i++)
        RecSignalDto(
          accountId: 'acc',
          contentType: RecContentTypeDto.illust,
          workSubtype: RecWorkSubtypeDto.illust,
          workId: 100 + i,
          authorId: 10 + i,
          authorName: 'artist-$i',
          signalKind: RecSignalKindDto.bookmark,
          weight: 3.0,
          tags: const ['cyberpunk', 'original'],
          occurredAtMicros: nowMicros - i * 1000000,
        ),
    ];
    final impressions = [
      for (var i = 1; i <= 4; i++)
        RecImpressionDto(
          workId: 500 + i,
          showCount: 2,
          authorId: 99,
          tags: const ['mecha'],
        ),
    ];

    final profileInput = RecBuildProfileInputDto(
      signals: signals,
      softDislikes: const [],
      suppressions: const [],
      nowMicros: nowMicros,
    );
    final syncProfile = recommendBuildTasteProfile(input: profileInput);
    final asyncProfile = await recommendBuildTasteProfileAsync(
      input: profileInput,
    );
    expect(asyncProfile.positiveSignalCount, syncProfile.positiveSignalCount);
    expect(asyncProfile.tagWeights, syncProfile.tagWeights);

    final bothInput = RecBuildProfileAndSkipInputDto(
      signals: signals,
      softDislikes: const [],
      suppressions: const [],
      impressions: impressions,
      recentViewedIds: Int64List.fromList(const []),
      nowMicros: nowMicros,
    );
    final syncBoth = recommendBuildProfileAndSkip(input: bothInput);
    final asyncBoth = await recommendBuildProfileAndSkipAsync(input: bothInput);
    expect(
      asyncBoth.skipEvidence.authorSkipRates,
      syncBoth.skipEvidence.authorSkipRates,
    );

    final skipInput = RecBuildSkipInputDto(
      impressions: impressions,
      engagedWorkIds: Int64List.fromList(const []),
      profile: asyncProfile,
    );
    final asyncSkip = await recommendBuildSkipEvidenceAsync(input: skipInput);
    expect(asyncSkip.authorSkipRates[99], greaterThan(0.0));

    final rankInput = RecRankInputDto(
      candidates: const [
        RecCandidateWorkDto(
          workId: 901,
          authorId: 11,
          authorIsFollowed: false,
          tags: ['cyberpunk'],
          totalBookmarks: 500,
          totalView: 2000,
          createDate: '2023-11-14T00:00:00+09:00',
          source: RecCandidateSourceDto.officialRecommended,
          relatedHitCount: 0,
        ),
        RecCandidateWorkDto(
          workId: 902,
          authorId: 99,
          authorIsFollowed: false,
          tags: ['mecha'],
          totalBookmarks: 500,
          totalView: 2000,
          createDate: '2023-11-14T00:00:00+09:00',
          source: RecCandidateSourceDto.officialRecommended,
          relatedHitCount: 0,
        ),
      ],
      profile: asyncProfile,
      tilt: RecExplorationTiltDto.balanced,
      nowMicros: nowMicros,
      pageSize: 2,
      recentViewedIds: Int64List.fromList(const []),
      recentImpressionCounts: const {},
      skipEvidence: asyncSkip,
      followedAuthorIds: Int64List.fromList(const []),
    );
    final syncRank = recommendRankCandidates(input: rankInput);
    final asyncRank = await recommendRankCandidatesAsync(input: rankInput);
    expect(asyncRank.selected.length, syncRank.selected.length);
    for (var i = 0; i < syncRank.selected.length; i++) {
      final a = asyncRank.selected[i];
      final s = syncRank.selected[i];
      expect(a.candidateIndex, s.candidateIndex);
      expect(a.rawScore, s.rawScore);
      expect(a.finalScore, s.finalScore);
      expect(a.reason, s.reason);
      expect(a.predictions, s.predictions);
      expect(a.matchedTags, s.matchedTags);
    }
    expect(asyncRank.selected.first.candidateIndex, 0);
  });
}
