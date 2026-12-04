import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/account_store.dart';
import '../../../core/entity/illust_entity.dart';
import '../../../core/illust/illust_download_controller.dart';
import '../../../core/illust/recommended_feed_controller.dart';
import '../../../core/illust/recommended_repository.dart';
import '../../../core/mute/mute_models.dart';
import '../../../core/mute/mute_store.dart';
import '../../../core/platform/image_clipboard.dart';
import '../../../core/recommendation/recommendation_models.dart';
import '../../../core/recommendation/recommendation_providers.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/share/share_service.dart';
import '../../../core/watchlater/watch_later_repository.dart';
import '../../../core/watchlater/watch_later_store.dart';
import '../../../l10n/app_localizations.dart';
import '../../../l10n/context.dart';
import '../../clipboard.dart';
import '../../haptics/app_haptics.dart';
import '../../icons/app_icons.dart';
import '../../icons/ui_icons.dart';
import '../../navigation/route_facade.dart';
import '../app_snack_bar.dart';
import '../errors/error_details.dart';
import '../undo_snack_bar.dart';
import '../unmute_undo.dart';
import 'card_action.dart';

/// Ordered card long-press actions. Each domain contributes a thin adapter;
/// the mute-system child appends its block entries here without touching
/// the card or sheet code (registered slot per parent design §2).
final illustCardActionsProvider = Provider<List<CardAction>>((ref) {
  final showNotInterested =
      ref.watch(
        accountStoreProvider.select((a) => a.value?.usableCurrent != null),
      ) &&
      ref.watch(recommendationModeProvider) == RecommendationMode.personalized;
  // No bookmark entry: every card carries its heart, one tap away.
  return [
    const _DownloadAction(),
    if (isDesktopImageClipboardSupported) copyImageCardAction,
    watchLaterCardAction,
    if (showNotInterested) notInterestedCardAction,
    ...muteCardActions,
    const ShareIllustAction(),
  ];
});

/// Desktop card/detail action that copies the artwork's first page original
/// image to the system clipboard.
const CardAction copyImageCardAction = _CopyImageAction();

// The detail page's ⋮ menu carries these too, so none of them needs the
// long-press. Download and share have detail buttons of their own.

const CardAction watchLaterCardAction = _WatchLaterAction();

/// Soft-dislike action for card menus when personalized recommendations are on.
const CardAction notInterestedCardAction = _NotInterestedAction();

/// Detail ⋮ menu variant that avoids emptying a 1-item detail pager underneath.
const CardAction detailNotInterestedCardAction = _NotInterestedAction(
  preserveLastFeedItem: true,
);

/// Mute the work, mute its author.
const List<CardAction> muteCardActions = [_MuteWorkAction(), _MuteUserAction()];

class _DownloadAction extends CardAction {
  const _DownloadAction();

  @override
  String get id => 'download';

  @override
  IconData iconFor(CardActionState state, IllustEntity entity) =>
      AppIcons.download;

  @override
  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  ) => l10n.cardActionDownload;

  @override
  Future<void> run(
    BuildContext context,
    ProviderContainer container,
    IllustEntity entity,
  ) async {
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.downloadSubmissionFailed,
    );
    try {
      final submission = await container
          .read(illustDownloadControllerProvider)
          .downloadAll(entity);
      if (context.mounted) {
        showDownloadSubmittedSnackBar(
          context,
          alreadyQueued: submission.group == null,
        );
      }
    } catch (error, stack) {
      AppHaptics.error();
      reportFailure(error, stack);
    }
  }
}

class _CopyImageAction extends CardAction {
  const _CopyImageAction();

  @override
  String get id => 'copy-image';

  @override
  IconData iconFor(CardActionState state, IllustEntity entity) => AppIcons.copy;

  @override
  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  ) => l10n.copyOriginalImage;

  @override
  Future<void> run(
    BuildContext context,
    ProviderContainer container,
    IllustEntity entity,
  ) => copyIllustOriginalImageToClipboard(context, container, entity);
}

class _WatchLaterAction extends CardAction {
  const _WatchLaterAction();

  @override
  String get id => 'watch-later';

  @override
  IconData iconFor(CardActionState state, IllustEntity entity) {
    final saved = _saved(state, entity);
    return saved ? AppIcons.watchLaterFilled : AppIcons.watchLater;
  }

