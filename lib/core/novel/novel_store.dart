/// Canonical account-scoped novel entities shared by feeds and the reader.
/// [NovelStore] owns entity merges while reader layout remains view-local.
/// See `backend/stores.md`.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../bookmark/bookmark_models.dart';
import '../bookmark/bookmark_store.dart';
import '../entity/account_scoped_entity_store.dart';
import '../network/api_error.dart';
import 'novel_entity.dart';
import 'novel_repository.dart';

/// Account-scoped canonical Novel entity map. Feeds keep ordered IDs and
/// detail pages read the same entity, just like the existing IllustStore.
class _NovelStore extends AccountScopedEntityStore<NovelEntity> {
  static const int _maxCachedBodies = 16;

  final List<int> _bodyOrder = [];

  @override
  Map<int, NovelEntity> build() {
    _bodyOrder.clear();
    return super.build();
  }

  static bool _hasBody(NovelEntity entity) =>
      entity.contentAvailable ||
      entity.paragraphs.isNotEmpty ||
      entity.markup != null ||
      entity.embeddedImages.isNotEmpty ||
      entity.embeddedIllustThumbs.isNotEmpty;

  void _touchBody(int id, Map<int, NovelEntity> next) {
    _bodyOrder
      ..remove(id)
      ..add(id);
    while (_bodyOrder.length > _maxCachedBodies) {
      final evictId = _bodyOrder.removeAt(0);
      final old = next[evictId];
      if (old != null && _hasBody(old)) {
        next[evictId] = old.copyWith(
          contentAvailable: false,
          paragraphs: const [],
          markup: null,
          embeddedImages: const {},
          embeddedIllustThumbs: const {},
          markerPage: null,
        );
      }
    }
  }

  void mergeAll(Iterable<NovelEntity> incoming) {
    final bookmarks = ref.read(bookmarkStoreProvider.notifier);
    final entities = incoming.toList(growable: false);
    // Forward the remote snapshots first so a pending/confirmed mutation
    // wins over whatever the feed or detail payload claims (same R2 rule
    // as IllustStore).
    bookmarks.observeRemoteAll([
      for (final entity in entities)
        (
          key: BookmarkKey(BookmarkEntityType.novel, entity.id),
          bookmarked: entity.isBookmarked,
          restrict: null,
        ),
    ]);
    Map<int, NovelEntity>? next;
    for (final entity in entities) {
      final bookmarkAuthority = bookmarks
          .entryOf(BookmarkKey(BookmarkEntityType.novel, entity.id))
          ?.bookmarked;
      final existing = (next ?? state)[entity.id];
      if (existing == null) {
        final resolved =
            bookmarkAuthority == null ||
                bookmarkAuthority == entity.isBookmarked
            ? entity
            : entity.copyWith(isBookmarked: bookmarkAuthority);
        final target = (next ??= Map<int, NovelEntity>.of(state));
        target[entity.id] = resolved;
        if (_hasBody(resolved)) _touchBody(entity.id, target);
        continue;
      }
      // Metadata feeds do not contain body content. A preview must never
      // erase a body already loaded by the reader.
      final merged = entity.copyWith(
        paragraphs: entity.contentAvailable
            ? entity.paragraphs
            : existing.paragraphs,
        markup: entity.contentAvailable ? entity.markup : existing.markup,
        contentVersion: entity.contentAvailable
            ? entity.contentVersion
            : existing.contentVersion,
        contentAvailable: entity.contentAvailable || existing.contentAvailable,
        embeddedImages: entity.embeddedImages.isNotEmpty
            ? entity.embeddedImages
            : existing.embeddedImages,
        embeddedIllustThumbs: entity.embeddedIllustThumbs.isNotEmpty
            ? entity.embeddedIllustThumbs
            : existing.embeddedIllustThumbs,
        seriesPrevId: entity.seriesPrevId ?? existing.seriesPrevId,
        markerPage: entity.contentAvailable
            ? entity.markerPage
            : existing.markerPage,
        seriesNextId: entity.seriesNextId ?? existing.seriesNextId,
        caption: entity.caption.isNotEmpty ? entity.caption : existing.caption,
        tags: entity.tags.isNotEmpty ? entity.tags : existing.tags,
        isBookmarked:
            bookmarkAuthority ?? (entity.isBookmarked || existing.isBookmarked),
      );
      if (!_sameNovel(existing, merged)) {
        final target = (next ??= Map<int, NovelEntity>.of(state));
        target[entity.id] = merged;
        if (_hasBody(merged)) _touchBody(entity.id, target);
      } else if (_hasBody(existing)) {
        _bodyOrder
          ..remove(entity.id)
          ..add(entity.id);
      }
    }
    if (next != null) state = next;
  }

