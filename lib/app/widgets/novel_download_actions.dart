import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/localnovel/local_novel_repository.dart';
import '../../core/novel/novel_download_coordinator.dart';
import '../../core/novel/novel_entity.dart';
import '../../core/platform/saf_tree.dart';
import '../../core/settings/settings_controller.dart';
import '../../core/share/share_service.dart' show shareOriginOf;
import '../../l10n/context.dart';
import '../haptics/app_haptics.dart';
import 'app_snack_bar.dart';
import 'errors/error_details.dart';

/// Saves a single Pixiv [novel] into the offline library with feedback.
Future<void> savePixivNovelOfflineAction(
  BuildContext context,
  WidgetRef ref,
  NovelEntity novel,
) async {
  final l10n = context.l10n;
  final present = deferAppSnackBarPresenter(context);
  final reportFailure = deferErrorSnackBar(
    context,
    action: l10n.novelSaveOfflineFailed,
  );
  try {
    await ref.read(novelDownloadCoordinatorProvider).saveNovelOffline(novel);
    AppHaptics.success();
    present(l10n.novelSavedOffline);
  } on Object catch (error, stack) {
    AppHaptics.error();
    reportFailure(error, stack);
  }
}

/// Exports a single Pixiv [novel] as UTF-8 `.txt` (DownloadManager on desktop /
/// Android SAF, SharePlus on iOS, or an actionable folder picker prompt on
/// Android album destinations).
Future<void> exportPixivNovelTxtAction(
  BuildContext context,
  WidgetRef ref,
  NovelEntity novel, {
  int? seriesOrder,
  int? seriesTotal,
}) => _runTxtExport(
  context,
  run: (coordinator, origin) async {
    final outcome = await coordinator.exportNovelTxt(
      novel,
      seriesOrder: seriesOrder,
      seriesTotal: seriesTotal,
      sharePositionOrigin: origin,
    );
    return (outcome: outcome, message: null, hapticSuccess: true);
  },
);

/// Paginates and caches all viewable chapters of [seriesId] into the offline
/// library as one merged work, reporting skipped unavailable chapters.
Future<void> savePixivNovelSeriesOfflineAction(
  BuildContext context,
  WidgetRef ref,
  int seriesId,
) async {
  final l10n = context.l10n;
  final present = deferAppSnackBarPresenter(context);
  final reportFailure = deferErrorSnackBar(
    context,
    action: l10n.novelSaveOfflineFailed,
  );
  try {
    final result = await ref
        .read(novelDownloadCoordinatorProvider)
        .saveSeriesOffline(seriesId);
    if (result.processed == 0) {
      present(l10n.novelSeriesNoViewableChapters);
      return;
    }
    AppHaptics.success();
    present(
      result.skipped > 0
          ? l10n.novelSeriesSavedWithSkipped(result.processed, result.skipped)
          : l10n.novelSavedOffline,
    );
  } on Object catch (error, stack) {
    AppHaptics.error();
    reportFailure(error, stack);
  }
}

/// Exports a Pixiv novel series as UTF-8 `.txt` (merged or per-chapter).
Future<void> exportPixivNovelSeriesTxtAction(
  BuildContext context,
  WidgetRef ref,
  int seriesId, {
  required bool merged,
}) {
  final l10n = context.l10n;
  return _runTxtExport(
    context,
    run: (coordinator, origin) async {
      final result = await coordinator.exportSeriesTxt(
        seriesId,
        merged: merged,
        sharePositionOrigin: origin,
      );
      if (result.outcome == NovelTxtExportOutcome.androidFolderRequired) {
        return (outcome: result.outcome, message: null, hapticSuccess: false);
      }
      if (result.processed == 0) {
        return (
          outcome: result.outcome,
          message: l10n.novelSeriesNoViewableChapters,
          hapticSuccess: false,
        );
      }
      if (result.outcome == NovelTxtExportOutcome.shared) {
        return (
          outcome: NovelTxtExportOutcome.shared,
          message: null,
          hapticSuccess: true,
        );
      }
      return (
        outcome: NovelTxtExportOutcome.queued,
        message: result.skipped > 0
            ? l10n.novelSeriesExportQueuedWithSkipped(
                result.processed,
                result.skipped,
              )
            : null,
        hapticSuccess: true,
      );
    },
  );
}

/// Exports an existing [LocalNovel] row as a UTF-8 `.txt` download or iOS
/// share.
Future<void> exportLocalNovelTxtAction(
  BuildContext context,
  WidgetRef ref,
  LocalNovel novel,
) => _runTxtExport(
  context,
  run: (coordinator, origin) async {
    final outcome = await coordinator.exportLocalNovelTxt(
      novel,
      sharePositionOrigin: origin,
    );
    return (outcome: outcome, message: null, hapticSuccess: true);
  },
);

typedef _TxtExportResult = ({
  NovelTxtExportOutcome outcome,
  String? message,
  bool hapticSuccess,
});

Future<void> _runTxtExport(
  BuildContext context, {
  required Future<_TxtExportResult> Function(
    NovelDownloadCoordinator coordinator,
    Rect? sharePositionOrigin,
  )
  run,
}) async {
  final l10n = context.l10n;
  final origin = shareOriginOf(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final present = deferAppSnackBarPresenter(context);
  final reportFailure = deferErrorSnackBar(
    context,
    action: l10n.novelExportTxtFailed,
  );

  Future<void> execute() async {
    try {
      final result = await run(
        container.read(novelDownloadCoordinatorProvider),
        origin,
      );
      if (result.outcome == NovelTxtExportOutcome.androidFolderRequired) {
        present(
          l10n.novelExportAndroidFolderRequired,
          action: PromptAction(
            label: l10n.novelExportPickFolder,
            onPressed: () {
              unawaited(() async {
                final uri = await container
                    .read(safTreePickerProvider)
                    .pickTree();
                if (uri == null || uri.trim().isEmpty) return;
                try {
                  await container
                      .read(settingsProvider.notifier)
                      .setNovelExportSafTreeUri(uri);
                } on Object catch (error, stack) {
                  AppHaptics.error();
                  reportFailure(error, stack);
                  return;
                }
                await execute();
              }());
            },
          ),
        );
        return;
      }
      if (result.hapticSuccess) AppHaptics.success();
      if (result.message != null) {
        present(result.message!);
        return;
      }
      switch (result.outcome) {
        case NovelTxtExportOutcome.androidFolderRequired:
          present(l10n.novelExportAndroidFolderRequired);
        case NovelTxtExportOutcome.shared:
          present(l10n.novelExportTxtShared);
        case NovelTxtExportOutcome.queued:
          present(l10n.novelExportTxtQueued);
      }
    } on Object catch (error, stack) {
      AppHaptics.error();
      reportFailure(error, stack);
    }
  }

  await execute();
}
