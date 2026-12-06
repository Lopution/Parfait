/// Riverpod providers owning the recommendation database, repository, signal
/// bridge, dual-source mixer, in-memory disliked work IDs, and profile view.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../errors/no_retry.dart';
import '../history/history_repository.dart';
import '../mute/mute_store.dart';
import '../network/data_worker.dart';
import '../platform/app_storage_paths.dart';
import 'recommendation_compute.dart';
import 'recommendation_database.dart';
import 'recommendation_mixer.dart';
import 'recommendation_models.dart';
import 'recommendation_repository.dart';
import 'recommendation_signal_bridge.dart';
import 'taste_profile_engine.dart';

final recommendationDatabaseProvider = Provider<RecommendationDatabase>((ref) {
  final database = RecommendationDatabase(
    databasePath: ref
        .watch(appStoragePathsProvider)
        .databasePath(RecommendationDatabase.databaseName),
  );
  ref.onDispose(database.close);
  return database;
});

final recommendationRepositoryProvider = Provider<RecommendationRepository>((
  ref,
) {
  final repository = RecommendationRepository(
    database: ref.watch(recommendationDatabaseProvider),
    worker: ref.watch(dataWorkerProvider),
  );
  ref.onDispose(repository.dispose);
  return repository;
});

final recommendationTagFoldProvider = Provider<TagFoldTable>((ref) {
  final table = TagFoldTable();
  ref.onDispose(table.clear);
  return table;
});

final recommendationSignalBridgeProvider = Provider<RecommendationSignalBridge>(
  (ref) {
    final bridge = RecommendationSignalBridge(
      ref: ref,
      repository: ref.watch(recommendationRepositoryProvider),
      historyRepository: ref.watch(historyRepositoryProvider),
      tagFold: ref.watch(recommendationTagFoldProvider),
    );
    ref.onDispose(bridge.dispose);
    return bridge;
  },
);

final recommendationMixerProvider = Provider<RecommendationMixer>((ref) {
  final mixer = RecommendationMixer(
    ref: ref,
    repository: ref.watch(recommendationRepositoryProvider),
    tagFold: ref.watch(recommendationTagFoldProvider),
  );
  ref.listen<AsyncValue<AccountState>>(accountStoreProvider, (previous, next) {
    final prevState = previous?.value;
    final nextState = next.value;
    if (prevState == null || nextState == null) return;
    final idsToReset = <String>{};
    final prevCurrent = prevState.usableCurrent?.id;
    final nextCurrent = nextState.usableCurrent?.id;
    if (prevCurrent != null && prevCurrent != nextCurrent) {
      idsToReset.add(prevCurrent);
    }
    final remainingIds = {for (final a in nextState.accounts) a.id};
    for (final a in prevState.accounts) {
      if (!remainingIds.contains(a.id)) {
        idsToReset.add(a.id);
      }
    }
    for (final id in idsToReset) {
      mixer.resetSessions(id);
    }
  });
  ref.onDispose(mixer.dispose);
  return mixer;
});

/// Account-scoped live set of soft-disliked work IDs so personalized feeds
/// never flash disliked items from cold-start snapshots and card/detail menus
/// can reflect idempotent toggle state synchronously.
class DislikedWorkIdsNotifier extends Notifier<Set<int>> {
  StreamSubscription<String>? _sub;
  String? _accountId;

  @override
  Set<int> build() {
    final accountId = ref.watch(
      accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
    );
    _accountId = accountId;
    final repository = ref.watch(recommendationRepositoryProvider);
    unawaited(_sub?.cancel());
    _sub = null;
    if (accountId == null) return const {};

    final claim = AccountClaim(ref);
    _sub = repository.dislikeChanges.listen((changedAccount) {
      if (changedAccount == accountId && claim.holds) {
        unawaited(_hydrate(repository, accountId, claim));
      }
    });
    ref.onDispose(() {
      unawaited(_sub?.cancel());
      _sub = null;
    });
    unawaited(_hydrate(repository, accountId, claim));
    return const {};
  }

