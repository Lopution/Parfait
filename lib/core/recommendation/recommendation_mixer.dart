/// X-inspired Home Mixer fusing In-Network (`Thunder`: `/v2/illust/follow`)
/// and Out-of-Network (`Phoenix`: `/v1/illust/recommended` + `/v2/illust/related`)
/// candidate sources through `ActionProbabilityModel -> WeightedScorer ->
/// OonScorer -> AuthorDiversityScorer`, with local history bootstrap and
/// background multi-page bookmark warm-up.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../entity/illust_entity.dart';
import '../entity/illust_store.dart';
import '../history/history_models.dart';
import '../history/history_repository.dart';
import '../illust/recommended_repository.dart';
import '../illust/related_illust_repository.dart';
import '../log.dart';
import '../mute/mute_models.dart';
import '../mute/mute_predicate.dart';
import '../mute/mute_store.dart';
import '../network/api_error.dart';
import '../network/next_page_parser.dart';
import '../network/pixiv_http_client.dart';
import '../new/new_feed_models.dart';
import '../new/new_feed_repository.dart';
import '../paging/feed_request_context.dart';
import '../settings/local_block_filter.dart';
import '../settings/settings_controller.dart';
import '../user/follow_store.dart';
import 'action_probability_model.dart';
import 'recommendation_models.dart';
import 'recommendation_repository.dart';
import 'recommendation_scorer.dart';
import 'recommendation_warmup.dart';
import 'taste_profile_engine.dart';

/// Parsed synthetic cursor emitted by [RecommendationMixer].
typedef MixerCursor = ({int generation, int seq});

/// Strictly parses `rec:<generation>:<seq>` with positive integers.
MixerCursor? parseMixerCursor(String? raw) {
  if (raw == null) return null;
  final match = _mixerCursorPattern.firstMatch(raw);
  if (match == null) return null;
  final generation = int.tryParse(match.group(1)!);
  final seq = int.tryParse(match.group(2)!);
  if (generation == null || seq == null || generation < 0 || seq < 1) {
    return null;
  }
  return (generation: generation, seq: seq);
}

final RegExp _mixerCursorPattern = RegExp(r'^rec:(\d+):(\d+)$');

/// Stateful per-session candidate mixer owned by `recommendationMixerProvider`.
class RecommendationMixer {
  RecommendationMixer({
    required Ref ref,
    required RecommendationRepository repository,
    required TagFoldTable tagFold,
    DateTime Function()? now,
  }) : _ref = ref,
       _repository = repository,
       _tagFold = tagFold,
       _now = now ?? _defaultNow {
    _warmup = RecommendationWarmupCoordinator(
      ref: ref,
      repository: repository,
      tagFold: tagFold,
      now: _now,
    );
  }

  static DateTime _defaultNow() => clock.now();

  static const int pageTargetSize = 30;
  static const int minVisibleTarget = 24;
  static const int maxRefillHops = 3;
  static const int poolTopUpThreshold = 45;
  static const int maxCandidatePoolSize = 150;
  static const int maxRemainingPoolSize = 90;
  static const int maxInNetworkFetchesPerGeneration = 2;
  static const int maxRelatedFetchesPerGeneration = 4;
  static const int maxCachedSeedsPerTopUp = 3;
  static const Duration inNetworkTimeout = Duration(seconds: 3);
  static const Duration relatedNetworkTimeout = Duration(seconds: 3);
  static const Duration relatedCircuitDuration = Duration(minutes: 10);
  static const NewFeedKey _inNetworkKey = NewFeedKey(
    scope: NewFeedScope.following,
    type: NewFeedType.illust,
  );

  final Ref _ref;
  final RecommendationRepository _repository;
  final TagFoldTable _tagFold;
  final DateTime Function() _now;
  late final RecommendationWarmupCoordinator _warmup;
  bool _disposed = false;

  final Map<(String, RecommendedContentType), _MixerSession> _sessions = {};
  final Map<String, DateTime> _relatedCircuitUntil = {};
  final Map<String, DateTime> _inNetworkCircuitUntil = {};

