import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../entity/illust_entity.dart';
import '../novel/novel_entity.dart';
import '../novel/novel_repository.dart';
import '../novel/novel_snapshot_codec.dart';
import '../paging/feed_page_helpers.dart';
import '../paging/paged_feed_controller.dart';
import '../recommendation/recommendation_mixer.dart';
import '../recommendation/recommendation_models.dart';
import '../recommendation/recommendation_providers.dart';
import '../settings/settings_controller.dart';
import '../user/user_repository.dart';
import 'illust_snapshot_codec.dart';
import 'recommended_repository.dart';

/// Recommended feed keyed by content type. Each key owns an independent
/// cursor/error/commit lifecycle, matching beta56's home tabs.
typedef _RecommendedFeedKey = ({RecommendedContentType type});

/// Token returned by [removeId] so an Undo can put a soft-disliked item back
/// only while the same account, generation, and personalized mode hold.
typedef RecommendedRemovalToken = ({
  int index,
  int generation,
  String? accountId,
});

/// One lazily-paged Recommended scope/type combination (illust / manga /
/// novel / user).
class _RecommendedFeedController extends PagedFeedController {
  _RecommendedFeedController(this.key);

  final _RecommendedFeedKey key;
  RecommendationMode _activeMode = RecommendationMode.official;
  ExplorationTilt _activeTilt = ExplorationTilt.balanced;
  int _activeGeneration = 0;

  bool get _supportsPersonalized =>
      key.type == RecommendedContentType.illust ||
      key.type == RecommendedContentType.manga;

  bool get isPersonalized =>
      _supportsPersonalized && _activeMode == RecommendationMode.personalized;

  @override
  Future<PagedFeedState> build() async {
    _activeGeneration = 0;
    if (_supportsPersonalized) {
      _activeMode = ref.watch(recommendationModeProvider);
      if (_activeMode == RecommendationMode.personalized) {
        _activeTilt = ref.watch(recommendationExplorationProvider);
      } else {
        _activeTilt = ExplorationTilt.balanced;
      }
    } else {
      _activeMode = RecommendationMode.official;
      _activeTilt = ExplorationTilt.balanced;
    }
    return super.build();
  }

  @override
  String get feedKey => isPersonalized
      ? 'recommended:${key.type.name}:personalized'
      : 'recommended:${key.type.name}';

  @override
  FeedSnapshotCodec? get snapshotCodec => switch (key.type) {
    RecommendedContentType.illust ||
    RecommendedContentType.manga => const IllustSnapshotCodec(),
    RecommendedContentType.novel => const NovelSnapshotCodec(),
    RecommendedContentType.user => null,
  };

  /// C9: works are discovery content and filtered; user recommendations
  /// have no local-block semantics and stay unfiltered.
  @override
  bool get localFilterEnabled => key.type != RecommendedContentType.user;

  @override
  bool get novelIds => key.type == RecommendedContentType.novel;

  @override
  int get filterMinVisible => 24;

  @override
  List<int> filterPageIds(
    List<int> ids, {
    Map<int, IllustEntity>? incomingIllusts,
    Map<int, NovelEntity>? incomingNovels,
  }) {
    final base = super.filterPageIds(
      ids,
      incomingIllusts: incomingIllusts,
      incomingNovels: incomingNovels,
    );
    if (!isPersonalized) return base;
    final disliked = ref.read(dislikedWorkIdsProvider);
    if (disliked.isEmpty) return base;
    return [
      for (final id in base)
        if (!disliked.contains(id)) id,
    ];
  }

  @override
  Future<FeedPage> fetchPageForContext(FeedRequestContext context) async {
    _activeGeneration = context.generation;
    switch (key.type) {
      case RecommendedContentType.illust:
      case RecommendedContentType.manga:
        if (isPersonalized) {
          return ref
              .read(recommendationMixerProvider)
              .fetchPage(
                context: context,
                contentType: key.type,
                tilt: _activeTilt,
              );
        }
        return _fetchIllust(context);
      case RecommendedContentType.novel:
        return _fetchNovel(context);
      case RecommendedContentType.user:
        return _fetchUsers(context);
    }
  }

  /// Removes [illustId] immediately from an active personalized feed and
  /// returns a fenced token so Undo only restores inside the same generation.
  RecommendedRemovalToken? removeId(int illustId) {
    if (!isPersonalized) return null;
    final current = state.value;
    if (current == null) return null;
    final index = current.ids.indexOf(illustId);
    if (index < 0) return null;
    final accountId = ref.read(accountStoreProvider).value?.usableCurrent?.id;
    final nextIds = List<int>.of(current.ids)..removeAt(index);
    state = AsyncData(current.copyWith(ids: nextIds));
    return (index: index, generation: _activeGeneration, accountId: accountId);
  }

  /// Restores [illustId] from [token] when the same account, generation, and
  /// personalized mode are still active (`PAGING-06`).
  void restoreId(int illustId, RecommendedRemovalToken token) {
    if (!isPersonalized) return;
    if (token.generation != _activeGeneration) return;
    final accountId = ref.read(accountStoreProvider).value?.usableCurrent?.id;
    if (accountId != token.accountId) return;
    final current = state.value;
    if (current == null || current.ids.contains(illustId)) return;
    final nextIds = List<int>.of(current.ids);
    final targetIndex = token.index.clamp(0, nextIds.length);
    nextIds.insert(targetIndex, illustId);
    state = AsyncData(current.copyWith(ids: nextIds));
  }

  Future<FeedPage> _fetchIllust(FeedRequestContext context) =>
      fetchIllustFeedPage(ref, () async {
        final page = await ref
            .read(recommendedIllustRepositoryProvider)
            .fetchPage(
              context.cursor,
              contentType: recommendedIllustContentType(key.type),
              cancelToken: context.cancelToken,
            );
        return (illusts: page.illusts, nextUrl: page.nextUrl);
      });

  Future<FeedPage> _fetchNovel(FeedRequestContext context) =>
      fetchNovelFeedPage(ref, () async {
        final page = await ref
            .read(novelRepositoryProvider)
            .fetchRecommended(
              cursor: context.cursor,
              cancelToken: context.cancelToken,
            );
        return (novels: page.novels, nextUrl: page.nextUrl);
      });

  Future<FeedPage> _fetchUsers(FeedRequestContext context) =>
      fetchUserPreviewFeedPage(ref, () async {
        final page = await ref
            .read(userRepositoryProvider)
            .fetchRecommended(
              cursor: context.cursor,
              cancelToken: context.cancelToken,
            );
        return (
          users: page.users,
          nextUrl: page.nextUrl,
          previewIllusts: page.previewIllusts,
        );
      });

  @override
  String? validateCursor(String? rawCursor) {
    if (rawCursor == null) return null;
    if (isPersonalized) {
      final parsed = parseMixerCursor(rawCursor);
      if (parsed == null) return null;
      if (_activeGeneration > 0 && parsed.generation != _activeGeneration) {
        return null;
      }
      return rawCursor;
    }
    return acceptParsedCursor(rawCursor);
  }
}

final recommendedFeedProvider =
    AsyncNotifierProvider.family<
      _RecommendedFeedController,
      PagedFeedState,
      _RecommendedFeedKey
    >(_RecommendedFeedController.new);
