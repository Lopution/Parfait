import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../settings/shared_preferences.dart';

import '../auth/account_store.dart';
import '../log.dart';
import '../logging/crash_log.dart';
import '../platform/android_platform_interfaces.dart';
import '../platform/app_storage_paths.dart';
import '../platform/desktop_file_sink.dart';
import '../platform/ios_photo_library.dart';
import '../platform/media_store_channel.dart';
import '../platform/platform_caps.dart';
import '../platform/saf_tree.dart';
import '../series/series_repository.dart';
import '../series/series_store.dart';
import '../settings/settings_controller.dart';
import '../image/image_worker_providers.dart';
import '../network/compat/network_providers.dart';
import 'download_destination.dart';
import 'download_manager.dart';
import 'download_sink.dart';
import 'download_task.dart';
import '../localnovel/local_novel_repository.dart';
import '../novel/novel_repository.dart';
import '../ugoira/ugoira_gif_download_executor.dart';
import '../ugoira/ugoira_repository_providers.dart';
import '../ugoira/ugoira_recovery.dart';
import 'caption_exporter.dart';
import 'download_request.dart';
import 'illust_download_coordinator.dart';
import 'novel_txt_formatter.dart';

export '../network/compat/network_providers.dart'
    show pixivMediaTransportProvider;

final downloadSinkFactoryProvider = Provider<DownloadSinkFactory>((ref) {
  // D5: the factory routes each submission to its immutable destination
  // snapshot (built-in/custom album via MediaStore, or the SAF tree).
  //
  // This provider must not watch [downloadDestinationProvider]. Watching the
  // setting would dispose the app-scoped manager whenever the user changes
  // the destination, losing queued/recoverable jobs. The manager passes the
  // captured destination to every begin call instead.
  final caps = ref.watch(platformCapsProvider);
  final devDownloadsDir = ref.watch(appStoragePathsProvider).downloadsDir;
  final MediaStoreSession mediaStoreSession;
  if (caps.supportsMediaStore) {
    mediaStoreSession = const MethodChannelMediaStoreSession();
  } else if (devDownloadsDir != null) {
    mediaStoreSession = DesktopFileMediaStoreSession(
      baseDirectory: () async => devDownloadsDir,
    );
  } else if (caps.supportsPhotoLibrary) {
    mediaStoreSession = const IosPhotoLibraryMediaStoreSession();
  } else {
    mediaStoreSession = const DesktopFileMediaStoreSession();
  }
  return DestinationAwareSinkFactory(
    mediaStore: MediaStoreSinkFactory(mediaStoreSession),
    saf: ref.watch(safDocumentSinkFactoryProvider),
  );
});

/// Caption sidecar exporter — null while the
/// `downloadCaption` toggle is off or the sink factory cannot take raw
/// outputs. Rebuilt on toggle; the manager is unaffected.
final captionExporterProvider = Provider<CaptionExporter?>((ref) {
  if (!ref.watch(downloadCaptionProvider)) return null;
  final factory = ref.watch(downloadSinkFactoryProvider);
  if (factory is! RawDownloadSinkFactory) return null;
  final caps = ref.watch(platformCapsProvider);
  return CaptionExporter(
    sinkFactory: factory as RawDownloadSinkFactory,
    preferences: ref.watch(sharedPreferencesProvider),
    isAndroid: caps.supportsMediaStore,
    isIOS: caps.supportsPhotoLibrary,
  );
});

/// Ugoira post-process records use a separate namespace so a recovered GIF
/// export is never retried as if its synthetic URL were a normal download.
final ugoiraRecoveryStoreProvider = Provider<DownloadRecoveryStore>((ref) {
  return PreferencesDownloadRecoveryStore(
    preferences: ref.watch(sharedPreferencesProvider),
    storageKey: kUgoiraRecoveryStorageKey,
  );
});

/// Canonical destination key pairing media and novel export destinations.
String downloadRecoveryDestinationIdentity(
  DownloadDestination mediaDestination,
  DownloadDestination novelDestination,
) => '${mediaDestination.identity}|${novelDestination.identity}';

/// Tracks whether initial recovery has completed for the active account and
/// destination pair inside [downloadManagerProvider], so reopening
/// [DownloadTasksPage] skips redundant MediaStore scans.
final class DownloadRecoveryStatus {
  bool _hasCompleted = false;
  String? _completedAccountId;
  String? _completedDestinationIdentity;

