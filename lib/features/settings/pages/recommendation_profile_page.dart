import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/motion/removal.dart';
import '../../../app/navigation/route_facade.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_menu_button.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../app/widgets/confirm_dialog.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/feed/feed_states.dart';
import '../../../app/widgets/settings/settings_action_tile.dart';
import '../../../app/widgets/settings/settings_anchor.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_menu_tile.dart';
import '../../../app/widgets/settings/settings_tile.dart';
import '../../../app/widgets/settings_load_error.dart';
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
import '../settings_page_scaffold.dart';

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

  /// Runs a pending-guarded row mutation with optional exit animation,
  /// session reset, error rollback, and account-scoped Undo snackbar.
  Future<void> _runUndoableRowMutation({
    required Object key,
    required String accountId,
    required String undoMessage,
    required bool animateExit,
    required Future<Future<void> Function(ProviderContainer)?> Function(
      ProviderContainer container,
    )
    apply,
  }) async {
    if (_pendingKeys.contains(key)) return;
    setState(() => _pendingKeys.add(key));
    final container = ProviderScope.containerOf(context, listen: false);
    final mixer = container.read(recommendationMixerProvider);
    final showUndo = deferUndoSnackBar(context, undoMessage);
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.notInterestedFailed,
    );
    if (animateExit) await _removals.playExit([key]);
    try {
      final undo = await apply(container);
      mixer.resetSessions(accountId);
      if (undo != null &&
          container.read(accountStoreProvider).value?.usableCurrent?.id ==
              accountId) {
        showUndo(
          onUndo: (undoContainer) async {
            await undo(undoContainer);
            undoContainer
                .read(recommendationMixerProvider)
                .resetSessions(accountId);
          },
        );
      }
    } on Object catch (error, stack) {
      if (animateExit && mounted) _removals.restore([key]);
      reportFailure(error, stack);
    } finally {
      if (mounted) setState(() => _pendingKeys.remove(key));
    }
  }

  Future<void> _suppressTarget({
    required Object key,
    required String accountId,
    required ProfileSuppressionKind kind,
    required String targetKey,
    required String displayLabel,
    required String undoMessage,
    required bool animateExit,
  }) => _runUndoableRowMutation(
    key: key,
    accountId: accountId,
    undoMessage: undoMessage,
    animateExit: animateExit,
    apply: (container) async {
      await container
          .read(recommendationRepositoryProvider)
          .addSuppression(
            accountId: accountId,
            suppression: ProfileSuppression(
              contentType: RecommendationContentType.illust,
              targetKind: kind,
              targetKey: targetKey,
              displayLabel: displayLabel,
              createdAt: clock.now().toUtc(),
            ),
          );
      return (ProviderContainer undoContainer) => undoContainer
          .read(recommendationRepositoryProvider)
          .removeSuppression(
            accountId: accountId,
            targetKind: kind,
            targetKey: targetKey,
          );
    },
  );

  Future<void> _removeTag(String accountId, RankedTag tag) => _suppressTarget(
    key: ('tag', tag.canonicalKey),
    accountId: accountId,
    kind: ProfileSuppressionKind.tag,
    targetKey: tag.canonicalKey,
    displayLabel: tag.displayLabel,
    undoMessage: context.l10n.recommendationTagRemoved,
    animateExit: false,
  );

  Future<void> _removeAuthor(String accountId, RankedAuthor author) =>
      _suppressTarget(
        key: ('author', author.authorId),
        accountId: accountId,
        kind: ProfileSuppressionKind.author,
        targetKey: '${author.authorId}',
        displayLabel: author.authorName,
        undoMessage: context.l10n.recommendationAuthorRemoved,
        animateExit: true,
      );

  Future<void> _restoreDislike(String accountId, SoftDislikeEntry entry) =>
      _runUndoableRowMutation(
        key: ('dislike', entry.targetKind, entry.targetKey),
        accountId: accountId,
        undoMessage: context.l10n.recommendationDislikeRestored,
        animateExit: true,
        apply: (container) async {
          final removed = await container
              .read(recommendationRepositoryProvider)
              .removeSoftDislike(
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
          if (removed == null) return null;
          return (ProviderContainer undoContainer) async {
            await undoContainer
                .read(recommendationRepositoryProvider)
                .upsertSoftDislike(accountId: accountId, entry: removed);
            if (workId != null) {
              undoContainer
                  .read(dislikedWorkIdsProvider.notifier)
                  .markDisliked(accountId, workId);
            }
          };
        },
      );

  Future<void> _runMaintenance({
    required String accountId,
    required void Function(bool busy) setBusy,
    required String failedAction,
    required String doneMessage,
    required Future<void> Function(ProviderContainer container) action,
  }) async {
    setState(() => setBusy(true));
    final container = ProviderScope.containerOf(context, listen: false);
    final mixer = container.read(recommendationMixerProvider);
    final reportFailure = deferErrorSnackBar(context, action: failedAction);
    final showDone = deferAppSnackBar(context, doneMessage);
    try {
      await action(container);
      mixer.resetSessions(accountId);
      if (container.read(accountStoreProvider).value?.usableCurrent?.id ==
          accountId) {
        showDone();
      }
    } on Object catch (error, stack) {
      reportFailure(error, stack);
    } finally {
      if (mounted) setState(() => setBusy(false));
    }
  }

  Future<void> _rebuildProfile(String accountId) async {
    if (_rebuilding || _clearing) return;
    final l10n = context.l10n;
    await _runMaintenance(
      accountId: accountId,
      setBusy: (v) => _rebuilding = v,
      failedAction: l10n.recommendationRebuildFailed,
      doneMessage: l10n.recommendationRebuildDone,
      action: (container) => container
          .read(recommendationRepositoryProvider)
          .rebuildFromLocalSources(
            accountId: accountId,
            historyRepository: container.read(historyRepositoryProvider),
            watchLaterRepository: container.read(watchLaterRepositoryProvider),
            lookupEntity: container.read(illustStoreProvider).get,
          ),
    );
  }

  Future<void> _confirmClearData(String accountId) async {
    if (_rebuilding || _clearing) return;
    final l10n = context.l10n;
    final confirmed = await showAppConfirmDialog(
      context,
      scrollable: true,
      title: l10n.recommendationClearConfirmTitle,
      content: l10n.recommendationClearConfirmBody,
      confirmLabel: l10n.recommendationClearData,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _runMaintenance(
      accountId: accountId,
      setBusy: (v) => _clearing = v,
      failedAction: l10n.recommendationClearFailed,
      doneMessage: l10n.recommendationClearDone,
      action: (container) => container
          .read(recommendationRepositoryProvider)
          .clearAccountData(accountId),
    );
  }

  Widget _rowActionButton({
    required Object keyId,
    required String label,
    required String semanticsLabel,
    required VoidCallback onPressed,
  }) {
    if (_pendingKeys.contains(keyId)) return const SettingsRowSpinner();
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
              child: ParfaitSpinner(
                size: 14,
                strokeWidth: 2,
                excludeFromSemantics: true,
              ),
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
    final asyncSettings = ref.watch(settingsProvider);
    final appSettings = asyncSettings.value;
    final Widget body;
    if (asyncSettings.hasError) {
      body = SettingsLoadError(
        error: asyncSettings.error!,
        onRetry: () => ref.read(settingsProvider.notifier).reload(),
      );
    } else if (appSettings == null) {
      body = const FeedLoading();
    } else {
      body = _buildProfileBody(context, appSettings);
    }
    return SettingsPageScaffold(
      title: l10n.recommendationProfileSettings,
      wrapNarrowBody: false,
      body: body,
    );
  }

  Widget _buildProfileBody(BuildContext context, AppSettings appSettings) {
    final l10n = context.l10n;
    final asyncSnapshot = ref.watch(recommendationProfileProvider);
    final illusts = ref.watch(illustStoreProvider);
    final busy = _rebuilding || _clearing;
    return asyncSnapshot.when(
      loading: () => const FeedLoading(),
      error: (error, _) => FeedError(
        title: l10n.recommendationProfileLoadFailed,
        error: error,
        retryLabel: l10n.retry,
        onRetry: () => ref.invalidate(recommendationProfileProvider),
      ),
      data: (snapshot) {
        final accountId = snapshot.accountId;
        final canMutate = accountId != null && !busy;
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
                top: ParfaitSpacing.sm,
                bottom: ParfaitSpacing.xl,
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
                      onChanged: persistSettingUpdate(
                        context,
                        ref,
                        (s, m) => s.copyWith(recommendationMode: m),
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
                      onChanged: persistSettingUpdate(
                        context,
                        ref,
                        (s, t) => s.copyWith(recommendationExploration: t),
                      ),
                    ),
                  ],
                ),
                if (!snapshot.isSignedIn)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      ParfaitSpacing.lg,
                      ParfaitSpacing.xs,
                      ParfaitSpacing.lg,
                      ParfaitSpacing.md,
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
                      ? SettingsEmptyHint(l10n.recommendationEmptyTags)
                      : null,
                  children: [
                    if (tags.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: ParfaitSpacing.md,
                          vertical: ParfaitSpacing.sm,
                        ),
                        child: Wrap(
                          spacing: ParfaitSpacing.sm,
                          runSpacing: ParfaitSpacing.sm,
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
                      ? SettingsEmptyHint(l10n.recommendationEmptyAuthors)
                      : null,
                  children: [
                    for (final author in authors)
                      () {
                        final name = author.authorName.isEmpty
                            ? '#${author.authorId}'
                            : author.authorName;
                        return Removable(
                          id: ('author', author.authorId),
                          child: SettingsActionTile(
                            icon: AppIcons.user,
                            title: Text(
                              name,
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
                                      name,
                                    ),
                                    onPressed: () => unawaited(
                                      _removeAuthor(accountId, author),
                                    ),
                                  ),
                          ),
                        );
                      }(),
                  ],
                ),
                SettingsGroup(
                  setting: Setting.recommendationProfileDislikes,
                  title: Text(l10n.recommendationProfileDislikesSection),
                  footer: dislikes.isEmpty
                      ? SettingsEmptyHint(l10n.recommendationEmptyDislikes)
                      : null,
                  children: [
                    for (final entry in dislikes)
                      () {
                        final title = _dislikeTitle(entry, illusts);
                        final keyId = (
                          'dislike',
                          entry.targetKind,
                          entry.targetKey,
                        );
                        return Removable(
                          id: keyId,
                          child: SettingsActionTile(
                            icon: _dislikeIcon(entry.targetKind),
                            title: Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: _dislikeOpenAction(context, entry),
                            trailing: accountId == null
                                ? null
                                : _rowActionButton(
                                    keyId: keyId,
                                    label: l10n.recommendationRestore,
                                    semanticsLabel: l10n.labelValue(
                                      l10n.recommendationRestore,
                                      title,
                                    ),
                                    onPressed: () => unawaited(
                                      _restoreDislike(accountId, entry),
                                    ),
                                  ),
                          ),
                        );
                      }(),
                  ],
                ),
                SettingsGroup(
                  title: Text(l10n.recommendationProfileMaintenanceSection),
                  children: [
                    SettingsActionTile(
                      setting: Setting.recommendationRebuildProfile,
                      icon: UiIcons.reset,
                      subtitle: Text(l10n.recommendationRebuildHint),
                      enabled: canMutate,
                      trailing: _rebuilding ? const SettingsRowSpinner() : null,
                      onTap: accountId == null
                          ? null
                          : () => unawaited(_rebuildProfile(accountId)),
                    ),
                    anchorSettingsRow(
                      Setting.recommendationClearData,
                      ParfaitRow(
                        leading: Icon(
                          AppIcons.trash,
                          size: SettingsTile.leadingIconSize,
                          color: canMutate ? theme.colors.danger : null,
                        ),
                        title: Text(
                          l10n.recommendationClearData,
                          style: canMutate
                              ? TextStyle(color: theme.colors.danger)
                              : null,
                        ),
                        enabled: canMutate,
                        trailing: _clearing ? const SettingsRowSpinner() : null,
                        onTap: accountId == null
                            ? null
                            : () => unawaited(_confirmClearData(accountId)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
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
