import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/layout/content_widths.dart';
import '../../../app/motion/app_overlays.dart';
import '../../../app/motion/removal.dart';
import '../../../app/motion/state_fade.dart';
import '../../../app/navigation/route_facade.dart';
import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_menu_button.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/danger_filled_button.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/feed/feed_states.dart';
import '../../../app/widgets/settings/settings_action_tile.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_menu_tile.dart';
import '../../../app/widgets/undo_snack_bar.dart';
import '../../../core/auth/account_store.dart';
import '../../../core/entity/illust_store.dart';
import '../../../core/history/history_repository.dart';
import '../../../core/recommendation/recommendation_models.dart';
import '../../../core/recommendation/recommendation_providers.dart';
import '../../../core/settings/app_settings.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/watchlater/watch_later_store.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';

/// Transparent local taste-profile management page (`/settings/browse/recommendation`).
///
/// Surfaces learned preferred tags, learned preferred artists, active soft-
/// dislike entries, and atomic rebuild/clear maintenance controls. Every
/// single-row removal uses [RemovalScope] + reversible Undo; destructive data
/// clearing confirms via [ParfaitDialog].
class RecommendationProfilePage extends ConsumerStatefulWidget {
  const RecommendationProfilePage({super.key});

  @override
  ConsumerState<RecommendationProfilePage> createState() =>
      _RecommendationProfilePageState();
}

