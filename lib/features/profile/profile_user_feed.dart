import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/format/content_locale.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/layout/card_columns.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/person_avatar.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/follow_switch_button.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/profile/profile_feed_controller.dart';
import '../../core/profile/profile_models.dart';
import '../../core/user/user_entity.dart';
import '../../core/user/user_store.dart';
import '../../l10n/context.dart';

class ProfileUserFeed extends ConsumerWidget {
  const ProfileUserFeed({
    super.key,
    required this.feedKey,
    this.isNested = true,
  });

  final ProfileFeedKey feedKey;

  /// True inside [UserPage]'s `NestedScrollView`; false on standalone pages.
  final bool isNested;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = profileUserFeedProvider(feedKey);
    controller() => ref.read(provider.notifier);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: l10n.profileLoadFailed,
      retryLabel: l10n.profileRetry,
      useBodySnapshot: false,
      listenRefreshError: false,
      loadingBuilder: (_) => UserListSkeleton(label: l10n.profileLoading),
      dataBuilder: (context, ref, feed) {
        final users = ref
            .watch(
              userStoreProvider.select(
                (store) => StoredEntities(store, feed.ids),
              ),
            )
            .items;
        return PagedFeedScrollHost(
          itemCount: feed.ids.length,
          isNested: isNested,
          deferredCache: false,
          scrollKey: PageStorageKey(feedKey),
          restorationId: 'profile-${feedKey.toString()}',
          onRefresh: () => controller().refresh(),
          onLoadMore: () => controller().loadMore(),
          slivers: [
            if (users.isEmpty)
              // Match the works tab: the empty state centres in the
              // remaining viewport instead of sitting as a small block
              // at the top of the scroll area.
              SliverFillRemaining(
                hasScrollBody: false,
                child: FeedEmpty(
                  icon: UiIcons.inbox,
                  title: l10n.profileItemsEmpty,
                ),
              )
            else
              SliverCardList(
                itemCount: users.length,
                items: users,
                itemBuilder: (context, index) =>
                    _UserPreviewTile(user: users[index]),
              ),
          ],
          tail: users.isEmpty
              ? null
              : FeedTail(
                  feed: feed,
                  onRetry: () => controller().retryLoadMore(),
                  errorTitle: l10n.profileLoadMoreFailed,
                  retryLabel: l10n.profileRetry,
                ),
        );
      },
    );
  }
}

class _UserPreviewTile extends StatelessWidget {
  const _UserPreviewTile({required this.user});

  final UserEntity user;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: FuncSpacing.md,
        vertical: FuncSpacing.sm,
      ),
      child: ParfaitSurface(
        level: SurfaceLevel.group,
        borderRadius: ParfaitShape.card,
        clipContent: true,
        child: LayoutBuilder(
          builder: (context, constraints) => ParfaitRow(
            onTap: () => openUser(context, user.id),
            leading: _ProfileAvatar(user: user, radius: 26),
            title: Text(
              user.name,
              locale: contentLocale(context, user.name),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: user.account.isEmpty ? null : Text('@${user.account}'),
            trailing: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.5),
              child: FollowSwitchButton(
                userId: user.id,
                userName: user.name,
                userAccount: user.account,
                compact: true,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileAvatar extends StatelessWidget {
  const _ProfileAvatar({required this.user, required this.radius});

  final UserEntity user;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return PersonAvatar(
      imageUrl: user.profileImageUrl,
      radius: radius,
      ring: true,
    );
  }
}
