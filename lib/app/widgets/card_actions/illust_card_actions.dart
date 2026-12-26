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
    const _StaticAction(_StaticKind.download, 'download', AppIcons.download),
    if (isDesktopImageClipboardSupported) copyImageCardAction,
    watchLaterCardAction,
    if (showNotInterested) notInterestedCardAction,
    ...muteCardActions,
    const ShareIllustAction(),
  ];
});

/// Desktop card/detail action that copies the artwork's first page original
/// image to the system clipboard.
const CardAction copyImageCardAction = _StaticAction(
  _StaticKind.copyImage,
  'copy-image',
  AppIcons.copy,
);

// The detail page's ⋮ menu carries these too, so none of them needs the
// long-press. Download and share have detail buttons of their own.

const CardAction watchLaterCardAction = _ToggleAction(
  _ToggleKind.watchLater,
  'watch-later',
  AppIcons.watchLaterFilled,
  AppIcons.watchLater,
);

/// Soft-dislike action for card menus when personalized recommendations are on.
const CardAction notInterestedCardAction = _ToggleAction(
  _ToggleKind.notInterested,
  'not-interested',
  UiIcons.reset,
  UiIcons.removeCircle,
);

/// Detail ⋮ menu variant that avoids emptying a 1-item detail pager underneath.
const CardAction detailNotInterestedCardAction = _ToggleAction(
  _ToggleKind.detailNotInterested,
  'not-interested',
  UiIcons.reset,
  UiIcons.removeCircle,
);

/// Mute the work, mute its author.
const List<CardAction> muteCardActions = [
  _ToggleAction(
    _ToggleKind.muteWork,
    'mute-work',
    AppIcons.eyeOffFilled,
    AppIcons.eyeOff,
  ),
  _ToggleAction(
    _ToggleKind.muteUser,
    'mute-user',
    AppIcons.userOffFilled,
    AppIcons.userOff,
  ),
];

enum _ToggleKind {
  watchLater,
  notInterested,
  detailNotInterested,
  muteWork,
  muteUser,
}

class _ToggleAction extends ToggleCardAction {
  const _ToggleAction(this.kind, this.id, this.activeIcon, this.inactiveIcon);
  final _ToggleKind kind;
  @override
  final String id;
  @override
  final IconData activeIcon;
  @override
  final IconData inactiveIcon;

  (String, String) _labels(AppLocalizations l10n) => switch (kind) {
    _ToggleKind.watchLater => (
      l10n.cardActionRemoveWatchLater,
      l10n.cardActionWatchLater,
    ),
    _ToggleKind.notInterested || _ToggleKind.detailNotInterested => (
      l10n.cardActionUndoNotInterested,
      l10n.cardActionNotInterested,
    ),
    _ToggleKind.muteWork => (l10n.unmuteWork, l10n.muteWork),
    _ToggleKind.muteUser => (l10n.unmuteAuthor, l10n.muteAuthor),
  };

  @override
  String activeLabel(AppLocalizations l10n) => _labels(l10n).$1;
  @override
  String inactiveLabel(AppLocalizations l10n) => _labels(l10n).$2;

  @override
  bool isActive(CardActionState state, IllustEntity entity) => switch (kind) {
    _ToggleKind.watchLater =>
      (state.watch(watchLaterStoreProvider).value ?? const []).any(
        (entry) => entry.entity.id == entity.id,
      ),
    _ToggleKind.notInterested || _ToggleKind.detailNotInterested => state.watch(
      dislikedWorkIdsProvider.select((ids) => ids.contains(entity.id)),
    ),
    _ToggleKind.muteWork => state.watch(
      effectiveMutesProvider.select((s) => s.isWorkMuted(entity.id)),
    ),
    _ToggleKind.muteUser => state.watch(
      effectiveMutesProvider.select((s) => s.isUserMuted(entity.user.id)),
    ),
  };

