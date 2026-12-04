import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../download/download_manager.dart';
import '../download/download_request.dart' show DownloadTarget;
import '../download/download_task.dart';
import '../entity/illust_entity.dart';
import '../download/download_providers.dart';
import '../download/illust_download_coordinator.dart';
import '../recommendation/recommendation_providers.dart';
import '../settings/settings_controller.dart';

/// Per-page download state for the detail download mode, mirroring beta56
/// IllustSaveState and backed by real DownloadManager tasks (R4 — no
/// no-op paths).
enum IllustPageSaveState { none, downloading, error, exist }

/// A whole work's download state; [progress] (0..1) only while downloading.
@immutable
class IllustWorkSaveState {
  const IllustWorkSaveState(this.state, {this.progress});

  final IllustPageSaveState state;
  final double? progress;
}

class _IllustDownloadController {
  _IllustDownloadController({
    required Ref ref,
    required DownloadManager manager,
    required IllustDownloadCoordinator coordinator,
  }) : _ref = ref,
       _manager = manager,
       _coordinator = coordinator;

  final Ref _ref;
  final DownloadManager _manager;
  final IllustDownloadCoordinator _coordinator;

  /// State for one page index, derived from live manager tasks.
  IllustPageSaveState stateFor(int illustId, int pageIndex) {
    final task = _coordinator.taskFor(illustId: illustId, pageIndex: pageIndex);
    if (task == null) return IllustPageSaveState.none;
    return _pageState(task.status);
  }

  static IllustPageSaveState _pageState(DownloadStatus status) {
    return switch (status) {
      DownloadStatus.queued ||
      DownloadStatus.running ||
      DownloadStatus.finalizing ||
      DownloadStatus.canceling => IllustPageSaveState.downloading,
      DownloadStatus.failed => IllustPageSaveState.error,
      DownloadStatus.succeeded => IllustPageSaveState.exist,
      DownloadStatus.retryable ||
      DownloadStatus.canceled ||
      DownloadStatus.orphaned => IllustPageSaveState.none,
    };
  }

  /// Whole-work state for one download button: downloading while any page
  /// is in flight (with the mean progress over all pages), exist once every
  /// page is saved, error when a page failed and none is in flight.
  IllustWorkSaveState workStateFor(IllustEntity entity) {
    if (entity.isUgoira) {
      final task = _coordinator.ugoiraTaskFor(entity.id);
      if (task == null) {
        return const IllustWorkSaveState(IllustPageSaveState.none);
      }
      final state = _pageState(task.status);
      return IllustWorkSaveState(
        state,
        progress: state == IllustPageSaveState.downloading
            ? task.progress
            : null,
      );
    }
    final pages = entity.pageCount;
    final states = List.filled(pages, IllustPageSaveState.none);
    final progress = List.filled(pages, 0.0);
    // One pass over the manager's tasks rather than one scan per page.
    for (final task in _manager.tasks) {
      final index = task.pageIndex;
      if (task.illustId != entity.id ||
          task.target != DownloadTarget.illustPage.name ||
          index < 0 ||
          index >= pages) {
        continue;
      }
      states[index] = _pageState(task.status);
      progress[index] = switch (states[index]) {
        IllustPageSaveState.exist => 1,
        IllustPageSaveState.downloading => task.progress ?? 0,
        _ => 0,
      };
    }
    if (states.contains(IllustPageSaveState.downloading)) {
      return IllustWorkSaveState(
        IllustPageSaveState.downloading,
        progress: progress.fold<double>(0, (sum, value) => sum + value) / pages,
      );
    }
    if (pages > 0 && states.every((s) => s == IllustPageSaveState.exist)) {
      return const IllustWorkSaveState(IllustPageSaveState.exist);
    }
    if (states.contains(IllustPageSaveState.error)) {
      return const IllustWorkSaveState(IllustPageSaveState.error);
    }
    return const IllustWorkSaveState(IllustPageSaveState.none);
  }

