/// Non-blocking signal ingestion bridge feeding `recommendation.db` from local
/// browsing dwell time, bookmarks, watch-later, and downloads (`STORE-13`).
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../entity/illust_entity.dart';
import '../entity/illust_store.dart';
import '../history/history_models.dart';
import '../history/history_repository.dart';
import '../log.dart';
import 'recommendation_models.dart';
import 'recommendation_repository.dart';
import 'taste_profile_engine.dart';

/// Listens to local history commits/clears and exposes best-effort,
/// non-throwing helpers for bookmark, watch-later, and download hooks.
class RecommendationSignalBridge {
  RecommendationSignalBridge({
    required Ref ref,
    required RecommendationRepository repository,
    required HistoryRepository historyRepository,
    required TagFoldTable tagFold,
    DateTime Function()? now,
  }) : _ref = ref,
       _repository = repository,
       _tagFold = tagFold,
       _now = now ?? _defaultNow {
    _viewSub = historyRepository.viewCommits.listen(_onHistoryViewCommitted);
    _clearSub = historyRepository.accountClears.listen(_onHistoryCleared);
  }

  static DateTime _defaultNow() => clock.now();

  final Ref _ref;
  final RecommendationRepository _repository;
  final TagFoldTable _tagFold;
  final DateTime Function() _now;
  late final StreamSubscription<HistoryRecord> _viewSub;
  late final StreamSubscription<String> _clearSub;
  bool _disposed = false;

  void dispose() {
    _disposed = true;
    unawaited(_viewSub.cancel());
    unawaited(_clearSub.cancel());
  }

  String? get _usableAccountId =>
      _ref.read(accountStoreProvider).value?.usableCurrent?.id;

  void _onHistoryViewCommitted(HistoryRecord record) {
    if (_disposed) return;
    if (record.contentType != HistoryContentType.illust) return;
    final weight = dwellWeightForDuration(record.visibleDuration);
    if (weight <= 0) return;

    final live = _ref.read(illustStoreProvider).get(record.contentId);
    if (live != null) {
      _tagFold.observeEntities([live]);
    }
    final tags = live != null
        ? [for (final t in live.tags) t.name]
        : _splitTags(record.snapshot.tagsText);
    final subtype = live != null
        ? WorkSubtype.fromIllustType(live.type)
        : WorkSubtype.unknown;

    final signal = RecommendationSignal(
      accountId: record.accountId,
      contentType: RecommendationContentType.illust,
      workSubtype: subtype,
      workId: record.contentId,
      authorId: live?.user.id ?? record.snapshot.authorId ?? 0,
      authorName: live?.user.name ?? record.snapshot.authorName,
      signalKind: RecommendationSignalKind.dwell,
      weight: weight,
      tags: tags,
      occurredAt: record.lastViewedAt,
    );
    unawaited(_safeWrite('dwell', () => _repository.recordSignal(signal)));
  }

  void _onHistoryCleared(String accountId) {
    if (_disposed) return;
    unawaited(
      _safeWrite(
        'clear-dwell',
        () => _repository.removeSignalsByKind(
          accountId: accountId,
          contentType: RecommendationContentType.illust,
          signalKind: RecommendationSignalKind.dwell,
        ),
      ),
    );
  }

  /// Records a confirmed or queued bookmark add for [illustId] under
  /// [accountId] when entity metadata is available in [IllustStore].
  void recordBookmarkAdded({required String accountId, required int illustId}) {
    if (_disposed || illustId <= 0) return;
    final entity = _ref.read(illustStoreProvider).get(illustId);
    if (entity == null) return;
    _recordEntitySignal(
      accountId: accountId,
      entity: entity,
      kind: RecommendationSignalKind.bookmark,
    );
  }

  /// Removes live and warmed-up bookmark signals after an explicit unbookmark.
  void recordBookmarkRemoved({
    required String accountId,
    required int illustId,
  }) {
    if (_disposed || illustId <= 0) return;
    unawaited(
      _safeWrite(
        'bookmark-remove',
        () => _repository.removeSignalsForWork(
          accountId: accountId,
          contentType: RecommendationContentType.illust,
          workId: illustId,
          signalKinds: const [
            RecommendationSignalKind.bookmark,
            RecommendationSignalKind.bookmarkWarmup,
          ],
        ),
      ),
    );
  }