  static bool _intSetsEqual(Set<int> a, Set<int> b) =>
      identical(a, b) || (a.length == b.length && a.containsAll(b));

  Future<void> _hydrate(
    RecommendationRepository repository,
    String accountId,
    AccountClaim claim,
  ) async {
    try {
      final ids = await repository.loadDislikedWorkIds(accountId: accountId);
      if (claim.holds &&
          _accountId == accountId &&
          !_intSetsEqual(state, ids)) {
        state = ids;
      }
    } on Object {
      // Non-fatal; feed still loads cleanly and retries on next change.
    }
  }

  void markDisliked(String accountId, int workId) {
    if (_accountId != accountId) return;
    if (!state.contains(workId)) state = {...state, workId};
  }

  void unmarkDisliked(String accountId, int workId) {
    if (_accountId != accountId) return;
    if (state.contains(workId)) {
      state = {
        for (final id in state)
          if (id != workId) id,
      };
    }
  }
}

final dislikedWorkIdsProvider =
    NotifierProvider<DislikedWorkIdsNotifier, Set<int>>(
      DislikedWorkIdsNotifier.new,
    );

/// Snapshot backing the transparent Recommendation Profile management page.
class RecommendationProfileSnapshot {
  const RecommendationProfileSnapshot({
    required this.accountId,
    required this.profile,
    required this.softDislikes,
    required this.suppressions,
  });

  final String? accountId;
  final TasteProfile profile;
  final List<SoftDislikeEntry> softDislikes;
  final List<ProfileSuppression> suppressions;

  bool get isSignedIn => accountId != null;
}

class RecommendationProfileController
    extends AsyncNotifier<RecommendationProfileSnapshot> {
  StreamSubscription<String>? _sub;

  @override
  Future<RecommendationProfileSnapshot> build() async {
    final accountId = ref.watch(
      accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
    );
    final repository = ref.watch(recommendationRepositoryProvider);
    final mutes = ref.watch(effectiveMutesProvider);
    final tagFold = ref.watch(recommendationTagFoldProvider);
    final worker = ref.watch(dataWorkerProvider);

    unawaited(_sub?.cancel());
    _sub = null;
    if (accountId == null) {
      return const RecommendationProfileSnapshot(
        accountId: null,
        profile: TasteProfile.empty,
        softDislikes: [],
        suppressions: [],
      );
    }

    _sub = repository.changes.listen((changedAccount) {
      if (changedAccount == accountId) ref.invalidateSelf();
    });
    ref.onDispose(() {
      unawaited(_sub?.cancel());
      _sub = null;
    });

    final signals = await repository.loadRecentSignals(accountId: accountId);
    final dislikes = await repository.loadSoftDislikes(
      accountId: accountId,
      contentType: RecommendationContentType.illust,
    );
    final suppressions = await repository.loadSuppressions(
      accountId: accountId,
      contentType: RecommendationContentType.illust,
    );
    final TasteProfile profile;
    if (signals.isEmpty && dislikes.isEmpty && suppressions.isEmpty) {
      profile = TasteProfile.empty;
    } else if (!ref.mounted) {
      return const RecommendationProfileSnapshot(
        accountId: null,
        profile: TasteProfile.empty,
        softDislikes: [],
        suppressions: [],
      );
    } else {
      profile = await worker.run(buildTasteProfileTask, (
        signals: signals,
        softDislikes: dislikes,
        suppressions: suppressions,
        now: clock.now(),
        tagFold: tagFold.snapshot(),
        mutes: mutes,
      ), label: 'rec.profile.build');
    }
    return RecommendationProfileSnapshot(
      accountId: accountId,
      profile: profile,
      softDislikes: dislikes,
      suppressions: suppressions,
    );
  }
}

/// Profile snapshot for `/settings/browse/recommendation` (`STORE-01`).
final recommendationProfileProvider =
    AsyncNotifierProvider<
      RecommendationProfileController,
      RecommendationProfileSnapshot
    >(RecommendationProfileController.new, retry: noRetry);
