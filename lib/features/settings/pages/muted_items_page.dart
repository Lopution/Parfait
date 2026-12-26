import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/layout/content_widths.dart';
import '../../../app/motion/removal.dart';
import '../../../app/navigation/route_facade.dart';
import '../../../app/person_avatar.dart';
import '../../../app/pixiv_image.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_top_bar.dart' show AppTopBar;
import '../../../app/widgets/parfait_large_title_header.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/feed/muted_cover.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_group_content.dart';
import '../../../app/widgets/unmute_undo.dart';
import '../../../core/entity/illust_store.dart';
import '../../../core/mute/mute_models.dart';
import '../../../core/mute/mute_store.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';

/// Muted items management: tags, users and works are all persisted locally per
/// account. Removing an entry plays its exit animation, persists the update
/// and rolls back on failure — the row reappears and the error is surfaced. An
/// empty author or work group says where those mutes are made.
class MutedItemsPage extends ConsumerStatefulWidget {
  const MutedItemsPage({super.key});

  @override
  ConsumerState<MutedItemsPage> createState() => _MutedItemsPageState();
}

class _MutedItemsPageState extends ConsumerState<MutedItemsPage>
    with SettingsBusyMixin {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _removals = RemovalController();
  String? _tagError;

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    _removals.dispose();
    super.dispose();
  }

  /// The row leaves first, then the unmute is sent; a failed write brings
  /// the row back with the error, a landed one offers Undo. User and work
  /// unmutes pass the removed [user] or [work] so Undo can mute it again.
  Future<void> _unmute(
    MuteKey key,
    Future<void> Function() action, {
    MutedUser? user,
    MutedWork? work,
  }) async {
    await _removals.playExit([key]);
    try {
      await action();
      if (mounted) showUnmuteUndo(context, key, user: user, work: work);
    } on Object catch (error) {
      _removals.restore([key]);
      if (mounted) {
        showErrorSnackBar(
          context,
          action: context.l10n.muteFailed,
          error: error,
        );
      }
    }
  }

  void _setTagError(String message) {
    setState(() => _tagError = message);
    reportFieldError(context, _focusNode, message);
  }

  Future<void> _addTag(String value) async {
    if (isBusy) return;
    final tag = value.trim();
    final l10n = context.l10n;
    if (tag.isEmpty) {
      _setTagError(l10n.mutedTagEmpty);
      return;
    }
    if (ref.read(muteStoreProvider).isTagMuted(tag)) {
      _setTagError(l10n.mutedTagAlreadyExists);
      return;
    }
    setState(() => _tagError = null);
    await runBusy(() async {
      try {
        await ref.read(muteStoreProvider.notifier).muteTag(tag);
        if (mounted && _controller.text.trim() == tag) _controller.clear();
      } on Object catch (error) {
        if (mounted) {
          showErrorSnackBar(context, action: l10n.muteFailed, error: error);
        }
      }
    });
  }

  /// Unmute affordance: a text button, since no icon says "unmute" (an
  /// eye read as "view"). Screen readers hear what it unmutes. While the
  /// write is in flight the slot shows a spinner instead of a dead
  /// disabled button so the pending state is visible.
  Widget _unmuteTrailing({
    required bool pending,
    required String semanticsLabel,
    required VoidCallback onPressed,
  }) {
    if (pending) return const SettingsRowSpinner();
    return ParfaitButton.quiet(
      onPressed: onPressed,
      child: Text(context.l10n.unmuteTag, semanticsLabel: semanticsLabel),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = ref.watch(muteStoreProvider);
    final store = ref.read(muteStoreProvider.notifier);
    final tags = state.tags.toList()..sort();
    final users = state.users.values.toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final works = state.works.values.toList()
      ..sort((a, b) => a.illustId.compareTo(b.illustId));
    // Works muted before titles were kept fall back to a loaded copy.
    final illusts = ref.watch(illustStoreProvider);
    final paperSurface = settingsPageSurface(context);
    return ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: ContentWidths.settings,
        largeTitle: true,
        scrollableLargeTitle: true,
        title: Text(l10n.mutedItemsSettings),
      ),
      body: RemovalScope(
        controller: _removals,
        child: settingsNarrowBody(
          settingsScrollList(
            children: [
              ParfaitLargeTitleHeader(title: Text(l10n.mutedItemsSettings)),
              SettingsGroup(
                setting: Setting.mutedTags,
                title: Text(l10n.mutedTagsSection),
                children: [
                  SettingsGroupContent(
                    child: ParfaitTextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      labelText: l10n.muteTagInputHint,
                      errorText: _tagError,
                      onChanged: (_) {
                        if (_tagError != null) setState(() => _tagError = null);
                      },
                      suffix: ParfaitButton.iconCircle(
                        tooltip: l10n.add,
                        icon: UiIcons.add,
                        loading: isBusy,
                        onPressed: () => unawaited(_addTag(_controller.text)),
                      ),
                      onSubmitted: _addTag,
                    ),
                  ),
                  for (final tag in tags)
                    Removable(
                      id: MuteKey.tag(tag),
                      child: ParfaitRow(
                        dense: true,
                        title: Text(tag),
                        onTap: () => openTagSearch(context, tag),
                        trailing: _unmuteTrailing(
                          pending: state.pending.contains(MuteKey.tag(tag)),
                          semanticsLabel: l10n.unmuteTag,
                          onPressed: () => unawaited(
                            _unmute(
                              MuteKey.tag(tag),
                              () => store.toggleTag(tag),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              SettingsGroup(
                setting: Setting.mutedUsers,
                title: Text(l10n.mutedUsersSection),
                footer: users.isEmpty
                    ? SettingsEmptyHint(l10n.mutedEmpty)
                    : null,
                children: [
                  for (final user in users)
                    Removable(
                      id: MuteKey.user(user.userId),
                      child: ParfaitRow(
                        leading: PersonAvatar(
                          imageUrl: user.profileImageUrl,
                          radius: 20,
                        ),
                        title: Text(user.name),
                        subtitle: user.account == null
                            ? null
                            : Text('@${user.account}'),
                        onTap: () => openUser(context, user.userId),
                        trailing: _unmuteTrailing(
                          pending: state.pending.contains(
                            MuteKey.user(user.userId),
                          ),
                          semanticsLabel: l10n.unmuteAuthor,
                          onPressed: () => unawaited(
                            _unmute(
                              MuteKey.user(user.userId),
                              () => store.toggleUser(user),
                              user: user,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              SettingsGroup(
                setting: Setting.mutedWorks,
                title: Text(l10n.mutedWorksSection),
                footer: works.isEmpty
                    ? SettingsEmptyHint(l10n.mutedEmpty)
                    : null,
                children: [
                  for (final work in works)
                    Removable(
                      id: MuteKey.work(work.illustId),
                      child: ParfaitRow(
                        leading: _MutedThumbnail(
                          url:
                              work.thumbnailUrl ??
                              illusts
                                  .get(work.illustId)
                                  ?.imageUrls
                                  .squareMedium,
                        ),
                        title: Text(
                          work.title ??
                              illusts.get(work.illustId)?.title ??
                              '#${work.illustId}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => openIllust(context, work.illustId),
                        trailing: _unmuteTrailing(
                          pending: state.pending.contains(
                            MuteKey.work(work.illustId),
                          ),
                          semanticsLabel: l10n.unmuteWork,
                          onPressed: () => unawaited(
                            _unmute(
                              MuteKey.work(work.illustId),
                              () => store.unmuteWork(work.illustId),
                              work: work,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A muted work's square thumbnail, blurred like its card ([MutedCover]):
/// the user muted it, so the list does not show it plainly either. Works
/// muted before thumbnails were kept get a placeholder.
class _MutedThumbnail extends StatelessWidget {
  const _MutedThumbnail({required this.url});

  final String? url;

  static const double _size = 48;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.of(context).colors;
    final url = this.url;
    return ClipRSuperellipse(
      borderRadius: ParfaitShape.cover,
      child: SizedBox.square(
        dimension: _size,
        child: url == null
            ? ColoredBox(
                color: colors.surfaces.insetDeep,
                child: Icon(AppIcons.illust, color: colors.textSecondary),
              )
            : PixivImage(
                url: url,
                width: _size,
                height: _size,
                memCacheWidth: PixivImage.decodeWidthOf(context, _size),
                blur: MutedCover.blurSigma,
              ),
      ),
    );
  }
}