  /// Marks this mixer disposed so background cache/warmup writes stop.
  void dispose() {
    _disposed = true;
    _warmup.dispose();
    _sessions.clear();
  }

  /// Drops in-memory sessions and cancels warm-ups for [accountId] (or all).
  void resetSessions([String? accountId]) {
    _warmup.cancelAccount(accountId);
    accountId == null
        ? _sessions.clear()
        : _sessions.removeWhere((key, _) => key.$1 == accountId);
  }

  /// Fetches and ranks one personalized page for [contentType].
  Future<FeedPage> fetchPage({
    required FeedRequestContext context,
    required RecommendedContentType contentType,
    required ExplorationTilt tilt,
  }) async {
    final account = _ref.read(accountStoreProvider).value?.usableCurrent;
    final accountId = account?.id ?? context.accountId ?? '_guest';
    final subtype = contentType == RecommendedContentType.manga
        ? WorkSubtype.manga
        : WorkSubtype.illust;

    final sessionKey = (accountId, contentType);
    final session = _resolveSession(sessionKey: sessionKey, context: context);

    // On fresh page 1: fast local SQLite bootstrap from existing history +
    // watch-later (~20ms), plus non-blocking multi-page Pixiv bookmark warm-up
    // running concurrently in the background (never blocks page 1 rendering).
    if (context.cursor == null && account != null) {
      await _warmup.ensureLocalBootstrap(account.id);
      await _warmup.scheduleBookmarkWarmup(
        accountId: account.id,
        userId: account.userId,
      );
    }

    final now = _now();
    final settings = _ref.read(settingsProvider).value;
    final blockR18 = settings?.enableLocalBlockR18 ?? false;
    final blockAI = settings?.enableLocalBlockAI ?? false;
    final hideMuted = settings?.hideMuted ?? false;
    final effectiveMutes = _ref.read(effectiveMutesProvider);
    final hideMutes = hideMuted ? effectiveMutes : null;
    final blurMutes = hideMuted ? null : effectiveMutes;

    final (profile, recentViewedIds, impressionDetails) = account == null
        ? (TasteProfile.empty, const <int>{}, const <ImpressionRecord>[])
        : await _loadAccountContext(
            account.id,
            session: session,
            now: now,
            mutes: effectiveMutes,
          );
    final recentImpressions = {
      for (final item in impressionDetails) item.workId: item.showCount,
    };
    final skipEvidence = account == null
        ? NegativeSkipEvidence.empty
        : NegativeSkipEvidence.fromImpressions(
            impressions: impressionDetails,
            engagedWorkIds: {...profile.positiveWorkIds, ...recentViewedIds},
            profile: profile,
            tagFold: _tagFold,
          );

    // Capture IllustStore revision BEFORE network fetches (STORE-05).
    final illustStore = _ref.read(illustStoreProvider);
    final revision = illustStore.revisionNow();

    // Top up candidate pool from X-style dual networks in parallel:
    // 1. Free local rec_seed_cache hits from up to 3 distinct-author seeds.
    // 2. Concurrent Out-of-Network (/v1/illust/recommended + at most 1 uncached
    //    /v2/illust/related seed) and In-Network (/v2/illust/follow, fail-open).
    // 3. Bounded official-only refill hops if local filters thinned the pool.
    if (session.candidatePool.length < poolTopUpThreshold &&
        !session.officialExhausted) {
      final officialFuture = _ref
          .read(recommendedIllustRepositoryProvider)
          .fetchPage(
            session.officialNextCursor,
            contentType: recommendedIllustContentType(contentType),
            cancelToken: context.cancelToken,
          );
      final shouldFetchInNetwork =
          account != null &&
          !session.inNetworkExhausted &&
          session.inNetworkFetches < maxInNetworkFetchesPerGeneration &&
          !_isInNetworkCircuitOpen(account.id, now);
      final Future<NewIllustPage?> inNetworkFuture = shouldFetchInNetwork
          ? _fetchInNetworkPage(
              accountId: account.id,
              session: session,
              cancelToken: context.cancelToken,
              now: now,
            )
          : Future<NewIllustPage?>.value(null);

      int? networkSeedId;
      final relatedFuture = (account != null && tilt.relatedShare > 0)
          ? _prepareRelatedRecall(
              accountId: account.id,
              profile: profile,
              subtype: subtype,
              session: session,
              now: now,
              blockR18: blockR18,
              blockAI: blockAI,
              hideMutes: hideMutes,
              dislikedWorkIds: profile.dislikedWorkIds,
            ).then((seedId) {
              networkSeedId = seedId;
              return seedId == null
                  ? Future<List<IllustEntity>?>.value(null)
                  : _fetchRelatedSeedNetwork(
                      accountId: account.id,
                      seedWorkId: seedId,
                      session: session,
                      cancelToken: context.cancelToken,
                      now: now,
                    );
            })
          : Future<List<IllustEntity>?>.value(null);
      officialFuture.ignore();
      inNetworkFuture.ignore();
      relatedFuture.ignore();
      final officialPage = await officialFuture;
      final inNetworkPage = await inNetworkFuture;
      final relatedIllusts = await relatedFuture;
      if (context.cancelToken.isCancelled) {
        throw const ApiCancelled();
      }

      _tagFold.observeEntities(officialPage.illusts);
      _advanceOfficialCursor(session, officialPage.nextUrl);
      var filteredOut = _addCandidates(
        session: session,
        entities: officialPage.illusts,
        source: CandidateSource.officialRecommended,
        fromLocalCache: false,
        fetchRevision: revision,
        blockR18: blockR18,
        blockAI: blockAI,
        hideMutes: hideMutes,
        dislikedWorkIds: profile.dislikedWorkIds,
      );

      if (inNetworkPage != null) {
        _tagFold.observeEntities(inNetworkPage.illusts);
        _advanceInNetworkCursor(session, inNetworkPage.nextUrl);
        _addCandidates(
          session: session,
          entities: inNetworkPage.illusts.where(
            (e) => WorkSubtype.fromIllustType(e.type) == subtype,
          ),
          source: CandidateSource.inNetworkFollow,
          fromLocalCache: false,
          fetchRevision: revision,
          blockR18: blockR18,
          blockAI: blockAI,
          hideMutes: hideMutes,
          dislikedWorkIds: profile.dislikedWorkIds,
        );
      }

      if (relatedIllusts != null && networkSeedId != null) {
        _addCandidates(
          session: session,
          entities: relatedIllusts.where(
            (e) => WorkSubtype.fromIllustType(e.type) == subtype,
          ),
          source: CandidateSource.relatedSeed,
          fromLocalCache: false,
          fetchRevision: revision,
          blockR18: blockR18,
          blockAI: blockAI,
          hideMutes: hideMutes,
          dislikedWorkIds: profile.dislikedWorkIds,
          seedWorkId: networkSeedId,
        );
      }

      // Bounded refill hops on initial/refresh only; loadMore refills go
      // through PagedFeedController's PAGING-07-paced refill loop.
      for (
        var hop = 0;
        context.cursor == null &&
            filteredOut > 0 &&
            session.candidatePool.length < minVisibleTarget &&
            !session.officialExhausted &&
            !context.cancelToken.isCancelled &&
            hop < maxRefillHops;
        hop++
      ) {
        try {
          final refillRevision = illustStore.revisionNow();
          final refillPage = await _ref
              .read(recommendedIllustRepositoryProvider)
              .fetchPage(
                session.officialNextCursor,
                contentType: recommendedIllustContentType(contentType),
                cancelToken: context.cancelToken,
              );
          _tagFold.observeEntities(refillPage.illusts);
          _advanceOfficialCursor(session, refillPage.nextUrl);
          filteredOut += _addCandidates(
            session: session,
            entities: refillPage.illusts,
            source: CandidateSource.officialRecommended,
            fromLocalCache: false,
            fetchRevision: refillRevision,
            blockR18: blockR18,
            blockAI: blockAI,
            hideMutes: hideMutes,
            dislikedWorkIds: profile.dislikedWorkIds,
          );
        } on ApiCancelled {
          break;
        } on ApiError {
          // Keep what was already fetched; next loadMore resumes official cursor.
          break;
        }
      }
    }

    if (context.cancelToken.isCancelled) {
      throw const ApiCancelled();
    }

    // Read live FollowStore state (STORE-02).
    final followState = _ref.read(followStoreProvider);
    final followedAuthorIds = {
      for (final entry in followState.entries)
        if (entry.value.followed) entry.key,
    };

    // Fresh per-page ranking over the unranked candidate pool.
    final ranked = RecommendationScorer.rank(
      session.candidatePool.values,
      profile: profile,
      tilt: tilt,
      now: now,
      pageSize: pageTargetSize,
      recentViewedIds: recentViewedIds,
      recentImpressionCounts: recentImpressions,
      skipEvidence: skipEvidence,
      followedAuthorIds: followedAuthorIds,
      blurMutes: blurMutes,
      tagFold: _tagFold,
    );

    final pickedIds = <int>[];
    final pickedEntities = <IllustEntity>[];
    final freshByRevision = <IllustSnapshotRevision, List<IllustEntity>>{};
    final cachedToCommit = <IllustEntity>[];
    final incomingMap = <int, IllustEntity>{};

    for (final item in ranked.selected) {
      final candidate = item.candidate;
      final entity = candidate.entity;
      pickedIds.add(entity.id);
      pickedEntities.add(entity);
      incomingMap[entity.id] = entity;
      if (candidate.fromLocalCache || candidate.fetchRevision == null) {
        cachedToCommit.add(entity);
      } else {
        freshByRevision
            .putIfAbsent(candidate.fetchRevision!, () => <IllustEntity>[])
            .add(entity);
      }
    }

    final remainingCount = session.candidatePool.length - pickedIds.length;
    final hasMore = !session.officialExhausted || remainingCount > 0;
    final nextSeq = session.cursorSeq + 1;
    final nextCursor = hasMore ? 'rec:${context.generation}:$nextSeq' : null;

    return FeedPage(
      ids: pickedIds,
      nextCursor: nextCursor,
      incomingIllusts: incomingMap,
      commit: (_) {
        if (hasMore) {
          session.cursorSeq = math.max(session.cursorSeq, nextSeq);
        }
        for (final id in pickedIds) {
          session.emittedIds.add(id);
          session.candidatePool.remove(id);
        }
        if (session.candidatePool.length > maxRemainingPoolSize) {
          final keptIds = {
            for (final item in ranked.remaining.take(maxRemainingPoolSize))
              item.candidate.entity.id,
          };
          session.candidatePool.removeWhere((id, _) => !keptIds.contains(id));
        }
        // Fresh network entities commit under their original fetch-time
        // revision; cached entities merge with fromLocalCache: true (STORE-05).
        for (final entry in freshByRevision.entries) {
          illustStore.mergeAll(entry.value, snapshotRevision: entry.key);
        }
        if (cachedToCommit.isNotEmpty) {
          illustStore.mergeAll(cachedToCommit, fromLocalCache: true);
        }
        if (account != null && pickedEntities.isNotEmpty) {
          unawaited(
            _runQuietly(
              'impressions write',
              () => _repository.recordEntityImpressions(
                accountId: account.id,
                entities: pickedEntities,
              ),
            ),
          );
        }
      },
    );
  }