class _RecommendationProfilePageState
    extends ConsumerState<RecommendationProfilePage> {
  static const int _maxDisplayTags = 10;
  static const int _maxDisplayAuthors = 6;

  final _removals = RemovalController();
  final _pendingKeys = <Object>{};
  bool _rebuilding = false;
  bool _clearing = false;

  @override
  void dispose() {
    _removals.dispose();
    super.dispose();
  }

  Future<void> _removeTag(String accountId, RankedTag tag) async {
    final pendingKey = ('tag', tag.canonicalKey);
    if (_pendingKeys.contains(pendingKey)) return;
    setState(() => _pendingKeys.add(pendingKey));
    final container = ProviderScope.containerOf(context, listen: false);
    final repo = container.read(recommendationRepositoryProvider);
    final mixer = container.read(recommendationMixerProvider);
    final showUndo = deferUndoSnackBar(
      context,
      context.l10n.recommendationTagRemoved,
    );
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.notInterestedFailed,
    );
    try {
      await repo.addSuppression(
        accountId: accountId,
        suppression: ProfileSuppression(
          contentType: RecommendationContentType.illust,
          targetKind: ProfileSuppressionKind.tag,
          targetKey: tag.canonicalKey,
          displayLabel: tag.displayLabel,
          createdAt: clock.now().toUtc(),
        ),
      );
      mixer.resetSessions(accountId);
      if (container.read(accountStoreProvider).value?.usableCurrent?.id ==
          accountId) {
        showUndo(
          onUndo: (undoContainer) async {
            await undoContainer
                .read(recommendationRepositoryProvider)
                .removeSuppression(
                  accountId: accountId,
                  targetKind: ProfileSuppressionKind.tag,
                  targetKey: tag.canonicalKey,
                );
            undoContainer
                .read(recommendationMixerProvider)
                .resetSessions(accountId);
          },
        );
      }
    } on Object catch (error, stack) {
      reportFailure(error, stack);
    } finally {
      if (mounted) {
        setState(() => _pendingKeys.remove(pendingKey));
      }
    }
  }

  Future<void> _removeAuthor(String accountId, RankedAuthor author) async {
    final removalKey = ('author', author.authorId);
    if (_pendingKeys.contains(removalKey)) return;
    setState(() => _pendingKeys.add(removalKey));
    final container = ProviderScope.containerOf(context, listen: false);
    final repo = container.read(recommendationRepositoryProvider);
    final mixer = container.read(recommendationMixerProvider);
    final showUndo = deferUndoSnackBar(
      context,
      context.l10n.recommendationAuthorRemoved,
    );
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.notInterestedFailed,
    );
    await _removals.playExit([removalKey]);
    try {
      await repo.addSuppression(
        accountId: accountId,
        suppression: ProfileSuppression(
          contentType: RecommendationContentType.illust,
          targetKind: ProfileSuppressionKind.author,
          targetKey: '${author.authorId}',
          displayLabel: author.authorName,
          createdAt: clock.now().toUtc(),
        ),
      );
      mixer.resetSessions(accountId);
      if (container.read(accountStoreProvider).value?.usableCurrent?.id ==
          accountId) {
        showUndo(
          onUndo: (undoContainer) async {
            await undoContainer
                .read(recommendationRepositoryProvider)
                .removeSuppression(
                  accountId: accountId,
                  targetKind: ProfileSuppressionKind.author,
                  targetKey: '${author.authorId}',
                );
            undoContainer
                .read(recommendationMixerProvider)
                .resetSessions(accountId);
          },
        );
      }
    } on Object catch (error, stack) {
      if (mounted) _removals.restore([removalKey]);
      reportFailure(error, stack);
    } finally {
      if (mounted) {
        setState(() => _pendingKeys.remove(removalKey));
      }
    }
  }

  Future<void> _restoreDislike(String accountId, SoftDislikeEntry entry) async {
    final removalKey = ('dislike', entry.targetKind, entry.targetKey);
    if (_pendingKeys.contains(removalKey)) return;
    setState(() => _pendingKeys.add(removalKey));
    final container = ProviderScope.containerOf(context, listen: false);
    final repo = container.read(recommendationRepositoryProvider);
    final mixer = container.read(recommendationMixerProvider);
    final showUndo = deferUndoSnackBar(
      context,
      context.l10n.recommendationDislikeRestored,
    );
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.notInterestedFailed,
    );
    await _removals.playExit([removalKey]);
    try {
      final removed = await repo.removeSoftDislike(
        accountId: accountId,
        targetKind: entry.targetKind,
        targetKey: entry.targetKey,
        contentType: entry.contentType,
      );
      final workId = entry.targetKind == SoftDislikeTargetKind.work
          ? int.tryParse(entry.targetKey)
          : null;
      if (workId != null) {
        container
            .read(dislikedWorkIdsProvider.notifier)
            .unmarkDisliked(accountId, workId);
      }
      mixer.resetSessions(accountId);
      if (removed != null &&
          container.read(accountStoreProvider).value?.usableCurrent?.id ==
              accountId) {
        showUndo(
          onUndo: (undoContainer) async {
            await undoContainer
                .read(recommendationRepositoryProvider)
                .upsertSoftDislike(accountId: accountId, entry: removed);
            if (workId != null) {
              undoContainer
                  .read(dislikedWorkIdsProvider.notifier)
                  .markDisliked(accountId, workId);
            }
            undoContainer
                .read(recommendationMixerProvider)
                .resetSessions(accountId);
          },
        );
      }
    } on Object catch (error, stack) {
      if (mounted) _removals.restore([removalKey]);
      reportFailure(error, stack);
    } finally {
      if (mounted) {
        setState(() => _pendingKeys.remove(removalKey));
      }
    }
  }

  Future<void> _rebuildProfile(String accountId) async {
    if (_rebuilding || _clearing) return;
    setState(() => _rebuilding = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final repo = container.read(recommendationRepositoryProvider);
    final mixer = container.read(recommendationMixerProvider);
    final history = container.read(historyRepositoryProvider);
    final watchLater = container.read(watchLaterRepositoryProvider);
    final illustStore = container.read(illustStoreProvider);
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.recommendationRebuildFailed,
    );
    final showDone = deferAppSnackBar(
      context,
      context.l10n.recommendationRebuildDone,
    );
    try {
      await repo.rebuildFromLocalSources(
        accountId: accountId,
        historyRepository: history,
        watchLaterRepository: watchLater,
        lookupEntity: illustStore.get,
      );
      mixer.resetSessions(accountId);
      if (container.read(accountStoreProvider).value?.usableCurrent?.id ==
          accountId) {
        showDone();
      }
    } on Object catch (error, stack) {
      reportFailure(error, stack);
    } finally {
      if (mounted) setState(() => _rebuilding = false);
    }
  }

  Future<void> _confirmClearData(String accountId) async {
    if (_rebuilding || _clearing) return;
    final l10n = context.l10n;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => ParfaitDialog(
        scrollable: true,
        title: Text(l10n.recommendationClearConfirmTitle),
        content: Text(l10n.recommendationClearConfirmBody),
        actions: [
          ParfaitButton.quiet(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          DangerFilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.confirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _clearing = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final repo = container.read(recommendationRepositoryProvider);
    final mixer = container.read(recommendationMixerProvider);
    final reportFailure = deferErrorSnackBar(
      context,
      action: l10n.recommendationClearFailed,
    );
    final showDone = deferAppSnackBar(context, l10n.recommendationClearDone);
    try {
      await repo.clearAccountData(accountId);
      mixer.resetSessions(accountId);
      if (container.read(accountStoreProvider).value?.usableCurrent?.id ==
          accountId) {
        showDone();
      }
    } on Object catch (error, stack) {
      reportFailure(error, stack);
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Widget _rowActionButton({
    required Object keyId,
    required String label,
    required String semanticsLabel,
    required VoidCallback onPressed,
  }) {
    if (_pendingKeys.contains(keyId)) {
      return const SizedBox(
        width: 24,
        height: 24,
        child: Center(child: ParfaitSpinner(size: 18, strokeWidth: 2)),
      );
    }
    return ParfaitButton.quiet(
      onPressed: onPressed,
      child: Text(label, semanticsLabel: semanticsLabel),
    );
  }

  Widget _buildTagChip({
    required BuildContext context,
    required String? accountId,
    required RankedTag tag,
  }) {
    final l10n = context.l10n;
    final key = ('tag', tag.canonicalKey);
    final pending = _pendingKeys.contains(key);
    return ParfaitChip(
      label: Text(
        '#${tag.displayLabel}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () => openTagSearch(context, tag.displayLabel),
      onDeleted: accountId == null || pending
          ? null
          : () => unawaited(_removeTag(accountId, tag)),
      trailing: pending
          ? const SizedBox(
              width: 16,
              height: 16,
              child: ParfaitSpinner(size: 14, strokeWidth: 2),
            )
          : null,
      deleteTooltip: l10n.labelValue(
        l10n.recommendationRemove,
        tag.displayLabel,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final paperSurface = settingsPageSurface(context);
    final asyncSnapshot = ref.watch(recommendationProfileProvider);
    final appSettings =
        ref.watch(settingsProvider).value ?? AppSettings.defaults();
    final illusts = ref.watch(illustStoreProvider);
    final busy = _rebuilding || _clearing;

    return ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: ContentWidths.settings,
        title: Text(l10n.recommendationProfileSettings),
      ),
      body: asyncSnapshot.when(
        loading: () => const FeedLoading(),
        error: (error, _) => FeedError(
          title: l10n.recommendationProfileLoadFailed,
          error: error,
          retryLabel: l10n.retry,
          onRetry: () => ref.invalidate(recommendationProfileProvider),
        ),
        data: (snapshot) {
          final accountId = snapshot.accountId;
          final tags = snapshot.profile.topTags
              .take(_maxDisplayTags)
              .toList(growable: false);
          final authors = snapshot.profile.topAuthors
              .take(_maxDisplayAuthors)
              .toList(growable: false);
          final dislikes = snapshot.softDislikes;
          final theme = ParfaitTheme.of(context);

          return RemovalScope(
            controller: _removals,
            child: settingsNarrowBody(
              ListView(
                padding: const EdgeInsets.only(
                  top: FuncSpacing.sm,
                  bottom: FuncSpacing.xl,
                ),
                children: [
                  SettingsGroup(
                    children: [
                      SettingsMenuTile<RecommendationMode>(
                        setting: Setting.recommendationMode,
                        value: appSettings.recommendationMode,
                        options: [
                          AppMenuEntry(
                            value: RecommendationMode.official,
                            label: l10n.recommendationModeOfficial,
                          ),
                          AppMenuEntry(
                            value: RecommendationMode.personalized,
                            label: l10n.recommendationModePersonalized,
                          ),
                        ],
                        onChanged: (mode) => persistSettings(
                          context,
                          () => ref
                              .read(settingsProvider.notifier)
                              .setRecommendationMode(mode),
                        ),
                      ),
                      SettingsMenuTile<ExplorationTilt>(
                        setting: Setting.recommendationExploration,
                        value: appSettings.recommendationExploration,
                        options: [
                          for (final tilt in ExplorationTilt.values)
                            AppMenuEntry(
                              value: tilt,
                              label: _explorationText(context, tilt),
                            ),
                        ],
                        onChanged: (tilt) => persistSettings(
                          context,
                          () => ref
                              .read(settingsProvider.notifier)
                              .setRecommendationExploration(tilt),
                        ),
                      ),
                    ],
                  ),
                  if (!snapshot.isSignedIn)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        FuncSpacing.lg,
                        FuncSpacing.xs,
                        FuncSpacing.lg,
                        FuncSpacing.md,
                      ),
                      child: Text(
                        l10n.recommendationSignedOutHint,
                        style: theme.typography.bodyMedium.copyWith(
                          color: theme.colors.textSecondary,
                        ),
                      ),
                    ),
                  SettingsGroup(
                    setting: Setting.recommendationProfileTags,
                    title: Text(l10n.recommendationProfileTagsSection),
                    footer: tags.isEmpty
                        ? _EmptyHint(l10n.recommendationEmptyTags)
                        : null,
                    children: [
                      if (tags.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: FuncSpacing.md,
                            vertical: FuncSpacing.sm,
                          ),
                          child: Wrap(
                            spacing: FuncSpacing.sm,
                            children: [
                              for (final tag in tags)
                                _buildTagChip(
                                  context: context,
                                  accountId: accountId,
                                  tag: tag,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  SettingsGroup(
                    setting: Setting.recommendationProfileAuthors,
                    title: Text(l10n.recommendationProfileAuthorsSection),
                    footer: authors.isEmpty
                        ? _EmptyHint(l10n.recommendationEmptyAuthors)
                        : null,
                    children: [
                      for (final author in authors)
                        Removable(
                          id: ('author', author.authorId),
                          child: SettingsActionTile(
                            icon: AppIcons.user,
                            title: Text(
                              author.authorName.isEmpty
                                  ? '#${author.authorId}'
                                  : author.authorName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () => openUser(context, author.authorId),
                            trailing: accountId == null
                                ? null
                                : _rowActionButton(
                                    keyId: ('author', author.authorId),
                                    label: l10n.recommendationRemove,
                                    semanticsLabel: l10n.labelValue(
                                      l10n.recommendationRemove,
                                      author.authorName.isEmpty
                                          ? '#${author.authorId}'
                                          : author.authorName,
                                    ),
                                    onPressed: () => unawaited(
                                      _removeAuthor(accountId, author),
                                    ),
                                  ),
                          ),
                        ),
                    ],
                  ),
                  SettingsGroup(
                    setting: Setting.recommendationProfileDislikes,
                    title: Text(l10n.recommendationProfileDislikesSection),
                    footer: dislikes.isEmpty
                        ? _EmptyHint(l10n.recommendationEmptyDislikes)
                        : null,
                    children: [
                      for (final entry in dislikes)
                        Removable(
                          id: ('dislike', entry.targetKind, entry.targetKey),
                          child: SettingsActionTile(
                            icon: _dislikeIcon(entry.targetKind),
                            title: Text(
                              _dislikeTitle(entry, illusts),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: _dislikeOpenAction(context, entry),
                            trailing: accountId == null
                                ? null
                                : _rowActionButton(
                                    keyId: (
                                      'dislike',
                                      entry.targetKind,
                                      entry.targetKey,
                                    ),
                                    label: l10n.recommendationRestore,
                                    semanticsLabel: l10n.labelValue(
                                      l10n.recommendationRestore,
                                      _dislikeTitle(entry, illusts),
                                    ),
                                    onPressed: () => unawaited(
                                      _restoreDislike(accountId, entry),
                                    ),
                                  ),
                          ),
                        ),
                    ],
                  ),
                  SettingsGroup(
                    title: Text(l10n.recommendationProfileMaintenanceSection),
                    children: [
                      SettingsActionTile(
                        setting: Setting.recommendationRebuildProfile,
                        icon: UiIcons.reset,
                        subtitle: Text(l10n.recommendationRebuildHint),
                        enabled: accountId != null && !busy,
                        trailing: _rebuilding
                            ? const SizedBox(
                                width: 24,
                                height: 24,
                                child: Center(
                                  child: ParfaitSpinner(
                                    size: 18,
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                            : null,
                        onTap: accountId == null
                            ? null
                            : () => unawaited(_rebuildProfile(accountId)),
                      ),
                      SettingsActionTile(
                        setting: Setting.recommendationClearData,
                        icon: AppIcons.trash,
                        enabled: accountId != null && !busy,
                        trailing: _clearing
                            ? const SizedBox(
                                width: 24,
                                height: 24,
                                child: Center(
                                  child: ParfaitSpinner(
                                    size: 18,
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                            : null,
                        onTap: accountId == null
                            ? null
                            : () => unawaited(_confirmClearData(accountId)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

String _explorationText(BuildContext context, ExplorationTilt tilt) =>
    switch (tilt) {
      ExplorationTilt.focused => context.l10n.recommendationExplorationFocused,
      ExplorationTilt.balanced =>
        context.l10n.recommendationExplorationBalanced,
      ExplorationTilt.explore => context.l10n.recommendationExplorationExplore,
    };

IconData _dislikeIcon(SoftDislikeTargetKind kind) => switch (kind) {
  SoftDislikeTargetKind.work => AppIcons.illust,
  SoftDislikeTargetKind.author => AppIcons.user,
  SoftDislikeTargetKind.tag => AppIcons.tag,
};

String _dislikeTitle(SoftDislikeEntry entry, IllustStore illusts) {
  if (entry.displayLabel.isNotEmpty) return entry.displayLabel;
  if (entry.targetKind == SoftDislikeTargetKind.work) {
    final workId = int.tryParse(entry.targetKey);
    if (workId != null) {
      return illusts.get(workId)?.title ?? '#$workId';
    }
  }
  if (entry.targetKind == SoftDislikeTargetKind.author) {
    return '#${entry.targetKey}';
  }
  return entry.targetKey;
}

VoidCallback? _dislikeOpenAction(BuildContext context, SoftDislikeEntry entry) {
  switch (entry.targetKind) {
    case SoftDislikeTargetKind.work:
      final workId = int.tryParse(entry.targetKey);
      return workId == null ? null : () => openIllust(context, workId);
    case SoftDislikeTargetKind.author:
      final userId = int.tryParse(entry.targetKey);
      return userId == null ? null : () => openUser(context, userId);
    case SoftDislikeTargetKind.tag:
      final label = entry.displayLabel.isNotEmpty
          ? entry.displayLabel
          : entry.targetKey;
      return () => openTagSearch(context, label);
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return StateFade.onMount(child: Text(text));
  }
}