  bool get isCompleted => _hasCompleted;
  String? get completedAccountId => _completedAccountId;
  String? get completedDestinationIdentity => _completedDestinationIdentity;

  bool isCompletedFor(String? accountId, String destinationIdentity) =>
      _hasCompleted &&
      _completedAccountId == accountId &&
      _completedDestinationIdentity == destinationIdentity;

  void reset() {
    _hasCompleted = false;
    _completedAccountId = null;
    _completedDestinationIdentity = null;
  }

  void markCompleted(String? accountId, String destinationIdentity) {
    _hasCompleted = true;
    _completedAccountId = accountId;
    _completedDestinationIdentity = destinationIdentity;
  }
}

final downloadRecoveryStatusProvider = Provider<DownloadRecoveryStatus>(
  (ref) => DownloadRecoveryStatus(),
);

/// App-scoped manager: shared pooled transport + MediaStore pending sinks.
final downloadManagerProvider = Provider<DownloadManager>((ref) {
  final ugoiraExecutor = UgoiraGifDownloadExecutor(
    readRepository: () => ref.read(ugoiraRepositoryProvider),
    readEncoderFactory: () => ref.read(ugoiraGifEncoderFactoryProvider),
  );
  final novelTxtExecutor = NovelTxtDownloadExecutor(
    payloads: ref.read(novelTxtPayloadStoreProvider),
    fetchNovelDetail: (novelId) =>
        ref.read(novelRepositoryProvider).fetchDetail(novelId),
    fetchSeriesTxt: (seriesId) {
      final repo = ref.read(novelRepositoryProvider);
      return buildPixivNovelSeriesTxt(
        seriesId: seriesId,
        fetchSeries: repo.fetchSeries,
        fetchDetail: repo.fetchDetail,
      );
    },
    readLocalNovelTxt: (localId) async {
      final local = await ref.read(localNovelRepositoryProvider).get(localId);
      if (local == null || !await local.file.exists()) return null;
      return local.file.readAsString();
    },
  );
  final manager = DownloadManager(
    transport: ref.watch(pixivMediaTransportProvider),
    sinkFactory: ref.watch(downloadSinkFactoryProvider),
    customExecutor:
        ({
          required request,
          required snapshot,
          required sink,
          required cancelToken,
          required checkOwner,
          required onProgress,
        }) {
          return switch (request.target) {
            DownloadTarget.ugoiraGif => ugoiraExecutor.execute(
              request: request,
              snapshot: snapshot,
              sink: sink,
              cancelToken: cancelToken,
              checkOwner: checkOwner,
              onProgress: onProgress,
            ),
            DownloadTarget.novelTxt => novelTxtExecutor.execute(
              request: request,
              snapshot: snapshot,
              sink: sink,
              cancelToken: cancelToken,
              checkOwner: checkOwner,
              onProgress: onProgress,
            ),
            _ => throw StateError(
              'unsupported custom download target: ${request.target.name}',
            ),
          };
        },
    // A file already sitting in the image worker's disk cache (the viewer
    // showed the original) is a completed download waiting to be
    // materialized — serve it from disk instead of re-fetching the same
    // bytes over the network.
    cacheLookup: (url) =>
        ref.read(imageWorkerProvider).cachedFile(url.toString()),
    maxConcurrent: ref.read(maxDownloadCountProvider),
    continueStalls: true,
    requireOwnedSubmissions: true,
    // D5: authenticated product downloads may target the selected custom
    // album or SAF tree. Account and destination identity checks remain in
    // force; this flag only removes the obsolete builtin-only guard.
    enforceDefaultDestination: false,
    recoveryStore: PreferencesDownloadRecoveryStore(
      preferences: ref.watch(sharedPreferencesProvider),
    ),
    submissionContextForTarget: (target) {
      final accountState = ref.read(accountStoreProvider).asData?.value;
      final account = accountState?.usableCurrent;
      if (accountState == null || account == null) return null;
      final destination = target == DownloadTarget.novelTxt
          ? ref.read(novelExportDestinationProvider)
          : ref.read(downloadDestinationProvider);
      // C4: the stable owner is accountId + destination; a token refresh
      // never orphans an in-flight task.
      return DownloadSubmissionContext(
        accountId: account.id,
        destination: destination,
      );
    },
  );
  // Keep running jobs intact while applying the new cap to subsequent
  // dispatches. The manager owns the scheduler; settings only supplies the
  // typed configuration value.
  ref.listen<int>(maxDownloadCountProvider, (_, next) {
    manager.maxConcurrent = next;
  });
  var disposed = false;
  var recoveryRun = 0;
  final recoveryStatus = ref.read(downloadRecoveryStatusProvider);
  String currentDestinationIdentity() => downloadRecoveryDestinationIdentity(
    ref.read(downloadDestinationProvider),
    ref.read(novelExportDestinationProvider),
  );
  Future<void> recoverMedia(
    String? accountId,
    String destinationIdentity,
  ) async {
    final run = ++recoveryRun;
    recoveryStatus.reset();
    try {
      final ugoiraReport = await recoverUgoiraExports(
        store: ref.read(ugoiraRecoveryStoreProvider),
        sinkFactory: ref.read(downloadSinkFactoryProvider),
      );
      if (ugoiraReport.error case final error?) {
        log('ugoira recovery failed: ${CrashLog.describe(error)}');
      }
    } on Object catch (error) {
      log('ugoira recovery error: ${CrashLog.describe(error)}');
    }
    try {
      final report = await manager.recover();
      if (report.error case final error?) {
        log('download recovery failed: ${CrashLog.describe(error)}');
        return;
      }
      if (!disposed && run == recoveryRun) {
        recoveryStatus.markCompleted(accountId, destinationIdentity);
      }
    } on Object catch (error) {
      log('download recovery error: ${CrashLog.describe(error)}');
    }
  }

  void onDestinationChanged(
    DownloadDestination? prev,
    DownloadDestination next,
  ) {
    if (prev == null || prev.identity == next.identity) return;
    recoveryRun++;
    recoveryStatus.reset();
  }

  ref.listen<DownloadDestination>(
    downloadDestinationProvider,
    onDestinationChanged,
  );
  ref.listen<DownloadDestination>(
    novelExportDestinationProvider,
    onDestinationChanged,
  );
  ref.listen<AsyncValue<AccountState>>(accountStoreProvider, (_, next) {
    if (!next.hasValue) return;
    manager.invalidateStaleSubmissions();
    unawaited(
      recoverMedia(next.value?.usableCurrent?.id, currentDestinationIdentity()),
    );
  }, fireImmediately: true);
  ref.onDispose(() {
    disposed = true;
    recoveryRun++;
    recoveryStatus.reset();
    unawaited(manager.dispose());
  });
  return manager;
});

