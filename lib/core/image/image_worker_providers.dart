import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../network/compat/network_contracts.dart';
import '../network/compat/network_policy.dart';
import '../network/compat/network_providers.dart';
import '../network/dev_transport_override.dart';
import '../platform/app_storage_paths.dart';
import '../settings/app_settings.dart';
import '../settings/settings_controller.dart';
import 'disk_image_cache.dart';
import 'image_worker.dart';
import 'image_worker_client.dart';
import 'image_worker_protocol.dart';

/// The app's image worker. Built once: the handle never depends on a
/// setting, so `WorkerImageProvider` keys and the worker's demand stay
/// stable. Settings, the network identity and the mirror reach the running
/// isolate as config pushes; what it learns about routes comes back into
/// the main isolate's stores, the only writers of those preferences.
final imageWorkerProvider = Provider<ImageWorker>((ref) {
  final fastRoutes = ref.watch(fastRouteStoreProvider);
  final routeKinds = ref.watch(routeKindStoreProvider);
  final routeScores = ref.watch(imageRouteScoreStoreProvider);

  Future<ImageWorkerConfig> config() async {
    final policy = ref.read(networkAccessPolicyProvider);
    final identity = policy.revision.networkIdentity;
    final ech = policy.cachedEchConfig();
    final (learned, kinds, scores, discovery, origins) = await (
      fastRoutes.learned(),
      routeKinds.kindsFor(identity),
      routeScores.scoresFor(identity),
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
      learnedFastRoutes: {
        for (final MapEntry(:key, :value) in learned.entries)
          key: value.address,
      },
      routeKinds: kinds ?? const {},
      routeScores: scores,
      routeDiscovery: discovery,
      provenOrigins: origins,
      devLoopbackOrigin: ref
          .read(devTransportProvider)
          .activeLoopbackOriginString,
      echSeed: ech == null
          ? null
          : {
              'echConfig': ech.echConfig,
              'ttlMs': ech.ttl.inMilliseconds,
              'frontAddresses': [for (final a in ech.frontAddresses) a.address],
            },
    );
  }

  final paths = ref.watch(appStoragePathsProvider);
  final worker =
      ImageWorker(
          config: config,
          start: (config, demand) async {
            final temp = await paths.resolveTempDir();
            return ImageWorkerClient.start(
              config: config,
              cacheDir: p.join(temp.path, DiskImageCache.directoryName),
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
          ref
              .read(networkAccessPolicyProvider)
              .recordImageRouteSample(identity, sample);
        }
        ..onImageRouteRanges = (identity, candidate, served) {
          ref
              .read(networkAccessPolicyProvider)
              .noteImageRouteRanges(identity, candidate, served: served);
        }
        ..onRouteDiscovery = (identity, discovery) {
          ref
              .read(networkAccessPolicyProvider)
              .updateImageRouteDiscovery(identity, discovery);
        }
        ..onOriginsProven = (origins) {
          ref.read(networkAccessPolicyProvider).rememberProvenOrigins(origins);
        }
        // The main policy owns the auto-source re-race.
        ..onRouteExhausted = (host) {
          ref
              .read(networkAccessPolicyProvider)
              .onImageHostExhausted
              ?.call(host);
        };

  void push() => unawaited(worker.configChanged());
  // A policy rebuild is a DoH, ECH, mode or allowlist change; the revision
  // hook is a network identity change on the live policy.
  ref
    ..listen<NetworkAccessPolicy>(networkAccessPolicyProvider, (_, policy) {
      policy.onRevisionAdvanced = (NetworkRevision _) => push();
      push();
    }, fireImmediately: true)
    ..listen(imageMirrorProvider, (_, _) => push())
    ..listen(devTransportProvider, (_, _) => push())
    ..onDispose(() => unawaited(worker.dispose()));
  return worker;
});