  _MixerSession _resolveSession({
    required (String, RecommendedContentType) sessionKey,
    required FeedRequestContext context,
  }) {
    if (context.cursor == null) {
      return _sessions[sessionKey] = _MixerSession(
        generation: context.generation,
      );
    }
    final parsed = parseMixerCursor(context.cursor);
    final existing = _sessions[sessionKey];
    if (existing != null && existing.generation == context.generation) {
      if (parsed != null &&
          parsed.generation == context.generation &&
          parsed.seq > existing.cursorSeq) {
        existing.cursorSeq = parsed.seq;
      }
      return existing;
    }
    return _sessions[sessionKey] = _MixerSession(
      generation: context.generation,
      cursorSeq: parsed?.seq ?? 1,
    );
  }

  void _advanceOfficialCursor(_MixerSession session, String? rawNextUrl) {
    NextPageRequest? parsed;
    if (rawNextUrl != null && rawNextUrl.isNotEmpty) {
      try {
        parsed = NextPageParser.parse(rawNextUrl);
      } on NextPageParseError {
        parsed = null;
      }
    }
    if (parsed == null || session.seenOfficialCursors.contains(rawNextUrl)) {
      session
        ..officialNextCursor = null
        ..officialExhausted = true;
      return;
    }
    session.seenOfficialCursors.add(rawNextUrl!);
    session.officialNextCursor = rawNextUrl;
  }

