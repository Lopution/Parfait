import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../network/api_error.dart';
import '../network/pixiv_http_client.dart';
import '../settings/preference_keys.dart';
import '../settings/shared_preferences.dart';
import 'mute_models.dart';
import 'mute_repository.dart';

/// Outcome counters returned by [MuteStore.applyBackupMutes].
typedef BackupMuteApplyCounts = ({
  int tagsChanged,
  int usersChanged,
  int worksChanged,
});

/// Effective mute set for the current account: tags, users and single works
/// are all persisted locally under `parfait.mutes.v1.<accountId>`.
///
/// Hydration order (build → `_hydrateLocal` → optional `_importServerOnce`):
/// 1. Local state loads first from `parfait.mutes.v1.<accountId>`, migrating
///    legacy `muted_works_<accountId>` and `blocked_tags` read-only without
///    deleting their source keys (PREF-01). All local mutations and
///    [ensureHydrated] await only this local pass, never the network.
/// 2. If `serverMigrated` is still `false`, a background one-time read of
///    `/v1/mute/list` merges prior server tags/users into local storage and
///    persists `serverMigrated: true`. Expected [ApiError]s leave
///    `serverMigrated: false` to retry on a future launch; writes never call
///    `/v1/mute/edit`.
class MuteStore extends Notifier<MuteState> {
  /// Resolves when the local hydration pass finishes. Mutations and backup
  /// operations await this so local writes never race initial disk load and
  /// never stall on network I/O.
  Future<void> _localHydrated = Future<void>.value();

  /// Serializes local persistence writes for the active build. Its tail always
  /// resolves to `void` so one failed write never stalls later writes or leaks
  /// an unhandled error (QUAL-06).
  Future<void> _writeChain = Future<void>.value();

  /// Monotonic token per [build] so invalidated or switched-away async work
  /// never lands in a newer build's state (STORE-12 / STORE-15).
  int _generation = 0;

  /// Keys explicitly unmuted during this build so a late one-time server
  /// migration cannot resurrect them.
  Set<MuteKey> _sessionRemoved = <MuteKey>{};

  /// Tracks whether legacy `blocked_tags` have been folded into this account's
  /// v1 blob so unmuted legacy tags never resurrect on restart.
  bool _legacyTagsMigrated = false;

  /// Awaits local hydration. Backup export/import read the effective set
  /// through this so a cold store cannot present its pre-hydrate empty state.
  Future<void> ensureHydrated() => _localHydrated;

  @override
  MuteState build() {
    final accountId = ref.watch(
      accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
    );
    final generation = ++_generation;
    _sessionRemoved = <MuteKey>{};
    _legacyTagsMigrated = false;
    _writeChain = Future<void>.value();
    if (accountId == null) {
      _localHydrated = Future<void>.value();
      return const MuteState();
    }
    final migrationCancel = CancelToken();
    ref.onDispose(migrationCancel.cancel);
    final hydrate = _hydrateLocal(accountId, generation, migrationCancel);
    _localHydrated = hydrate;
    unawaited(hydrate);
    return const MuteState();
  }

  String _requireAccountId() {
    final account = ref.read(accountStoreProvider).value?.usableCurrent;
    if (account == null) {
      throw StateError('mute write without an authenticated account');
    }
    return account.id;
  }

  /// True while this build is still active and [accountId] is still the
  /// current usable account (STORE-12 / STORE-15).
  bool _stillActive(String accountId, int generation) =>
      ref.mounted &&
      _generation == generation &&
      ref.read(accountStoreProvider).value?.usableCurrent?.id == accountId;

