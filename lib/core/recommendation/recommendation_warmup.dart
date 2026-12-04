/// Local cold-start bootstrap (`history.db` + `watchlater.db`) and non-blocking
/// multi-page bookmark warm-up coordinator for [RecommendationMixer].
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../bookmark/bookmark_models.dart';
import '../entity/illust_store.dart';
import '../history/history_repository.dart';
import '../log.dart';
import '../network/api_error.dart';
import '../network/next_page_parser.dart';
import '../network/pixiv_http_client.dart';
import '../settings/settings_controller.dart';
import '../user/user_repository.dart';
import '../watchlater/watch_later_store.dart';
import 'recommendation_models.dart';
import 'recommendation_repository.dart';
import 'taste_profile_engine.dart';

/// Coordinates fast one-time local history/watch-later bootstrap and
/// background multi-page Pixiv bookmark warm-up without blocking feed loads.
class RecommendationWarmupCoordinator {
  RecommendationWarmupCoordinator({
    required Ref ref,
    required RecommendationRepository repository,
    required TagFoldTable tagFold,
    required DateTime Function() now,
  }) : _ref = ref,
       _repository = repository,
       _tagFold = tagFold,
       _now = now;

  static const Duration warmupCooldown = Duration(days: 7);
  static const Duration warmupFailureBackoff = Duration(minutes: 10);
  static const Duration warmupPageTimeout = Duration(seconds: 8);
  static const int maxWarmupPages = 3;

  final Ref _ref;
  final RecommendationRepository _repository;
  final TagFoldTable _tagFold;
  final DateTime Function() _now;

  bool _disposed = false;
  final Map<String, Future<void>> _warmupInFlight = {};
  final Map<String, DateTime> _warmupFailureUntil = {};
  final List<CancelToken> _activeTokens = [];

  void dispose() {
    _disposed = true;
    for (final token in _activeTokens) {
      token.cancel();
    }
    _activeTokens.clear();
  }

  /// Runs a fast one-time local SQLite bootstrap from `history.db` and
  /// `watchlater.db` when [accountId] has not yet been rebuilt and holds fewer
  /// than 10 positive signals.
  Future<void> ensureLocalBootstrap(String accountId) async {
    if (_disposed) return;
    try {
      final meta = await _repository.readAccountMeta(accountId);
      if (meta.lastRebuiltAt != null) return;
      final existing = await _repository.loadRecentSignals(
        accountId: accountId,
        limit: 10,
      );
      if (existing.length >= 10) return;
      final history = _ref.read(historyRepositoryProvider);
      final watchLater = _ref.read(watchLaterRepositoryProvider);
      final illustStore = _ref.read(illustStoreProvider);
      await _repository.rebuildFromLocalSources(
        accountId: accountId,
        historyRepository: history,
        watchLaterRepository: watchLater,
        lookupEntity: illustStore.get,
      );
    } on Object catch (error) {
      if (!_disposed) {
        log('recommendation local bootstrap skipped: $error');
      }
    }
  }

  /// Schedules a non-blocking background warm-up fetching up to
  /// [maxWarmupPages] (~90 works) of the user's Pixiv bookmarks when fewer
  /// than 5 explicit bookmark signals exist and the 7-day cooldown has elapsed.
  Future<void> scheduleBookmarkWarmup({
    required String accountId,
    required int userId,
  }) async {
    if (_disposed || userId <= 0) return;
    if (_warmupInFlight.containsKey(accountId)) return;

    final now = _now();
    final backoffUntil = _warmupFailureUntil[accountId];
    if (backoffUntil != null && now.isBefore(backoffUntil)) return;

    final existing = await _repository.loadRecentSignals(
      accountId: accountId,
      limit: 60,
    );
    var bookmarkSignals = 0;
    for (final signal in existing) {
      if (signal.signalKind == RecommendationSignalKind.bookmark ||
          signal.signalKind == RecommendationSignalKind.bookmarkWarmup) {
        bookmarkSignals++;
      }
    }
    if (bookmarkSignals >= 5) return;

    final meta = await _repository.readAccountMeta(accountId);
    if (meta.bookmarkWarmupAt != null &&
        now.toUtc().difference(meta.bookmarkWarmupAt!) < warmupCooldown) {
      return;
    }

    final token = CancelToken();
    _activeTokens.add(token);
    final future = _runBookmarkWarmup(
      accountId: accountId,
      userId: userId,
      cancelToken: token,
    );
    _warmupInFlight[accountId] = future;
    unawaited(
      future.whenComplete(() {
        _activeTokens.remove(token);
        if (identical(_warmupInFlight[accountId], future)) {
          unawaited(_warmupInFlight.remove(accountId));
        }
      }),
    );
  }

  Future<void> _runBookmarkWarmup({
    required String accountId,
    required int userId,
    required CancelToken cancelToken,
  }) async {
    final defaultRestrict = _ref.read(defaultBookmarkRestrictProvider);
    final restrict = defaultRestrict == BookmarkRestrict.private
        ? UserRestrict.private
        : UserRestrict.public;
    final userRepo = _ref.read(userRepositoryProvider);
    final seenCursors = <String>{};
    String? cursor;
    var succeededPages = 0;

    try {
      for (var pageIdx = 0; pageIdx < maxWarmupPages; pageIdx++) {
        if (_disposed || cancelToken.isCancelled) return;
        final page = await userRepo
            .fetchBookmarks(
              userId,
              restrict: restrict,
              cursor: cursor,
              cancelToken: cancelToken,
            )
            .timeout(warmupPageTimeout);
        if (_disposed || cancelToken.isCancelled) return;
        _tagFold.observeEntities(page.illusts);
        final now = _now();
        for (final entity in page.illusts) {
          if (_disposed) return;
          await _repository.recordSignal(
            RecommendationSignal(
              accountId: accountId,
              contentType: RecommendationContentType.illust,
              workSubtype: WorkSubtype.fromIllustType(entity.type),
              workId: entity.id,
              authorId: entity.user.id,
              authorName: entity.user.name,
              signalKind: RecommendationSignalKind.bookmarkWarmup,
              weight: RecommendationSignalKind.bookmarkWarmup.baseWeight,
              tags: [for (final t in entity.tags) t.name],
              occurredAt: now,
            ),
          );
        }
        succeededPages++;
        // Persist 7-day cooldown as soon as page 1 succeeds.
        if (succeededPages == 1 && !_disposed) {
          await _repository.markBookmarkWarmup(accountId);
        }
        final next = page.nextUrl;
        if (next == null || next.isEmpty) break;
        if (NextPageParser.parse(next) == null || !seenCursors.add(next)) {
          break;
        }
        cursor = next;
      }
    } on ApiCancelled {
      // Cancelled on dispose; do not mark backoff.
    } on Object catch (error) {
      if (!_disposed && succeededPages == 0) {
        _warmupFailureUntil[accountId] = _now().add(warmupFailureBackoff);
        log('recommendation cold-start bookmark warmup skipped: $error');
      }
    }
  }
}