  @override
  Future<void> run(BuildContext ctx, ProviderContainer c, IllustEntity e) =>
      switch (kind) {
        _ToggleKind.watchLater => _runWatchLater(ctx, c, e),
        _ToggleKind.notInterested => _toggleNotInterested(ctx, c, e, false),
        _ToggleKind.detailNotInterested => _toggleNotInterested(
          ctx,
          c,
          e,
          true,
        ),
        _ToggleKind.muteWork => _runMuteWork(ctx, c, e),
        _ToggleKind.muteUser => toggleUserMute(
          ctx,
          MutedUser(
            userId: e.user.id,
            name: e.user.name,
            account: e.user.account,
            profileImageUrl: e.user.profileImageUrl,
          ),
        ),
      };
}

enum _StaticKind { download, copyImage }

class _StaticAction extends StaticCardAction {
  const _StaticAction(this.kind, this.id, this.icon);
  final _StaticKind kind;
  @override
  final String id;
  @override
  final IconData icon;

  @override
  String label(AppLocalizations l10n) => switch (kind) {
    _StaticKind.download => l10n.cardActionDownload,
    _StaticKind.copyImage => l10n.copyOriginalImage,
  };

  @override
  Future<void> run(
    BuildContext context,
    ProviderContainer container,
    IllustEntity entity,
  ) => switch (kind) {
    _StaticKind.copyImage => copyIllustOriginalImageToClipboard(
      context,
      container,
      entity,
    ),
    _StaticKind.download => () async {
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
    }(),
  };
}

Future<void> _runWatchLater(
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
    if ((container.read(watchLaterStoreProvider).value ?? const []).any(
      (entry) => entry.entity.id == entity.id,
    )) {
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

/// Soft negative feedback for the local recommendation engine: suppresses the
/// work and adds mild author/tag decay penalties without globally muting the
/// artist or artwork, with exact transactional Undo rollback.
Future<void> _toggleNotInterested(
  BuildContext context,
  ProviderContainer container,
  IllustEntity entity,
  bool preserveLastFeedItem,
) async {
  final accountId = container
      .read(accountStoreProvider)
      .value
      ?.usableCurrent
      ?.id;
  if (accountId == null) return;
  bool sameAccount() =>
      container.read(accountStoreProvider).value?.usableCurrent?.id ==
      accountId;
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
  void setMarked(ProviderContainer c, bool marked) {
    final notifier = c.read(dislikedWorkIdsProvider.notifier);
    marked
        ? notifier.markDisliked(accountId, entity.id)
        : notifier.unmarkDisliked(accountId, entity.id);
  }

  try {
    if (alreadyDisliked) {
      final removed = await repo.removeSoftDislike(
        accountId: accountId,
        targetKind: SoftDislikeTargetKind.work,
        targetKey: '${entity.id}',
      );
      setMarked(container, false);
      container.read(recommendationMixerProvider).resetSessions(accountId);
      if (removed != null && sameAccount()) {
        showUndo(
          onUndo: (uc) async {
            await uc
                .read(recommendationRepositoryProvider)
                .upsertSoftDislike(accountId: accountId, entry: removed);
            setMarked(uc, true);
            uc.read(recommendationMixerProvider).resetSessions(accountId);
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
    setMarked(container, true);
    if (!sameAccount()) return;

    final feed = recommendedFeedProvider(feedKey);
    final ids = container.read(feed.exists)
        ? container.read(feed).value?.ids
        : null;
    final feedRemoval = ids != null && (!preserveLastFeedItem || ids.length > 1)
        ? container.read(feed.notifier).removeId(entity.id)
        : null;
    showUndo(
      onUndo: (uc) async {
        await uc.read(recommendationRepositoryProvider).undoSoftDislike(token);
        setMarked(uc, false);
        if (feedRemoval != null && uc.read(feed.exists)) {
          uc.read(feed.notifier).restoreId(entity.id, feedRemoval);
        }
      },
    );
  } on Object catch (error, stack) {
    reportFailure(error, stack);
  }
}

/// Single-work mute stays local (no official endpoint); failures from the
/// server-backed user/tag edits roll back in the store and surface here.
Future<void> _runMuteWork(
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

class ShareIllustAction extends StaticCardAction {
  const ShareIllustAction();

  @override
  String get id => 'share';
  @override
  IconData get icon => AppIcons.share;
  @override
  String label(AppLocalizations l10n) => l10n.cardActionShare;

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