  @override
  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  ) {
    return _saved(state, entity)
        ? l10n.cardActionRemoveWatchLater
        : l10n.cardActionWatchLater;
  }

  @override
  Future<void> run(
    BuildContext context,
    ProviderContainer container,
    IllustEntity entity,
  ) async {
    final store = container.read(watchLaterStoreProvider.notifier);
    // The sheet has closed: the card may be gone by the time a write fails.
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.watchLaterSaveFailed,
    );
    try {
      if (_saved(CardActionState.ofContainer(container), entity)) {
        // The removal keeps the entry's original addedAt and its account:
        // undo puts it back in place, and only on that account's list.
        final removal = await store.removeAll([entity.id]);
        if (removal != null && context.mounted) {
          showUndoSnackBar(
            context,
            context.l10n.watchLaterRemoved,
            onUndo: (undoContainer) => undoContainer
                .read(watchLaterStoreProvider.notifier)
                .restoreAll(removal),
          );
        }
      } else {
        final added = await store.add(entity);
        if (added && context.mounted) {
          showAppSnackBar(context, context.l10n.watchLaterAdded);
        }
      }
    } on Object catch (error, stack) {
      reportFailure(error, stack);
    }
  }

  bool _saved(CardActionState state, IllustEntity entity) =>
      _contains(state.watch(watchLaterStoreProvider).value, entity);

  static bool _contains(List<WatchLaterEntry>? entries, IllustEntity entity) =>
      (entries ?? const []).any((entry) => entry.entity.id == entity.id);
}

/// Soft negative feedback for the local recommendation engine: suppresses the
/// work and adds mild author/tag decay penalties without globally muting the
/// artist or artwork, with exact transactional Undo rollback.
class _NotInterestedAction extends CardAction {
  const _NotInterestedAction({this.preserveLastFeedItem = false});

  final bool preserveLastFeedItem;

  @override
  String get id => 'not-interested';

  bool _disliked(CardActionState state, IllustEntity entity) => state.watch(
    dislikedWorkIdsProvider.select((ids) => ids.contains(entity.id)),
  );

  @override
  IconData iconFor(CardActionState state, IllustEntity entity) =>
      _disliked(state, entity) ? UiIcons.reset : UiIcons.removeCircle;

  @override
  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  ) => _disliked(state, entity)
      ? l10n.cardActionUndoNotInterested
      : l10n.cardActionNotInterested;

  @override
  Future<void> run(
    BuildContext context,
    ProviderContainer container,
    IllustEntity entity,
  ) async {
    final accountId = container
        .read(accountStoreProvider)
        .value
        ?.usableCurrent
        ?.id;
    if (accountId == null) return;
    final alreadyDisliked = container
        .read(dislikedWorkIdsProvider)
        .contains(entity.id);
    final showUndo = deferUndoSnackBar(
      context,
      alreadyDisliked
          ? context.l10n.notInterestedRemoved
          : context.l10n.notInterestedApplied,
    );
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.notInterestedFailed,
    );
    final repo = container.read(recommendationRepositoryProvider);
    final feedKey = (
      type: WorkSubtype.fromIllustType(entity.type) == WorkSubtype.manga
          ? RecommendedContentType.manga
          : RecommendedContentType.illust,
    );

    try {
      if (alreadyDisliked) {
        final removed = await repo.removeSoftDislike(
          accountId: accountId,
          targetKind: SoftDislikeTargetKind.work,
          targetKey: '${entity.id}',
        );
        container
            .read(dislikedWorkIdsProvider.notifier)
            .unmarkDisliked(accountId, entity.id);
        container.read(recommendationMixerProvider).resetSessions(accountId);
        final sameAccount =
            container.read(accountStoreProvider).value?.usableCurrent?.id ==
            accountId;
        if (removed != null && sameAccount) {
          showUndo(
            onUndo: (undoContainer) async {
              await undoContainer
                  .read(recommendationRepositoryProvider)
                  .upsertSoftDislike(accountId: accountId, entry: removed);
              undoContainer
                  .read(dislikedWorkIdsProvider.notifier)
                  .markDisliked(accountId, entity.id);
              undoContainer
                  .read(recommendationMixerProvider)
                  .resetSessions(accountId);
            },
          );
        }
        return;
      }

      final token = await repo.addSoftDislikeForWork(
        accountId: accountId,
        entity: entity,
        tagFold: container.read(recommendationTagFoldProvider),
      );
      container
          .read(dislikedWorkIdsProvider.notifier)
          .markDisliked(accountId, entity.id);

      final sameAccount =
          container.read(accountStoreProvider).value?.usableCurrent?.id ==
          accountId;
      if (!sameAccount) return;

      RecommendedRemovalToken? feedRemoval;
      if (container.read(recommendedFeedProvider(feedKey).exists)) {
        final ids = container.read(recommendedFeedProvider(feedKey)).value?.ids;
        final canRemove =
            ids != null && (!preserveLastFeedItem || ids.length > 1);
        if (canRemove) {
          feedRemoval = container
              .read(recommendedFeedProvider(feedKey).notifier)
              .removeId(entity.id);
        }
      }

      showUndo(
        onUndo: (undoContainer) async {
          await undoContainer
              .read(recommendationRepositoryProvider)
              .undoSoftDislike(token);
          undoContainer
              .read(dislikedWorkIdsProvider.notifier)
              .unmarkDisliked(accountId, entity.id);
          if (feedRemoval != null &&
              undoContainer.read(recommendedFeedProvider(feedKey).exists)) {
            undoContainer
                .read(recommendedFeedProvider(feedKey).notifier)
                .restoreId(entity.id, feedRemoval);
          }
        },
      );
    } on Object catch (error, stack) {
      reportFailure(error, stack);
    }
  }
}

