import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:parfait_native/parfait_native.dart' as native;
import 'package:path/path.dart' as p;

import '../network/compat/network_contracts.dart';
import '../network/compat/network_policy.dart';
import '../network/compat/network_providers.dart';
import '../network/dev_transport_override.dart';
import '../network/native_runtime_gate.dart';
import '../platform/app_storage_paths.dart';
import '../settings/app_settings.dart';
import '../settings/settings_controller.dart';
import 'image_worker.dart';
import 'native_image_worker_backend.dart';

/// The app's image pipeline handle. Built once so `WorkerImageProvider` keys
/// and [ImageDemand] stay stable across settings/network changes.
///
/// Shares the single process-wide `Arc<ParfaitNetworkPolicy>` owned by
/// [networkAccessPolicyProvider] (`NET-12`), flushing Rust-learned route
/// side-effects to the main isolate's single-writer preference stores.
final imageWorkerProvider = Provider<ImageWorker>((ref) {
  final fastRoutes = ref.watch(fastRouteStoreProvider);
  final routeKinds = ref.watch(routeKindStoreProvider);
  final routeScores = ref.watch(imageRouteScoreStoreProvider);

  Future<ImageWorkerConfig> config() async {
    final policy = ref.read(networkAccessPolicyProvider);
    final identity = policy.revision.networkIdentity;
    final (discovery, origins) = await (
      routeScores.discoveryFor(identity),
      fastRoutes.provenOrigins(),
    ).wait;
    return ImageWorkerConfig(
      imageSource:
          ref.read(settingsProvider).value?.imageSource ??
          AppSettings.defaultImageSource,
      autoWinnerHost: ref.read(autoImageSourceWinnerProvider),
      mode: policy.mode.name,
      networkIdentity: identity,
      echFrontHost: ref.read(echFrontHostProvider),
      dohEndpoints: ref.read(dohEnabledProvider)
          ? ref.read(dohEndpointsProvider)
          : const [],
      bootstrapNoSniEnabled: true,
      localNetworkBlockedHosts: policy.localNetworkBlockedHosts,
      routeDiscovery: discovery,
      provenOrigins: origins,
      devLoopbackOrigin: ref
          .read(devTransportProvider)
          .activeLoopbackOriginString,
    );
  }

  final paths = ref.watch(appStoragePathsProvider);
  final worker =
      ImageWorker(
          config: config,
          start: (config, demand) async {
            final nativeReady = NativeRuntimeGate.ready;
            if (nativeReady != null) await nativeReady;
            if (config.devLoopbackOrigin == null &&
                !native.ParfaitTransport.isLiveEnabled) {
              throw const ImageWorkerUnavailable(
                'ParfaitTransport.init() has not been called',
              );
            }
            final temp = await paths.resolveTempDir();
            return NativeImageWorkerBackend.start(
              policyReader: () => ref.read(networkAccessPolicyProvider),
              config: config,
              cacheDir: p.join(temp.path, imageCacheDirectoryName),
              demand: demand,
            );
          },
        )
        ..onFastRouteLearned = (host, address) {
          final parsed = InternetAddress.tryParse(address);
          if (parsed != null) unawaited(fastRoutes.remember(host, parsed));
        }
        ..onRouteKindLearned = (identity, group, kind) {
          unawaited(routeKinds.remember(identity, group, kind));
        }
        ..onImageRouteSample = (identity, sample) {
          routeScores.record(identity, sample);
        }
        ..onImageRouteRanges = (identity, candidate, served) {
          routeScores.noteRanges(identity, candidate, served: served);
        }
        ..onRouteDiscovery = (identity, discovery) {
          ref
              .read(networkAccessPolicyProvider)
              .updateImageRouteDiscovery(identity, discovery);
        }
        ..onOriginsProven = (origins) {
          ref.read(networkAccessPolicyProvider).rememberProvenOrigins(origins);
        }
        ..onRouteExhausted = (host) {
          ref
              .read(networkAccessPolicyProvider)
              .onImageHostExhausted
              ?.call(host);
        };

  void push() => unawaited(worker.configChanged());
  ref
    ..listen<NetworkAccessPolicy>(networkAccessPolicyProvider, (_, policy) {
      policy.onRevisionAdvanced = (NetworkRevision _) => push();
      if (worker.live case final NativeImageWorkerBackend b) b.syncPolicy();
      push();
    }, fireImmediately: true)
    ..listen(imageMirrorProvider, (_, _) => push())
    ..listen(devTransportProvider, (_, _) => push())
    ..onDispose(() => unawaited(worker.dispose()));
  return worker;
});