  void _advanceInNetworkCursor(_MixerSession session, String? rawNextUrl) {
    final valid =
        rawNextUrl != null &&
        rawNextUrl.isNotEmpty &&
        _ref
            .read(newFeedRepositoryProvider)
            .validateIllustCursor(_inNetworkKey, cursor: rawNextUrl);
    if (!valid || session.seenInNetworkCursors.contains(rawNextUrl)) {
      session
        ..inNetworkNextCursor = null
        ..inNetworkExhausted = true;
      return;
    }
    session.seenInNetworkCursors.add(rawNextUrl);
    session.inNetworkNextCursor = rawNextUrl;
  }

  Future<NewIllustPage?> _fetchInNetworkPage({
    required String accountId,
    required _MixerSession session,
    required CancelToken cancelToken,
    required DateTime now,
  }) async {
    session.inNetworkFetches++;
    try {
      return await _ref
          .read(newFeedRepositoryProvider)
          .fetchIllust(
            _inNetworkKey,
            cursor: session.inNetworkNextCursor,
            cancelToken: cancelToken,
          )
          .timeout(inNetworkTimeout);
    } on ApiCancelled {
      return null;
    } on TimeoutException {
      log(
        'recommendation in-network follow timed out after '
        '${inNetworkTimeout.inSeconds}s (fail-open)',
      );
      return null;
    } on ApiError catch (error) {
      if (error is ApiRateLimited ||
          (error is ApiHttpError && error.statusCode == 429)) {
        _inNetworkCircuitUntil[accountId] = now.add(relatedCircuitDuration);
      }
      log('recommendation in-network follow degraded fail-open: $error');
      return null;
    }
  }

