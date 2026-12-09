/// Canonical account-scoped spotlight article entries shared by the feed
/// page and the article route's header.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entity/account_scoped_entity_store.dart';
import 'spotlight_models.dart';

/// Account-scoped spotlight article map. Article payloads are complete on
/// every fetch (list rows carry all display fields), so merges overwrite.
class SpotlightArticleStore extends AccountScopedEntityStore<SpotlightArticle> {
  void mergeAll(Iterable<SpotlightArticle> incoming) =>
      mergeById(incoming, (article) => article.id);
}

final spotlightArticleStoreProvider =
    NotifierProvider<SpotlightArticleStore, Map<int, SpotlightArticle>>(
      SpotlightArticleStore.new,
    );
