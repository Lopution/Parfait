/// Canonical account-scoped illust-series entities shared by the series
/// page, the profile series tab and the detail-page context section.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entity/account_scoped_entity_store.dart';
import 'series_models.dart';

/// Account-scoped canonical illust-series map. Feeds keep ordered IDs and
/// the series page reads the same entity, matching the IllustStore/NovelStore
/// boundary (`backend/stores.md`).
class IllustSeriesStore extends AccountScopedEntityStore<IllustSeriesEntity> {
  /// Sparse payloads (user-series entries lack watchlist/concluded fields)
  /// must not erase richer values already observed — see
  /// [IllustSeriesEntity.mergeOver].
  void mergeAll(Iterable<IllustSeriesEntity> incoming) => mergeById(
    incoming,
    (entity) => entity.id,
    merge: (existing, entity) => entity.mergeOver(existing),
  );

  /// Mirrors a confirmed watchlist change onto the stored entity. Entries
  /// not yet observed stay absent — the series page fetches its own detail.
  void markWatchlist(int id, bool added) {
    final existing = state[id];
    if (existing == null || existing.watchlistAdded == added) return;
    state = {
      ...state,
      id: IllustSeriesEntity(
        id: existing.id,
        title: existing.title,
        userId: existing.userId,
        userName: existing.userName,
        caption: existing.caption,
        coverUrl: existing.coverUrl,
        workCount: existing.workCount,
        watchlistAdded: added,
        isConcluded: existing.isConcluded,
        latestContentId: existing.latestContentId,
        firstContentId: existing.firstContentId,
      ),
    };
  }
}

final illustSeriesStoreProvider =
    NotifierProvider<IllustSeriesStore, Map<int, IllustSeriesEntity>>(
      IllustSeriesStore.new,
    );