  static bool _sameNovel(NovelEntity a, NovelEntity b) =>
      identical(a, b) ||
      (a.id == b.id &&
          a.title == b.title &&
          a.caption == b.caption &&
          a.textLength == b.textLength &&
          a.user.id == b.user.id &&
          a.user.name == b.user.name &&
          a.user.account == b.user.account &&
          a.user.profileImageUrl == b.user.profileImageUrl &&
          a.user.isFollowed == b.user.isFollowed &&
          a.seriesId == b.seriesId &&
          a.seriesTitle == b.seriesTitle &&
          a.seriesPrevId == b.seriesPrevId &&
          a.seriesNextId == b.seriesNextId &&
          a.coverImageUrl == b.coverImageUrl &&
          a.restrict == b.restrict &&
          a.xRestrict == b.xRestrict &&
          a.isOriginal == b.isOriginal &&
          a.isBookmarked == b.isBookmarked &&
          a.totalBookmarks == b.totalBookmarks &&
          a.totalView == b.totalView &&
          a.totalComments == b.totalComments &&
          a.visible == b.visible &&
          a.isMuted == b.isMuted &&
          a.isMyPixivOnly == b.isMyPixivOnly &&
          a.isXRestricted == b.isXRestricted &&
          a.novelAiType == b.novelAiType &&
          a.createDate == b.createDate &&
          a.markerPage == b.markerPage &&
          a.contentAvailable == b.contentAvailable &&
          a.contentVersion == b.contentVersion &&
          a.tags.length == b.tags.length &&
          a.paragraphs.length == b.paragraphs.length &&
          a.embeddedImages.length == b.embeddedImages.length &&
          a.embeddedIllustThumbs.length == b.embeddedIllustThumbs.length &&
          _sameTags(a.tags, b.tags));

  static bool _sameTags(List<NovelTag> a, List<NovelTag> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i].name != b[i].name ||
          a[i].translatedName != b[i].translatedName) {
        return false;
      }
    }
    return true;
  }

  /// Applies a confirmed bookmark change from the shared BookmarkStore.
  void updateBookmark(int id, bool bookmarked) {
    final existing = state[id];
    if (existing != null && existing.isBookmarked != bookmarked) {
      state = {...state, id: existing.copyWith(isBookmarked: bookmarked)};
    }
  }

  /// Records the account's bookmark (marker) of novel [id] at [page], or
  /// none, once the account has it.
  void updateMarker(int id, int? page) {
    final entity = state[id];
    if (entity == null || entity.markerPage == page) return;
    state = {...state, id: entity.copyWith(markerPage: page)};
  }
}

final novelStoreProvider = NotifierProvider<_NovelStore, Map<int, NovelEntity>>(
  _NovelStore.new,
);

/// The account's bookmark (Pixiv's marker) writes: one novel at a time,
/// straight to the server, the novel's [NovelEntity.markerPage] changed
/// in [novelStoreProvider] only once the server has it. The state is the
/// novels with a write on its way. Like mute edits, a marker write is an
/// idempotent set, so a pending flag per novel and the account boundary
/// are the whole protocol.
class _NovelMarkerWrites extends Notifier<Set<int>> {
  @override
  Set<int> build() {
    ref.watch(accountStoreProvider.select((async) => async.value?.current?.id));
    return const {};
  }

  /// Bookmarks Pixiv page [page] of novel [novelId], or removes its
  /// bookmark when [page] is null. The error reaches the caller, which
  /// says so; a second write while one runs does nothing.
  Future<void> write(int novelId, int? page) async {
    if (state.contains(novelId)) return;
    final claim = AccountClaim(ref);
    if (claim.accountId == null) throw const ApiUnauthorized('no account');
    state = {...state, novelId};
    try {
      final repository = ref.read(novelRepositoryProvider);
      if (page == null) {
        await repository.deleteMarker(novelId);
      } else {
        await repository.addMarker(novelId, page);
      }
      if (claim.holds) {
        ref.read(novelStoreProvider.notifier).updateMarker(novelId, page);
      }
    } finally {
      if (claim.holds) state = {...state}..remove(novelId);
    }
  }
}

final novelMarkerWritesProvider =
    NotifierProvider<_NovelMarkerWrites, Set<int>>(_NovelMarkerWrites.new);