  Future<(TasteProfile, Set<int>, List<ImpressionRecord>)> _loadAccountContext(
    String accountId, {
    required _MixerSession session,
    required DateTime now,
    required MuteFilterSnapshot mutes,
  }) async {
    final repoVersion = _repository.changeVersion;
    final cached =
        session.cachedRepoVersion == repoVersion &&
            identical(session.cachedMutes, mutes)
        ? session.cachedProfile
        : null;
    final historyFuture = _ref
        .read(historyRepositoryProvider)
        .recentContentIds(
          accountId: accountId,
          contentType: HistoryContentType.illust,
          since: now.toUtc().subtract(const Duration(days: 30)),
        );
    final impressionsFuture = _repository.loadRecentImpressionDetails(
      accountId: accountId,
    );
    if (cached != null) {
      final (viewed, impressions) = await (
        historyFuture,
        impressionsFuture,
      ).wait;
      return (cached, viewed, impressions);
    }
    final (signals, dislikes, suppressions, viewed, impressions) = await (
      _repository.loadRecentSignals(accountId: accountId),
      _repository.loadSoftDislikes(
        accountId: accountId,
        contentType: RecommendationContentType.illust,
      ),
      _repository.loadSuppressions(
        accountId: accountId,
        contentType: RecommendationContentType.illust,
      ),
      historyFuture,
      impressionsFuture,
    ).wait;
    final profile = TasteProfileEngine.buildProfile(
      signals: signals,
      softDislikes: dislikes,
      suppressions: suppressions,
      now: now,
      tagFold: _tagFold,
      mutes: mutes,
    );
    session
      ..cachedProfile = profile
      ..cachedMutes = mutes
      ..cachedRepoVersion = repoVersion;
    return (profile, viewed, impressions);
  }