  /// Records a watch-later add for [entity] under [accountId].
  void recordWatchLaterAdded({
    required String accountId,
    required IllustEntity entity,
  }) {
    if (_disposed) return;
    _recordEntitySignal(
      accountId: accountId,
      entity: entity,
      kind: RecommendationSignalKind.watchLater,
    );
  }

  /// Records a batch of restored watch-later works in one SQLite transaction.
  void recordWatchLaterAddedBatch({
    required String accountId,
    required Iterable<IllustEntity> entities,
  }) {
    if (_disposed) return;
    final list = entities.toList(growable: false);
    if (list.isEmpty) return;
    _tagFold.observeEntities(list);
    final now = _now();
    final signals = [
      for (final entity in list)
        RecommendationSignal(
          accountId: accountId,
          contentType: RecommendationContentType.illust,
          workSubtype: WorkSubtype.fromIllustType(entity.type),
          workId: entity.id,
          authorId: entity.user.id,
          authorName: entity.user.name,
          signalKind: RecommendationSignalKind.watchLater,
          weight: RecommendationSignalKind.watchLater.baseWeight,
          tags: [for (final t in entity.tags) t.name],
          occurredAt: now,
        ),
    ];
    unawaited(
      _safeWrite(
        'watch-later-restore',
        () => _repository.recordSignalsBatch(signals),
      ),
    );
  }

  /// Removes watch-later signals for [illustIds] under [accountId].
  void recordWatchLaterRemoved({
    required String accountId,
    required Iterable<int> illustIds,
  }) {
    if (_disposed) return;
    final ids = illustIds.toList(growable: false);
    if (ids.isEmpty) return;
    unawaited(
      _safeWrite(
        'watch-later-remove',
        () => _repository.removeSignalsForWorks(
          accountId: accountId,
          contentType: RecommendationContentType.illust,
          workIds: ids,
          signalKind: RecommendationSignalKind.watchLater,
        ),
      ),
    );
  }

  /// Clears all watch-later signals for [accountId].
  void recordWatchLaterCleared(String accountId) {
    if (_disposed) return;
    unawaited(
      _safeWrite(
        'watch-later-clear',
        () => _repository.removeSignalsByKind(
          accountId: accountId,
          contentType: RecommendationContentType.illust,
          signalKind: RecommendationSignalKind.watchLater,
        ),
      ),
    );
  }

  /// Records a user-initiated download for [entity] under the usable account
  /// captured synchronously before any async boundary.
  void recordDownloadSubmitted(IllustEntity entity, {String? accountId}) {
    if (_disposed) return;
    final targetAccount = accountId ?? _usableAccountId;
    if (targetAccount == null) return;
    _recordEntitySignal(
      accountId: targetAccount,
      entity: entity,
      kind: RecommendationSignalKind.download,
    );
  }

  void _recordEntitySignal({
    required String accountId,
    required IllustEntity entity,
    required RecommendationSignalKind kind,
  }) {
    _tagFold.observeEntities([entity]);
    final signal = RecommendationSignal(
      accountId: accountId,
      contentType: RecommendationContentType.illust,
      workSubtype: WorkSubtype.fromIllustType(entity.type),
      workId: entity.id,
      authorId: entity.user.id,
      authorName: entity.user.name,
      signalKind: kind,
      weight: kind.baseWeight,
      tags: [for (final t in entity.tags) t.name],
      occurredAt: _now(),
    );
    unawaited(
      _safeWrite(kind.storageValue, () => _repository.recordSignal(signal)),
    );
  }

  Future<void> _safeWrite(String label, Future<void> Function() op) async {
    try {
      await op();
    } on Object catch (error) {
      log('recommendation signal write ($label) failed: $error');
    }
  }

  static List<String> _splitTags(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    return [
      for (final line in raw.split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    ];
  }
}