/// Single-work mute stays local (no official endpoint); failures from the
/// server-backed user/tag edits roll back in the store and surface here.
class _MuteWorkAction extends CardAction {
  const _MuteWorkAction();

  @override
  String get id => 'mute-work';

  bool _muted(CardActionState state, IllustEntity entity) => state.watch(
    effectiveMutesProvider.select((s) => s.isWorkMuted(entity.id)),
  );

  @override
  IconData iconFor(CardActionState state, IllustEntity entity) =>
      _muted(state, entity) ? AppIcons.eyeOffFilled : AppIcons.eyeOff;

  @override
  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  ) => _muted(state, entity) ? l10n.unmuteWork : l10n.muteWork;

  @override
  Future<void> run(
    BuildContext context,
    ProviderContainer container,
    IllustEntity entity,
  ) async {
    final store = container.read(muteStoreProvider.notifier);
    // What the list kept for it, so Undo brings that entry back as it was.
    final removed = container.read(muteStoreProvider).works[entity.id];
    final confirm = muteConfirmation(context);
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.muteFailed,
    );
    try {
      if (removed != null) {
        await store.unmuteWork(entity.id);
      } else {
        await store.muteWork(
          MutedWork(
            illustId: entity.id,
            title: entity.title,
            thumbnailUrl: entity.imageUrls.squareMedium,
          ),
        );
      }
    } catch (error, stack) {
      reportFailure(error, stack);
      return;
    }
    if (removed == null) {
      confirm();
    } else if (context.mounted) {
      showUnmuteUndo(context, MuteKey.work(entity.id), work: removed);
    }
  }
}

class _MuteUserAction extends CardAction {
  const _MuteUserAction();

  @override
  String get id => 'mute-user';

  bool _muted(CardActionState state, IllustEntity entity) => state.watch(
    effectiveMutesProvider.select((s) => s.isUserMuted(entity.user.id)),
  );

  @override
  IconData iconFor(CardActionState state, IllustEntity entity) =>
      _muted(state, entity) ? AppIcons.userOffFilled : AppIcons.userOff;

  @override
  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  ) => _muted(state, entity) ? l10n.unmuteAuthor : l10n.muteAuthor;

  @override
  Future<void> run(
    BuildContext context,
    ProviderContainer container,
    IllustEntity entity,
  ) => toggleUserMute(
    context,
    MutedUser(
      userId: entity.user.id,
      name: entity.user.name,
      account: entity.user.account,
      profileImageUrl: entity.user.profileImageUrl,
    ),
  );
}

class ShareIllustAction extends CardAction {
  const ShareIllustAction();

  @override
  String get id => 'share';

  @override
  IconData iconFor(CardActionState state, IllustEntity entity) =>
      AppIcons.share;

  @override
  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  ) => l10n.cardActionShare;

  /// Opens the platform share sheet; on platforms
  /// without one the service falls back to the clipboard and we confirm the
  /// copy with a snackbar so the action is never silent.
  @override
  Future<void> run(
    BuildContext context,
    ProviderContainer container,
    IllustEntity entity, {
    Rect? sharePositionOrigin,
  }) async {
    final outcome = await container
        .read(shareServiceProvider)
        .share(
          SharePayload.illust(
            id: entity.id,
            title: entity.title,
            author: entity.user.name,
          ),
          sharePositionOrigin: sharePositionOrigin != null
              ? clampShareOrigin(context, sharePositionOrigin)
              : shareOriginOf(context),
        );
    if (outcome == ShareOutcome.copiedToClipboard && context.mounted) {
      showAppSnackBar(context, context.l10n.linkCopied);
    }
  }
}
