import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The connectivity identity of a device with no network at all.
const offlineNetworkIdentity = 'none';

/// Counts the moments the device regains a network after having none
/// (HCI 9). Error states caused by the lost connection listen to it and
/// retry once per restore; a retry that fails again simply shows its error.
///
/// Fed by the single connectivity listener in `networkAccessPolicyProvider`. A
/// switch between two live networks (Wi-Fi to cellular, a VPN coming up)
/// is not a restore: requests on the old network did not fail for lack of
/// one.
class NetworkRestoreSignal extends Notifier<int> {
  String? _identity;

  /// Whether the last observed connectivity identity reported no network.
  bool get isOffline => _identity == offlineNetworkIdentity;

  @override
  int build() {
    _identity = null;
    return 0;
  }

  /// Records the current connectivity identity and updates
  /// [networkIsOfflineProvider] without opening a second connectivity stream.
  void observe(String identity) {
    final previous = _identity;
    _identity = identity;
    final offline = identity == offlineNetworkIdentity;
    if (ref.mounted) {
      ref.read(networkIsOfflineProvider.notifier).setOffline(offline);
    }
    if (previous == offlineNetworkIdentity && !offline) {
      state++;
    }
  }
}

final networkRestoreSignalProvider =
    NotifierProvider<NetworkRestoreSignal, int>(NetworkRestoreSignal.new);

/// Live offline connectivity state backed by [NetworkRestoreSignal.observe].
///
/// Defaults to `false` until connectivity definitively reports
/// [offlineNetworkIdentity] (`'none'`), so tests without connectivity mocks
/// remain online.
class NetworkOfflineState extends Notifier<bool> {
  @override
  bool build() => ref.read(networkRestoreSignalProvider.notifier).isOffline;

  void setOffline(bool offline) {
    if (state != offline) state = offline;
  }
}

final networkIsOfflineProvider = NotifierProvider<NetworkOfflineState, bool>(
  NetworkOfflineState.new,
);
