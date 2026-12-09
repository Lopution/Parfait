import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../settings/preference_keys.dart';
import '../settings/shared_preferences.dart';

import 'package:path/path.dart' as p;

import '../download/download_manager.dart';
import '../download/download_recovery.dart';
import '../download/download_destination.dart';
import '../download/download_request.dart';
import '../download/pixiv_download_transport.dart';
import '../platform/app_storage_paths.dart';
import '../platform/local_network.dart';
import '../settings/settings_controller.dart';
import 'update_auto_check.dart';
import 'update_download.dart';
import 'update_service.dart';
import '../network/http_client_providers.dart';
import '../platform/platform_caps.dart';

const _updaterSubmissionContext = DownloadSubmissionContext(
  accountId: 'parfait-updater',
  // The updater never renders in user album lists; the custom identity keeps
  // its recovery namespace disjoint from product downloads while staying a
  // valid D5 destination value.
  destination: DownloadDestination.customAlbum('app-private-updates'),
);

/// The updater has its own exact-host transport and recovery namespace. It
/// never inherits Pixiv cookies, account ownership or image CDN policy.
final updateServiceProvider = FutureProvider<UpdateService>((ref) async {
  final platform = ref.watch(platformCapsProvider).supportsSelfUpdater
      ? MethodChannelUpdatePlatform()
      : const UnsupportedUpdatePlatform();
  final capability = await platform.capability();
  if (capability.storeManaged || capability.flavor == UpdateFlavor.fdroid) {
    // Do not even construct an HttpClient in the F-Droid graph. The native
    // capability is checked before path/network resources are created.
    return UpdateService(
      manifestTransport: const _DisabledUpdateManifestTransport(),
      platform: platform,
    );
  }
  final supportDirectory = await ref
      .watch(appStoragePathsProvider)
      .resolveSupportDir();
  final updateDirectory = Directory(p.join(supportDirectory.path, 'updates'));
  Set<String> blockedHosts() => ref.read(localNetworkBlockedHostsProvider);
  String? activeAutoProxy;
  String? effectiveDownloadProxy() {
    final configured = ref.read(updateSourceProvider);
    if (configured == UpdateMirror.directValue) return null;
    if (configured == UpdateMirror.autoValue) return activeAutoProxy;
    return UpdateMirror.normalizePrefix(configured);
  }

  final manifestTransport = HttpUpdateManifestTransport(
    client: ref.watch(resolverHttpClientProvider),
    blockedHostsProvider: blockedHosts,
  );
  final apkTransport = HttpDownloadTransport(
    httpClient: ref.watch(thirdPartyHttpClientProvider),
    allowedHosts: kUpdateDownloadHosts,
    strictUrlPolicy: true,
    updateProxyPrefixProvider: effectiveDownloadProxy,
    blockedHostsProvider: blockedHosts,
  );
  final manager = DownloadManager(
    transport: apkTransport,
    sinkFactory: UpdateFileSinkFactory(updateDirectory),
    maxConcurrent: 1,
    recoveryStore: PreferencesDownloadRecoveryStore(
      preferences: ref.watch(sharedPreferencesProvider),
      storageKey: PreferenceKeys.updateManagerRecovery,
    ),
    submissionContext: () => _updaterSubmissionContext,
    enforceDefaultDestination: false,
  );
  ref.onDispose(() {
    unawaited(manifestTransport.dispose());
    unawaited(manager.dispose());
  });

  // Recovery only restores the exact updater owner identity. It does not
  // resume a request automatically; UpdateService requires confirmation and
  // then reuses the persisted task/path when it is still valid.
  await manager.recover(currentContext: _updaterSubmissionContext);
  final downloader = UpdateDownloadCoordinator(
    manager: manager,
    platform: platform,
    directory: updateDirectory,
    stateStore: PreferencesUpdateDownloadStateStore(
      preferences: ref.watch(sharedPreferencesProvider),
    ),
  );
  return UpdateService(
    manifestTransport: manifestTransport,
    platform: platform,
    downloader: downloader,
    readUpdateSource: () => ref.read(updateSourceProvider),
    onEffectiveProxyChanged: (prefix) => activeAutoProxy = prefix,
  );
});

final updateAutoCheckProvider = Provider<UpdateAutoCheck>(
  (ref) => UpdateAutoCheck(
    preferences: ref.watch(sharedPreferencesProvider),
    service: () => ref.read(updateServiceProvider.future),
  ),
);

class _DisabledUpdateManifestTransport implements UpdateManifestTransport {
  const _DisabledUpdateManifestTransport();

  @override
  Future<UpdateHttpResponse> fetch(Uri uri) =>
      throw const UpdateTransportException('updates_disabled');
}