  Future<T> _enqueueWrite<T>(Future<T> Function() task) {
    final previous = _writeChain;
    final completer = Completer<T>();
    _writeChain = previous.then<void>((_) async {
      try {
        completer.complete(await task());
      } on Object catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<void> _hydrateLocal(
    String accountId,
    int generation,
    CancelToken migrationCancel,
  ) async {
    final prefs = ref.read(sharedPreferencesProvider);
    final v1Raw = await prefs.getString(
      PreferenceKeys.mutesForAccount(accountId),
    );
    if (!_stillActive(accountId, generation)) return;

    final parsed = _decodeV1(v1Raw);
    final tags = Set<String>.of(parsed.tags);
    final users = Map<int, MutedUser>.of(parsed.users);
    final works = Map<int, MutedWork>.of(parsed.works);
    final serverMigrated = parsed.serverMigrated;
    var legacyTagsMigrated = parsed.legacyTagsMigrated;
    var migratedAnyLegacy = false;

    if (v1Raw == null) {
      final legacyWorksRaw = await prefs.getString(
        PreferenceKeys.legacyMutedWorksForAccount(accountId),
      );
      if (!_stillActive(accountId, generation)) return;
      final legacyWorks = _decodeLegacyWorks(legacyWorksRaw);
      if (legacyWorks.isNotEmpty) {
        works.addAll(legacyWorks);
        migratedAnyLegacy = true;
      }
    }

    if (!legacyTagsMigrated) {
      final legacyTags = await prefs.getStringList(PreferenceKeys.blockedTags);
      if (!_stillActive(accountId, generation)) return;
      if (legacyTags != null && legacyTags.isNotEmpty) {
        for (final raw in legacyTags) {
          final tag = raw.trim();
          if (tag.isNotEmpty) tags.add(tag);
        }
        migratedAnyLegacy = true;
      }
      legacyTagsMigrated = true;
    }

    _legacyTagsMigrated = legacyTagsMigrated;

    final nextState = MuteState(
      tags: tags.isEmpty ? state.tags : tags,
      users: users.isEmpty ? state.users : users,
      works: works.isEmpty ? state.works : works,
      pending: state.pending,
      serverMigrated: serverMigrated,
    );
    if (tags.isNotEmpty ||
        users.isNotEmpty ||
        works.isNotEmpty ||
        serverMigrated != state.serverMigrated) {
      state = nextState;
    }

    if (migratedAnyLegacy) {
      try {
        await _persistSnapshot(
          accountId,
          tags: tags,
          users: users,
          works: works,
          serverMigrated: serverMigrated,
          legacyTagsMigrated: true,
        );
      } on Object {
        // Best-effort initial migration save: migrated entries are already
        // effective in memory and the next write or restart will persist them.
        if (_stillActive(accountId, generation)) {
          _legacyTagsMigrated = false;
        }
      }
    }

    if (!serverMigrated && _stillActive(accountId, generation)) {
      unawaited(_importServerOnce(accountId, generation, migrationCancel));
    }
  }

  /// One-time read-only pull from `/v1/mute/list` for accounts whose
  /// `serverMigrated` flag is still `false`. Runs in the background after
  /// local hydration and never blocks user writes.
  Future<void> _importServerOnce(
    String accountId,
    int generation,
    CancelToken cancelToken,
  ) async {
    final MuteListResult remote;
    try {
      remote = await ref
          .read(muteRepositoryProvider)
          .fetchList(cancelToken: cancelToken);
    } on ApiError {
      // Offline, auth, rate-limit, HTTP or schema error: local mutes stay
      // effective and a future launch retries this one-time migration.
      return;
    }
    if (!_stillActive(accountId, generation)) return;

    try {
      await _enqueueWrite<void>(() async {
        if (!_stillActive(accountId, generation) || state.serverMigrated) {
          return;
        }
        final nextTags = Set<String>.of(state.tags);
        var tagsChanged = false;
        for (final tag in remote.tags) {
          if (_sessionRemoved.contains(MuteKey.tag(tag))) continue;
          if (nextTags.add(tag)) tagsChanged = true;
        }

        final nextUsers = Map<int, MutedUser>.of(state.users);
        var usersChanged = false;
        for (final entry in remote.users.entries) {
          if (_sessionRemoved.contains(MuteKey.user(entry.key))) continue;
          final current = nextUsers[entry.key];
          if (current == null) {
            nextUsers[entry.key] = entry.value;
            usersChanged = true;
          } else {
            final filled = current.filledFrom(entry.value);
            if (filled != current) {
              nextUsers[entry.key] = filled;
              usersChanged = true;
            }
          }
        }

        final finalTags = tagsChanged ? nextTags : state.tags;
        final finalUsers = usersChanged ? nextUsers : state.users;
        await _persistSnapshot(
          accountId,
          tags: finalTags,
          users: finalUsers,
          works: state.works,
          serverMigrated: true,
          legacyTagsMigrated: true,
        );
        if (!_stillActive(accountId, generation)) return;
        _legacyTagsMigrated = true;
        state = state.copyWith(
          tags: finalTags,
          users: finalUsers,
          serverMigrated: true,
        );
      });
    } on Object {
      // Best-effort background migration save: leave serverMigrated false so a
      // later launch retries once storage recovers.
    }
  }

  Future<void> muteTag(String tag) async {
    await _localHydrated;
    await _mutateLocal(
      key: MuteKey.tag(tag),
      change: (current) => current.isTagMuted(tag)
          ? null
          : (
              next: current.copyWith(tags: {...current.tags, tag}),
              removed: false,
            ),
    );
  }

  Future<void> toggleTag(String tag) async {
    await _localHydrated;
    await _mutateLocal(
      key: MuteKey.tag(tag),
      change: (current) {
        final removing = current.isTagMuted(tag);
        final nextTags = removing
            ? ({...current.tags}..remove(tag))
            : {...current.tags, tag};
        return (next: current.copyWith(tags: nextTags), removed: removing);
      },
    );
  }

  Future<void> toggleUser(MutedUser user) async {
    await _localHydrated;
    await _mutateLocal(
      key: MuteKey.user(user.userId),
      change: (current) {
        final removing = current.isUserMuted(user.userId);
        final nextUsers = removing
            ? ({...current.users}..remove(user.userId))
            : {...current.users, user.userId: user};
        return (next: current.copyWith(users: nextUsers), removed: removing);
      },
    );
  }

  /// Local-only work mute, keeping [work]'s title and thumbnail for the
  /// management list. Muting a muted work refreshes what is kept.
  Future<void> muteWork(MutedWork work) async {
    await _localHydrated;
    await _mutateLocal(
      key: MuteKey.work(work.illustId),
      change: (current) => (
        next: current.copyWith(works: {...current.works, work.illustId: work}),
        removed: false,
      ),
    );
  }

  Future<void> unmuteWork(int illustId) async {
    await _localHydrated;
    await _mutateLocal(
      key: MuteKey.work(illustId),
      change: (current) => (
        next: current.copyWith(works: {...current.works}..remove(illustId)),
        removed: true,
      ),
    );
  }

  /// Applies imported tags, users and works in one serialized pass and one
  /// preference write. Backfilling metadata onto existing user/work entries
  /// persists without being counted as a mute change.
  Future<BackupMuteApplyCounts> applyBackupMutes({
    required Set<String> tags,
    required List<MutedUser> users,
    required Map<int, MutedWork> works,
    required bool overwrite,
  }) async {
    await _localHydrated;
    final accountId = _requireAccountId();
    final generation = _generation;
    return _enqueueWrite<BackupMuteApplyCounts>(() async {
      if (!_stillActive(accountId, generation)) {
        return (tagsChanged: 0, usersChanged: 0, worksChanged: 0);
      }

      final nextTags = overwrite ? <String>{} : Set<String>.of(state.tags);
      var tagsChanged = 0;
      var mutated = false;
      for (final raw in tags) {
        final tag = raw.trim();
        if (tag.isEmpty) continue;
        final existed = state.tags.contains(tag);
        if (nextTags.add(tag) && !existed) {
          tagsChanged++;
          mutated = true;
        }
      }
      if (overwrite) {
        for (final existing in state.tags) {
          if (!nextTags.contains(existing)) {
            tagsChanged++;
            mutated = true;
          }
        }
      }

      final importedUsers = <int, MutedUser>{
        for (final user in users) user.userId: user,
      };
      final nextUsers = Map<int, MutedUser>.of(state.users);
      var usersChanged = 0;
      for (final user in importedUsers.values) {
        final current = nextUsers[user.userId];
        if (current == null) {
          nextUsers[user.userId] = user;
          usersChanged++;
          mutated = true;
          continue;
        }
        final filled = current.filledFrom(user);
        if (filled != current) {
          nextUsers[user.userId] = filled;
          mutated = true;
        }
      }
      if (overwrite) {
        final toRemove = [
          for (final id in nextUsers.keys)
            if (!importedUsers.containsKey(id)) id,
        ];
        for (final id in toRemove) {
          nextUsers.remove(id);
          usersChanged++;
          mutated = true;
        }
      }

      final nextWorks = Map<int, MutedWork>.of(state.works);
      var worksChanged = 0;
      for (final work in works.values) {
        final current = nextWorks[work.illustId];
        if (current == null) {
          nextWorks[work.illustId] = work;
          worksChanged++;
          mutated = true;
          continue;
        }
        final filled = current.filledFrom(work);
        if (filled != current) {
          nextWorks[work.illustId] = filled;
          mutated = true;
        }
      }
      if (overwrite) {
        final toRemove = [
          for (final id in nextWorks.keys)
            if (!works.containsKey(id)) id,
        ];
        for (final id in toRemove) {
          nextWorks.remove(id);
          worksChanged++;
          mutated = true;
        }
      }

      // An explicit overwrite replaces the local set completely and marks
      // server migration done so an in-flight one-time pull cannot merge old
      // server entries back on top of the imported file.
      final nextServerMigrated = overwrite ? true : state.serverMigrated;
      if (!mutated && nextServerMigrated == state.serverMigrated) {
        return (tagsChanged: 0, usersChanged: 0, worksChanged: 0);
      }

      await _persistSnapshot(
        accountId,
        tags: nextTags,
        users: nextUsers,
        works: nextWorks,
        serverMigrated: nextServerMigrated,
        legacyTagsMigrated: true,
      );
      if (_stillActive(accountId, generation)) {
        _legacyTagsMigrated = true;
        state = state.copyWith(
          tags: nextTags,
          users: nextUsers,
          works: nextWorks,
          serverMigrated: nextServerMigrated,
        );
      }
      return (
        tagsChanged: tagsChanged,
        usersChanged: usersChanged,
        worksChanged: worksChanged,
      );
    });
  }

  /// Optimistic local write with serialized persistence and rollback on
  /// failure. Captures [accountId] and [_generation] up front so a switch
  /// mid-write cannot persist or publish into another account. Returning
  /// `null` from [change] ends cleanly as a no-op.
  Future<void> _mutateLocal({
    required MuteKey key,
    required ({MuteState next, bool removed})? Function(MuteState current)
    change,
  }) async {
    final accountId = _requireAccountId();
    final generation = _generation;
    if (state.pending.contains(key)) return;
    await _enqueueWrite<void>(() async {
      if (!_stillActive(accountId, generation)) return;
      if (state.pending.contains(key)) return;
      final previous = state;
      final update = change(previous);
      if (update == null) return;
      final (:next, :removed) = update;
      state = next.copyWith(pending: {...previous.pending, key});
      try {
        await _persistSnapshot(
          accountId,
          tags: next.tags,
          users: next.users,
          works: next.works,
          serverMigrated: next.serverMigrated,
          legacyTagsMigrated: _legacyTagsMigrated,
        );
      } on Object {
        if (_stillActive(accountId, generation)) {
          state = previous.copyWith(pending: {...state.pending}..remove(key));
        }
        rethrow;
      }
      if (!_stillActive(accountId, generation)) return;
      if (removed) {
        _sessionRemoved.add(key);
      } else {
        _sessionRemoved.remove(key);
      }
      state = state.copyWith(pending: {...state.pending}..remove(key));
    });
  }

  Future<void> _persistSnapshot(
    String accountId, {
    required Set<String> tags,
    required Map<int, MutedUser> users,
    required Map<int, MutedWork> works,
    required bool serverMigrated,
    required bool legacyTagsMigrated,
  }) async {
    final payload = {
      'tags': tags.toList()..sort(),
      'users': [
        for (final user
            in users.values.toList()
              ..sort((a, b) => a.userId.compareTo(b.userId)))
          user.toJson(),
      ],
      'works': [
        for (final work
            in works.values.toList()
              ..sort((a, b) => a.illustId.compareTo(b.illustId)))
          work.toJson(),
      ],
      'serverMigrated': serverMigrated,
      'legacyTagsMigrated': legacyTagsMigrated,
    };
    await ref
        .read(sharedPreferencesProvider)
        .setString(
          PreferenceKeys.mutesForAccount(accountId),
          jsonEncode(payload),
        );
  }

  static ({
    Set<String> tags,
    Map<int, MutedUser> users,
    Map<int, MutedWork> works,
    bool serverMigrated,
    bool legacyTagsMigrated,
  })
  _decodeV1(String? raw) {
    if (raw == null) {
      return (
        tags: const {},
        users: const {},
        works: const {},
        serverMigrated: false,
        legacyTagsMigrated: false,
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return (
        tags: const {},
        users: const {},
        works: const {},
        serverMigrated: false,
        legacyTagsMigrated: false,
      );
    }
    if (decoded is! Map) {
      return (
        tags: const {},
        users: const {},
        works: const {},
        serverMigrated: false,
        legacyTagsMigrated: false,
      );
    }

    final tags = <String>{};
    if (decoded['tags'] case final List<Object?> rawTags) {
      for (final item in rawTags) {
        if (item is String) {
          final trimmed = item.trim();
          if (trimmed.isNotEmpty) tags.add(trimmed);
        }
      }
    }

    final users = <int, MutedUser>{};
    if (decoded['users'] case final List<Object?> rawUsers) {
      for (final item in rawUsers) {
        try {
          final user = MutedUser.fromLocalJson(item);
          users[user.userId] = user;
        } on FormatException {
          // Field-level resilience (PREF-01): one corrupt entry skips cleanly.
        }
      }
    }

    final works = <int, MutedWork>{};
    if (decoded['works'] case final List<Object?> rawWorks) {
      for (final item in rawWorks) {
        try {
          final work = MutedWork.fromJson(item);
          works[work.illustId] = work;
        } on FormatException {
          // Field-level resilience (PREF-01): one corrupt entry skips cleanly.
        }
      }
    }

    return (
      tags: tags,
      users: users,
      works: works,
      serverMigrated: decoded['serverMigrated'] == true,
      legacyTagsMigrated: decoded['legacyTagsMigrated'] == true,
    );
  }

  static Map<int, MutedWork> _decodeLegacyWorks(String? raw) {
    if (raw == null) return const {};
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const {};
    }
    if (decoded is! List) return const {};
    final works = <int, MutedWork>{};
    for (final item in decoded) {
      try {
        final work = MutedWork.fromJson(item);
        works[work.illustId] = work;
      } on FormatException {
        // Skip corrupt legacy entry without discarding valid ones.
      }
    }
    return works;
  }
}

final muteStoreProvider = NotifierProvider<MuteStore, MuteState>(MuteStore.new);

/// Effective-only mute projection for feeds and cards: ignores `pending` and
/// `serverMigrated` metadata writes.
final effectiveMutesProvider = Provider<MuteFilterSnapshot>(
  (ref) => ref.watch(muteStoreProvider.select((s) => s.effective)),
);
