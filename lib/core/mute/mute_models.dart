/// Mute domain models. Tags, users and single works are all persisted locally
/// per account; Pixiv's `/v1/mute/list` is read at most once per account to
/// migrate prior server mutes into local storage.
library;

enum MuteKind { tag, user, work }

/// Identity of one muted entry. [value] is the tag name for
/// [MuteKind.tag] and the numeric id for user/work.
class MuteKey {
  const MuteKey(this.kind, this.value);

  final MuteKind kind;
  final String value;

  factory MuteKey.tag(String tag) => MuteKey(MuteKind.tag, tag);
  factory MuteKey.user(int userId) => MuteKey(MuteKind.user, '$userId');
  factory MuteKey.work(int illustId) => MuteKey(MuteKind.work, '$illustId');

  @override
  bool operator ==(Object other) =>
      other is MuteKey && other.kind == kind && other.value == value;

  @override
  int get hashCode => Object.hash(kind, value);
}

/// A muted author with the metadata shown in the management list.
class MutedUser {
  const MutedUser({
    required this.userId,
    required this.name,
    this.account,
    this.profileImageUrl,
  });

  final int userId;
  final String name;
  final String? account;
  final String? profileImageUrl;

  /// Parses one nested `user` object from Pixiv's `/v1/mute/list` payload
  /// (`muted_users[].user`). Throws [FormatException] on structural mismatch.
  factory MutedUser.fromApiJson(Map<String, dynamic> json) {
    final id = json['id'];
    if (id is! num || id <= 0) {
      throw const FormatException('muted user id must be a positive number');
    }
    final name = json['name'];
    if (name is! String) {
      throw const FormatException('muted user name must be a string');
    }
    final profileImages = json['profile_image_urls'];
    final medium = switch (profileImages) {
      null => null,
      Map() => _optionalString(
        profileImages['medium'],
        'profile_image_urls.medium',
      ),
      _ => throw const FormatException('profile_image_urls must be an object'),
    };
    return MutedUser(
      userId: id.toInt(),
      name: name,
      account: _optionalString(json['account'], 'account'),
      profileImageUrl: medium,
    );
  }

  /// Parses one locally persisted user entry from `parfait.mutes.v1.<accountId>`.
  factory MutedUser.fromLocalJson(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('a muted user is an object');
    }
    final id = raw['userId'];
    if (id is! num || id <= 0) {
      throw const FormatException('a muted user id is positive');
    }
    final name = raw['name'];
    if (name is! String) {
      throw const FormatException('a muted user name is a string');
    }
    return MutedUser(
      userId: id.toInt(),
      name: name,
      account: _optionalString(raw['account'], 'account'),
      profileImageUrl: _optionalString(
        raw['profileImageUrl'],
        'profileImageUrl',
      ),
    );
  }

  Map<String, Object> toJson() => {
    'userId': userId,
    'name': name,
    'account': ?account,
    'profileImageUrl': ?profileImageUrl,
  };

  /// This entry with missing fields taken from [other]; existing non-empty
  /// values are kept.
  MutedUser filledFrom(MutedUser other) => MutedUser(
    userId: userId,
    name: name.isEmpty ? other.name : name,
    account: account ?? other.account,
    profileImageUrl: profileImageUrl ?? other.profileImageUrl,
  );

  @override
  bool operator ==(Object other) =>
      other is MutedUser &&
      other.userId == userId &&
      other.name == name &&
      other.account == account &&
      other.profileImageUrl == profileImageUrl;

  @override
  int get hashCode => Object.hash(userId, name, account, profileImageUrl);

  static String? _optionalString(Object? raw, String field) => switch (raw) {
    null => null,
    String() => raw,
    _ => throw FormatException('muted user $field must be a string'),
  };
}

/// A locally muted work with what the management list shows for it:
/// title and square thumbnail, captured when it was muted. Entries muted
/// before these were stored carry only the id.
class MutedWork {
  const MutedWork({required this.illustId, this.title, this.thumbnailUrl});

  final int illustId;
  final String? title;
  final String? thumbnailUrl;

  /// Reads one stored entry: the current `{id, title, thumbnailUrl}`
  /// object or a bare id from the old format. Throws [FormatException] on
  /// anything else.
  factory MutedWork.fromJson(Object? raw) {
    final id = switch (raw) {
      num() => raw,
      {'id': final num id} => id,
      _ => throw const FormatException('a muted work is an id or an object'),
    };
    if (id <= 0) throw const FormatException('a muted work id is positive');
    if (raw is! Map) return MutedWork(illustId: id.toInt());
    return MutedWork(
      illustId: id.toInt(),
      title: _optionalString(raw['title']),
      thumbnailUrl: _optionalString(raw['thumbnailUrl']),
    );
  }