  /// Ingests up to [maxCachedSeedsPerTopUp] unused diverse seeds already
  /// present in `rec_seed_cache` (zero API cost) and returns at most one
  /// uncached seed ID eligible for a live `/v2/illust/related` network fetch.
  Future<int?> _prepareRelatedRecall({
    required String accountId,
    required TasteProfile profile,
    required WorkSubtype subtype,
    required _MixerSession session,
    required DateTime now,
    required bool blockR18,
    required bool blockAI,
    required MuteFilterSnapshot? hideMutes,
    required Set<int> dislikedWorkIds,
  }) async {
    final seeds = profile.seedsBySubtype[subtype];
    if (seeds == null || seeds.isEmpty) return null;
    final canFetchNetwork =
        session.relatedFetches < maxRelatedFetchesPerGeneration &&
        !_isCircuitOpen(accountId, now);
    var cachedLoaded = 0;
    int? firstUncached;

    for (final seed in seeds) {
      if (session.usedSeeds.contains(seed.workId)) continue;
      final cached = await _repository.readSeedCache(
        accountId: accountId,
        seedWorkId: seed.workId,
      );
      if (cached != null) {
        session.usedSeeds.add(seed.workId);
        _tagFold.observeEntities(cached);
        _addCandidates(
          session: session,
          entities: cached.where(
            (e) => WorkSubtype.fromIllustType(e.type) == subtype,
          ),
          source: CandidateSource.relatedSeed,
          fromLocalCache: true,
          blockR18: blockR18,
          blockAI: blockAI,
          hideMutes: hideMutes,
          dislikedWorkIds: dislikedWorkIds,
          seedWorkId: seed.workId,
        );
        cachedLoaded++;
        if (cachedLoaded >= maxCachedSeedsPerTopUp) {
          // Cache already enriched this top-up; avoid extra network calls on
          // refresh when all top seeds are warm in rec_seed_cache.
          return null;
        }
      } else if (canFetchNetwork && firstUncached == null) {
        firstUncached = seed.workId;
        session.usedSeeds.add(seed.workId);
        // Stop scanning once we have our single network seed and at least one
        // cache check done; if a cached seed already satisfied this page, skip
        // firing an extra network request on top of it.
        if (cachedLoaded > 0) {
          session.usedSeeds.remove(seed.workId);
          return null;
        }
        return firstUncached;
      }
    }
    return firstUncached;
  }

  Future<List<IllustEntity>?> _fetchRelatedSeedNetwork({
    required String accountId,
    required int seedWorkId,
    required _MixerSession session,
    required CancelToken cancelToken,
    required DateTime now,
  }) async {
    session.relatedFetches++;
    try {
      final relatedPage = await _ref
          .read(relatedIllustRepositoryProvider)
          .fetchPage(seedWorkId, cancelToken: cancelToken)
          .timeout(relatedNetworkTimeout);
      _tagFold.observeEntities(relatedPage.illusts);
      // Cache raw response (including empty list) so sterile seeds do not
      // trigger repeated API calls on refresh.
      unawaited(
        _runQuietly(
          'seed cache write',
          () => _repository.writeSeedCache(
            accountId: accountId,
            seedWorkId: seedWorkId,
            illusts: relatedPage.illusts,
          ),
        ),
      );
      return relatedPage.illusts;
    } on ApiCancelled {
      return null;
    } on TimeoutException {
      log(
        'recommendation related seed $seedWorkId timed out after '
        '${relatedNetworkTimeout.inSeconds}s (fail-open)',
      );
      return null;
    } on ApiError catch (error) {
      if (error is ApiRateLimited ||
          (error is ApiHttpError && error.statusCode == 429)) {
        _relatedCircuitUntil[accountId] = now.add(relatedCircuitDuration);
      }
      log('recommendation related seed $seedWorkId degraded fail-open: $error');
      return null;
    }
  }

