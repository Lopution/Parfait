import 'package:flutter/foundation.dart';

import '../mutation/mutation_models.dart';
import '../mutation/optimistic_toggle_store.dart';

/// Entity types that support bookmarks. Novel is reserved for the Novel
/// surfaces; this task only validates the Illust path (design §Compatibility).
enum BookmarkEntityType { illust, novel }

/// Bookmark visibility, mirroring the Pixiv `restrict` values.
enum BookmarkRestrict { public, private }

/// Wire value for the Pixiv `restrict` parameter.
String bookmarkRestrictWire(BookmarkRestrict restrict) =>
    restrict == BookmarkRestrict.private ? 'private' : 'public';

/// Decodes a persisted [BookmarkRestrict] wire string, keeping [fallback] on
/// missing or unknown values.
BookmarkRestrict bookmarkRestrictFromJson(
  Object? value,
  BookmarkRestrict fallback,
) => switch (value) {
  'private' => BookmarkRestrict.private,
  'public' => BookmarkRestrict.public,
  _ => fallback,
};

/// Pixiv wire sentinel for bookmarks that have no user bookmark tags.
const String kUncategorizedBookmarkTag = '未分類';

/// Pixiv server-enforced maximum number of bookmark tags per work.
const int kMaxBookmarkTags = 10;

/// Canonical identity of a bookmarkable work.
@immutable
class BookmarkKey {
  const BookmarkKey(this.type, this.id);

  final BookmarkEntityType type;
  final int id;

  @override
  bool operator ==(Object other) =>
      other is BookmarkKey && other.type == type && other.id == id;

  @override
  int get hashCode => Object.hash(type, id);

  @override
  String toString() => 'BookmarkKey($type, $id)';
}

/// One remote bookmark observation: what a payload claims for [key].
typedef BookmarkSnapshot = ({
  BookmarkKey key,
  bool? bookmarked,
  BookmarkRestrict? restrict,
});

enum BookmarkOpKind { add, delete }

/// One tag on a work's bookmark detail (`/v2/{illust,novel}/bookmark/detail`).
/// [isRegistered] marks the tag as already present in the user's own bookmark
/// tag collection — suggestion chips use it for ranking, not visibility.
@immutable
class BookmarkTagFacet {
  const BookmarkTagFacet({required this.name, required this.isRegistered});

  final String name;
  final bool isRegistered;

  @override
  bool operator ==(Object other) =>
      other is BookmarkTagFacet &&
      other.name == name &&
      other.isRegistered == isRegistered;

  @override
  int get hashCode => Object.hash(name, isRegistered);
}

/// Confirmed state of one bookmark (`bookmark_detail` payload).
@immutable
class BookmarkDetail {
  const BookmarkDetail({
    required this.isBookmarked,
    required this.restrict,
    required this.tags,
  });

  final bool isBookmarked;
  final BookmarkRestrict? restrict;
  final List<BookmarkTagFacet> tags;

  List<String> get tagNames => [for (final tag in tags) tag.name];
}

/// One entry of the user's own bookmark tag collection
/// (`/v1/user/bookmark-tags/{illust,novel}`).
@immutable
class UserBookmarkTag {
  const UserBookmarkTag({required this.name, required this.count});

  final String name;
  final int count;

  @override
  bool operator ==(Object other) =>
      other is UserBookmarkTag && other.name == name && other.count == count;

  @override
  int get hashCode => Object.hash(name, count);
}

@immutable
class UserBookmarkTagPage {
  const UserBookmarkTagPage({required this.tags, required this.nextUrl});

  final List<UserBookmarkTag> tags;
  final String? nextUrl;
}

/// In-flight mutation handle carrying the store revision at which the
/// operation began. Late completions whose revision no longer matches the
/// pending entry are dropped (R5: 晚到响应不触发重复 mutation).
@immutable
class BookmarkOp extends ToggleMutationOp<BookmarkKey> {
  const BookmarkOp({
    required this.key,
    required super.envelope,
    required this.kind,
    required this.restrict,
    this.tags = const [],
  });

  final BookmarkKey key;
  final BookmarkOpKind kind;
  final BookmarkRestrict restrict;

  /// Full target tag set for an add. Bookmark add is an overwrite on the
  /// server (same endpoint, non-additive), so this always
  /// carries the complete selection, never a diff.
  final List<String> tags;

  @override
  BookmarkKey get toggleKey => key;

  @override
  bool get targetValue => kind == BookmarkOpKind.add;

  @override
  String toString() =>
      'BookmarkOp(#$revision ${kind.name} $key ${restrict.name})';
}

/// Confirmed + pending bookmark state for one key.
@immutable
class BookmarkEntry extends ToggleMutationEntry<BookmarkOp> {
  const BookmarkEntry({
    required this.bookmarked,
    this.restrict,
    this.tags = const [],
    super.pending,
    super.wish,
    super.error,
    super.confirmedRevision,
    super.status,
  });

  /// Last confirmed value. Never flipped before its operation commits; the
  /// UI shows [shown] instead.
  final bool bookmarked;

  /// Visibility of the current bookmark (null when unknown/not bookmarked).
  final BookmarkRestrict? restrict;

  /// Tags confirmed by the last locally committed add. Remote snapshots carry
  /// no tag dimension, so [observeRemote] never touches this.
  final List<String> tags;

  @override
  bool get confirmedValue => bookmarked;

  BookmarkEntry copyWith({
    bool? bookmarked,
    BookmarkRestrict? restrict,
    List<String>? tags,
    BookmarkOp? pending,
    bool? wish,
    Object? error,
    int? confirmedRevision,
    MutationStatus? status,
    bool clearRestrict = false,
    bool clearPending = false,
    bool clearWish = false,
    bool clearError = false,
  }) {
    return BookmarkEntry(
      bookmarked: bookmarked ?? this.bookmarked,
      restrict: clearRestrict ? null : (restrict ?? this.restrict),
      tags: tags ?? this.tags,
      pending: clearPending ? null : (pending ?? this.pending),
      wish: clearWish ? null : (wish ?? this.wish),
      error: clearError ? null : (error ?? this.error),
      confirmedRevision: confirmedRevision ?? this.confirmedRevision,
      status: status ?? this.status,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! BookmarkEntry) return false;
    if (bookmarked != other.bookmarked ||
        restrict != other.restrict ||
        pending != other.pending ||
        wish != other.wish ||
        error != other.error ||
        confirmedRevision != other.confirmedRevision ||
        status != other.status ||
        tags.length != other.tags.length) {
      return false;
    }
    for (var i = 0; i < tags.length; i++) {
      if (tags[i] != other.tags[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    bookmarked,
    restrict,
    Object.hashAll(tags),
    pending,
    wish,
    error,
    confirmedRevision,
    status,
  );

  @override
  String toString() =>
      'BookmarkEntry(bookmarked: $bookmarked, wish: $wish, '
      'restrict: $restrict, pending: $pending, status: $status, '
      'error: $error, confirmed: $confirmedRevision)';
}