  /// Submits (or retries) one page; beta56 download(index). Routes ugoira
  /// works to animated GIF export instead of static cover JPEGs.
  Future<DownloadTaskSnapshot> download(
    IllustEntity entity,
    int pageIndex,
  ) async {
    if (entity.isUgoira) {
      return downloadUgoira(entity);
    }
    final accountId = _ref.read(accountStoreProvider).value?.usableCurrent?.id;
    final url = entity.originalUrlAt(pageIndex);
    if (url == null) {
      throw const FormatException('work has no original image URL');
    }
    // A failed/canceled task must be re-enqueued via retry, not deduped.
    final existing = _coordinator.taskFor(
      illustId: entity.id,
      pageIndex: pageIndex,
    );
    if (existing != null &&
        (existing.status == DownloadStatus.failed ||
            existing.status == DownloadStatus.canceled)) {
      final retried = _manager.retry(existing.id);
      if (retried != null) {
        _recordDownloadSignal(entity, accountId);
        return retried;
      }
    }
    final result = await _coordinator.downloadPage(
      work: entity,
      pageIndex: pageIndex,
      url: Uri.parse(url),
      namingRule: _ref.read(namingRuleProvider),
    );
    _recordDownloadSignal(entity, accountId);
    return result;
  }

  /// Submits (or retries) an animated GIF export for an ugoira [entity] into
  /// [DownloadManager].
  Future<DownloadTaskSnapshot> downloadUgoira(IllustEntity entity) async {
    final accountId = _ref.read(accountStoreProvider).value?.usableCurrent?.id;
    final existing = _coordinator.ugoiraTaskFor(entity.id);
    if (existing != null &&
        (existing.status == DownloadStatus.failed ||
            existing.status == DownloadStatus.canceled)) {
      final retried = _manager.retry(existing.id);
      if (retried != null) {
        _recordDownloadSignal(entity, accountId);
        return retried;
      }
    }
    final result = await _coordinator.downloadUgoiraGif(
      work: entity,
      namingRule: _ref.read(namingRuleProvider),
    );
    _recordDownloadSignal(entity, accountId);
    return result;
  }

  /// Download All (beta56 downloadAll): every static page, or animated GIF
  /// export for ugoira works — never saving static cover JPEGs.
  Future<DownloadGroupSubmission> downloadAll(IllustEntity entity) async {
    if (entity.isUgoira) {
      final existing = _coordinator.ugoiraTaskFor(entity.id);
      final alreadyActive = existing != null && !isTerminal(existing.status);
      // downloadUgoira records the download signal once (avoid double count).
      final task = await downloadUgoira(entity);
      final submission = task.submission;
      return DownloadGroupSubmission(
        group: alreadyActive || submission == null
            ? null
            : DownloadGroupSnapshot(
                id: task.id,
                jobIds: [task.id],
                submission: submission,
                childCount: 1,
                succeededCount: task.status == DownloadStatus.succeeded ? 1 : 0,
                receivedBytes: task.receivedBytes,
                totalBytes: task.totalBytes,
                status: _groupStatus(task.status),
              ),
        tasks: List.unmodifiable([task]),
      );
    }
    final accountId = _ref.read(accountStoreProvider).value?.usableCurrent?.id;
    final urls = <String>[
      for (var i = 0; i < entity.pageCount; i++) ?entity.originalUrlAt(i),
    ];
    if (urls.isEmpty) {
      throw const FormatException('work has no original image URL');
    }
    final result = await _coordinator.downloadAllPages(
      work: entity,
      pageUrls: [for (final url in urls) Uri.parse(url)],
      namingRule: _ref.read(namingRuleProvider),
    );
    _recordDownloadSignal(entity, accountId);
    return result;
  }

  void _recordDownloadSignal(IllustEntity entity, String? accountId) {
    if (accountId == null) return;
    _ref
        .read(recommendationSignalBridgeProvider)
        .recordDownloadSubmitted(entity, accountId: accountId);
  }

  static DownloadGroupStatus _groupStatus(DownloadStatus status) =>
      switch (status) {
        DownloadStatus.queued => DownloadGroupStatus.queued,
        DownloadStatus.running => DownloadGroupStatus.running,
        DownloadStatus.finalizing => DownloadGroupStatus.finalizing,
        DownloadStatus.canceling => DownloadGroupStatus.running,
        DownloadStatus.succeeded => DownloadGroupStatus.succeeded,
        DownloadStatus.failed => DownloadGroupStatus.failed,
        DownloadStatus.canceled => DownloadGroupStatus.canceled,
        DownloadStatus.retryable => DownloadGroupStatus.retryable,
        DownloadStatus.orphaned => DownloadGroupStatus.orphaned,
      };
}

final illustDownloadControllerProvider = Provider<_IllustDownloadController>(
  (ref) => _IllustDownloadController(
    ref: ref,
    manager: ref.watch(downloadManagerProvider),
    coordinator: ref.watch(illustDownloadCoordinatorProvider),
  ),
);