typedef DownloadStats = ({int active, int failed, int total});

/// Live active, failed, and total download counts; emits only when any count
/// changes so progress ticks never rebuild rail or dashboard rows.
final downloadStatsProvider = StreamProvider.autoDispose<DownloadStats>((ref) {
  final manager = ref.watch(downloadManagerProvider);
  final controller = StreamController<DownloadStats>();
  var last = manager.stats;
  controller.add(last);
  final sub = manager.changes.listen((_) {
    final next = manager.stats;
    if (next == last) return;
    controller.add(last = next);
  });
  ref.onDispose(() {
    unawaited(sub.cancel());
    unawaited(controller.close());
  });
  return controller.stream;
});

final novelTxtPayloadStoreProvider = Provider<NovelTxtPayloadStore>(
  (ref) => NovelTxtPayloadStore(),
);

/// Riverpod-facing coordinator.
final illustDownloadCoordinatorProvider = Provider<IllustDownloadCoordinator>(
  (ref) => IllustDownloadCoordinator(
    ref.watch(downloadManagerProvider),
    captionExporter: ref.watch(captionExporterProvider),
    readSubfolderMode: () => ref.read(downloadSubfolderModeProvider),
    readMultiPageSubfolder: () => ref.read(downloadMultiPageSubfolderProvider),
    readPadPageNumbers: () => ref.read(downloadPadPageNumbersProvider),
    lookupSeries: (seriesId) => ref.read(illustSeriesStoreProvider)[seriesId],
    resolveSeriesContext: (illustId) async {
      final result = await ref
          .read(seriesRepositoryProvider)
          .fetchIllustSeriesContext(illustId);
      final detail = result.detail;
      if (detail != null) {
        ref.read(illustSeriesStoreProvider.notifier).mergeAll([detail]);
      }
      return result;
    },
  ),
);