  Map<String, Object> toJson() => {
    'id': illustId,
    'title': ?title,
    'thumbnailUrl': ?thumbnailUrl,
  };

  /// This entry with a missing title or thumbnail taken from [other]; what
  /// it already has is kept.
  MutedWork filledFrom(MutedWork other) => MutedWork(
    illustId: illustId,
    title: title ?? other.title,
    thumbnailUrl: thumbnailUrl ?? other.thumbnailUrl,
  );

  @override
  bool operator ==(Object other) =>
      other is MutedWork &&
      other.illustId == illustId &&
      other.title == title &&
      other.thumbnailUrl == thumbnailUrl;

  @override
  int get hashCode => Object.hash(illustId, title, thumbnailUrl);

  static String? _optionalString(Object? raw) => switch (raw) {
    null => null,
    String() => raw,
    _ => throw const FormatException('muted work fields are strings'),
  };
}

/// Minimal read-only mute view consumed by [muteHitFor] and [novelMuteHitFor].
abstract interface class EffectiveMutes {
  Set<String> get tags;
  Map<int, MutedUser> get users;
  bool isTagMuted(String tag);
  bool isUserMuted(int userId);
  bool isWorkMuted(int illustId);
}

/// Value-equatable projection of [MuteState] carrying only fields that affect
/// feed filtering and card mute display (omitting `pending` and
/// `serverMigrated`).
class MuteFilterSnapshot implements EffectiveMutes {
  const MuteFilterSnapshot({
    this.tags = const {},
    this.users = const {},
    this.workIds = const {},
  });

  @override
  final Set<String> tags;

  @override
  final Map<int, MutedUser> users;

  final Set<int> workIds;

  int get totalCount => tags.length + users.length + workIds.length;

  @override
  bool isTagMuted(String tag) => tags.contains(tag);

  @override
  bool isUserMuted(int userId) => users.containsKey(userId);

  @override
  bool isWorkMuted(int illustId) => workIds.contains(illustId);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! MuteFilterSnapshot) return false;
    if (tags.length != other.tags.length ||
        workIds.length != other.workIds.length ||
        users.length != other.users.length) {
      return false;
    }
    if (!identical(tags, other.tags) && !tags.containsAll(other.tags)) {
      return false;
    }
    if (!identical(workIds, other.workIds) &&
        !workIds.containsAll(other.workIds)) {
      return false;
    }
    if (!identical(users, other.users)) {
      for (final MapEntry(:key, :value) in users.entries) {
        final otherUser = other.users[key];
        if (otherUser == null || otherUser.name != value.name) return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(tags),
    Object.hashAllUnordered(workIds),
    Object.hashAllUnordered([
      for (final MapEntry(:key, :value) in users.entries)
        Object.hash(key, value.name),
    ]),
  );
}

/// Effective mute snapshot for one account. `pending` tracks keys with an
/// in-flight write so the UI can dim them and re-entry is suppressed.
class MuteState implements EffectiveMutes {
  const MuteState({
    this.tags = const {},
    this.users = const {},
    this.works = const {},
    this.pending = const {},
    this.serverMigrated = false,
  });

  @override
  final Set<String> tags;
  @override
  final Map<int, MutedUser> users;
  final Map<int, MutedWork> works;
  final Set<MuteKey> pending;

  /// Whether this account's one-time `/v1/mute/list` migration has completed
  /// (or was superseded by a full backup overwrite).
  final bool serverMigrated;

  @override
  bool isTagMuted(String tag) => tags.contains(tag);
  @override
  bool isUserMuted(int userId) => users.containsKey(userId);
  @override
  bool isWorkMuted(int illustId) => works.containsKey(illustId);

  MuteFilterSnapshot get effective =>
      _muteEffectiveCache[this] ??= MuteFilterSnapshot(
        tags: tags,
        users: users,
        workIds: works.isEmpty ? const {} : Set.unmodifiable(works.keys),
      );

  MuteState copyWith({
    Set<String>? tags,
    Map<int, MutedUser>? users,
    Map<int, MutedWork>? works,
    Set<MuteKey>? pending,
    bool? serverMigrated,
  }) {
    return MuteState(
      tags: tags ?? this.tags,
      users: users ?? this.users,
      works: works ?? this.works,
      pending: pending ?? this.pending,
      serverMigrated: serverMigrated ?? this.serverMigrated,
    );
  }
}

final Expando<MuteFilterSnapshot> _muteEffectiveCache =
    Expando<MuteFilterSnapshot>();