  int _addCandidates({
    required _MixerSession session,
    required Iterable<IllustEntity> entities,
    required CandidateSource source,
    required bool fromLocalCache,
    IllustSnapshotRevision? fetchRevision,
    required bool blockR18,
    required bool blockAI,
    required MuteFilterSnapshot? hideMutes,
    required Set<int> dislikedWorkIds,
    int? seedWorkId,
  }) {
    var filteredOut = 0;
    for (final entity in entities) {
      if (session.emittedIds.contains(entity.id)) continue;
      if (dislikedWorkIds.contains(entity.id)) {
        filteredOut++;
        continue;
      }
      if (isLocallyBlocked(entity, blockR18: blockR18, blockAI: blockAI)) {
        filteredOut++;
        continue;
      }
      if (hideMutes != null && muteHitFor(entity, hideMutes) != null) {
        filteredOut++;
        continue;
      }

      if (source == CandidateSource.relatedSeed && seedWorkId != null) {
        session.relatedSeedHits
            .putIfAbsent(entity.id, () => <int>{})
            .add(seedWorkId);
      }
      final hitCount = session.relatedSeedHits[entity.id]?.length ?? 0;

      final existing = session.candidatePool[entity.id];
      if (existing != null) {
        // Keep fresher network entity, preserve In-Network classification when
        // either source comes from Thunder (/v2/illust/follow), and accumulate
        // multi-seed collaborative hit counts.
        final useIncomingEntity = existing.fromLocalCache && !fromLocalCache;
        final mergedSource = existing.source.isInNetwork || source.isInNetwork
            ? CandidateSource.inNetworkFollow
            : existing.source;
        session.candidatePool[entity.id] = existing.copyWith(
          entity: useIncomingEntity ? entity : existing.entity,
          source: mergedSource,
          fromLocalCache: existing.fromLocalCache && fromLocalCache,
          relatedHitCount: hitCount,
          fetchRevision: useIncomingEntity
              ? fetchRevision
              : existing.fetchRevision,
        );
        continue;
      }
      if (session.candidatePool.length >= maxCandidatePoolSize) break;
      session.candidatePool[entity.id] = RecommendationCandidate(
        entity: entity,
        source: source,
        fromLocalCache: fromLocalCache,
        seedWorkId: seedWorkId,
        relatedHitCount: hitCount,
        fetchRevision: fromLocalCache ? null : fetchRevision,
      );
    }
    return filteredOut;
  }

  bool _isCircuitOpen(String accountId, DateTime now) =>
      _relatedCircuitUntil[accountId]?.isAfter(now) ?? false;

  bool _isInNetworkCircuitOpen(String accountId, DateTime now) =>
      _inNetworkCircuitUntil[accountId]?.isAfter(now) ?? false;

  Future<void> _runQuietly(String label, Future<void> Function() op) async {
    if (_disposed) return;
    try {
      await op();
    } on Object catch (error) {
      if (!_disposed) log('recommendation $label failed: $error');
    }
  }
}

class _MixerSession {
  _MixerSession({required this.generation, this.cursorSeq = 0});

  final int generation;
  int cursorSeq;
  String? officialNextCursor;
  bool officialExhausted = false;
  String? inNetworkNextCursor;
  bool inNetworkExhausted = false;
  int inNetworkFetches = 0;
  int relatedFetches = 0;
  final Set<String> seenOfficialCursors = {};
  final Set<String> seenInNetworkCursors = {};
  final Set<int> usedSeeds = {};
  final Set<int> emittedIds = {};
  final Map<int, Set<int>> relatedSeedHits = {};
  final Map<int, RecommendationCandidate> candidatePool = {};
  TasteProfile? cachedProfile;
  MuteFilterSnapshot? cachedMutes;
  int cachedRepoVersion = -1;
}
