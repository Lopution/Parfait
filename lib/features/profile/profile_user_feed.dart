import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/ui_icons.dart';
import '../../app/layout/card_columns.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/author_summary.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/follow_switch_button.dart';
import '../../app/widgets/person_card.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/profile/profile_feed_controller.dart';
import '../../core/profile/profile_models.dart';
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
      useBodySnapshot: true,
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
                itemBuilder: (context, index) {
                  final user = users[index];
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: ParfaitSpacing.md,
                      vertical: ParfaitSpacing.sm,
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) => PersonCard(
                        onTap: () => openUser(context, user.id),
                        tapHint: l10n.openAuthorProfile,
                        trailing: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: constraints.maxWidth * 0.5,
                          ),
                          child: FollowSwitchButton(
                            userId: user.id,
                            userName: user.name,
                            userAccount: user.account,
                            compact: true,
                          ),
                        ),
                        child: AuthorSummary(
                          name: user.name,
                          account: user.account.isEmpty
                              ? null
                              : '@${user.account}',
                          imageUrl: user.profileImageUrl,
                          avatarRadius: 26,
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
          tail: users.isEmpty
              ? null
              : ProviderFeedTail(
                  provider: provider,
                  onRetry: () => controller().retryLoadMore(),
                  errorTitle: l10n.profileLoadMoreFailed,
                  retryLabel: l10n.profileRetry,
                ),
        );
      },
    );
  }
}
