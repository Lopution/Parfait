import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../actionqueue/action_bootstrap.dart';
import '../history/history_repository.dart';
import '../network/compat/network_providers.dart';
import '../paging/feed_snapshot_store.dart';
import '../profile/web_profile_session.dart';
import '../recommendation/recommendation_providers.dart';
import 'account_store.dart';

/// Connects [AccountStore] lifecycle events to downstream stores (network
/// session revision, WebView cookie clearing, and per-account cleanup on
/// removal) without creating import cycles back into `account_store.dart`.
final accountLifecycleWiringProvider = Provider<void>((ref) {
  final dispose = ref
      .watch(accountLifecycleRegistryProvider)
      .register(
        onSessionReset: () =>
            ref.read(networkAccessPolicyProvider).advanceNetworkRevision(),
        onClearWebViewSession: () =>
            ref.read(webProfileSessionProvider).clearSession(),
        onAccountRemoved: [
          (accountId) =>
              ref.read(historyRepositoryProvider).clearOutbox(accountId),
          (accountId) => ref.read(actionStoreProvider).clearAccount(accountId),
          (accountId) =>
              ref.read(feedSnapshotStoreProvider).clearAccount(accountId),
          (accountId) => ref
              .read(recommendationRepositoryProvider)
              .clearEphemeralCaches(accountId),
        ],
      );
  ref.onDispose(dispose);
});
