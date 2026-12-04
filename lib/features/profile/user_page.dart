import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/format/app_format.dart';
import '../../app/layout/app_breakpoints.dart';
import '../../app/motion/app_overlays.dart';
import '../../app/motion/motion_tokens.dart';
import '../../app/motion/reveal.dart';
import '../../app/motion/state_fade.dart';
import '../../app/navigation/home_shell_metrics.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/widgets/feed/desktop_inspectable_gallery.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/ui/ui.dart';
import '../../app/icons/app_icons.dart';
import '../../app/widgets/app_snack_bar.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/feed/desktop_gallery_controls.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/replica_scaffold.dart';
import '../../app/widgets/follow_switch_button.dart';
import '../../app/window/desktop_command_bar_scope.dart';
import '../../core/auth/account_store.dart';
import '../../core/download/author_works_enumerator.dart';
import '../../core/network/api_error.dart';
import '../../app/widgets/unmute_undo.dart';
import '../../core/mute/mute_models.dart';
import '../../core/mute/mute_store.dart';
import '../../core/user/follow_models.dart';
import '../../core/user/follow_store.dart';
import '../../core/user/user_entity.dart';
import '../../core/user/user_repository.dart';
import 'author_works_download_dialog.dart';
import 'profile_filter_bar.dart';
import 'profile_illust_feed.dart';
import 'profile_novel_feed.dart';
import 'profile_skeleton.dart';
import 'profile_user_feed.dart';
import 'profile_header_delegate.dart';
import 'profile_statistics.dart';
import 'profile_wide_header.dart';
import 'profile_work_tag_filter.dart';
import 'user_series_feed.dart';
import '../../core/bookmark/bookmark_models.dart';
import '../../core/profile/profile_models.dart';
import '../../core/series/series_feed_controller.dart';
import '../../core/series/series_store.dart';
import '../../core/share/share_service.dart';
import '../../core/user/user_detail_controller.dart';
import '../../l10n/context.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/clipboard.dart';

import 'profile_about_tab.dart';
import '../../app/icons/ui_icons.dart';

part 'profile_tab_body.dart';

/// Remote user profile. [id] is accepted as a beta56-compatible alias for
/// callers migrating from the original UserPage.
class UserPage extends ConsumerStatefulWidget {
  const UserPage({super.key, int? id, int? userId, this.onEditProfile})
    : userId = userId ?? id ?? 0,
      isMe = false,
      initialTab = null,
      assert(userId != null || id != null);

  const UserPage._me({
    required this.userId,
    this.onEditProfile,
    this.initialTab,
  }) : isMe = true;

  final int userId;
  final bool isMe;
  final VoidCallback? onEditProfile;

  /// Own profile only: the tab to open on instead of the first.
  final MeTab? initialTab;

  @override
  ConsumerState<UserPage> createState() => _UserPageState();
}

/// Current-account profile. The account id is resolved at build time so an
/// account switch cannot leave a stale UserPage mounted for the old account.
class MePage extends ConsumerWidget {
  const MePage({super.key, this.onEditProfile, this.initialTab});

  final VoidCallback? onEditProfile;

  /// The tab to open on; null opens the first (bookmarks).
  final MeTab? initialTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(accountStoreProvider);
    return accounts.when(
      loading: () => const ParfaitScaffold(body: ProfileSkeleton()),
      error: (error, _) => _ProfileStatusPage(
        icon: AppIcons.cloudOff,
        title: context.l10n.profileLoadFailed,
        error: error,
        onRetry: () => ref.read(accountStoreProvider.notifier).reload(),
      ),
      data: (state) {
        if (state.status == AccountStatus.failure) {
          return _ProfileStatusPage(
            icon: AppIcons.cloudOff,
            title: context.l10n.accountReadFailed,
            error: state.error ?? StateError('account state unavailable'),
            onRetry: () => ref.read(accountStoreProvider.notifier).reload(),
          );
        }
        final account = state.usableCurrent;
        if (account == null) {
          return _ProfileStatusPage(
            icon: AppIcons.userOff,
            title: context.l10n.signedOut,
            detail: context.l10n.noAccounts,
          );
        }
        return UserPage._me(
          userId: account.userId,
          initialTab: initialTab,
          onEditProfile:
              onEditProfile ?? () => openProfileEdit(context, account.userId),
        );
      },
    );
  }
}

/// One profile tab. The work tabs come first on another user's page and
/// last on your own; each appears only when the user has works of its type.
enum _ProfileTab {
  illust(ProfileWorkSection.illust),
  manga(ProfileWorkSection.manga),
  novel(ProfileWorkSection.novel),
  series(ProfileWorkSection.series),
  bookmarks(null),
  following(null),
  fans(null),
  myPixiv(null),
  about(null);

  const _ProfileTab(this.section);

  final ProfileWorkSection? section;
}

class _UserPageState extends ConsumerState<UserPage>
    with TickerProviderStateMixin {
  late final ScrollController _outerScrollController;

  /// Built with the first loaded profile and rebuilt whenever the visible
  /// tabs change (a refresh that adds or drops a work type).
  ParfaitTabController? _tabController;
  List<_ProfileTab> _tabs = const [];
  final _bodyKeys = <_ProfileTab, GlobalKey<_ProfileTabBodyState>>{};
  UserRestrict _restrict = UserRestrict.public;

  /// The bookmarks tab's kind: illustrations or novels.
  BookmarkEntityType _bookmarkKind = BookmarkEntityType.illust;

  /// Own bookmarks only: the tag filter, null for every bookmark. Tags are
  /// per kind and visibility, so a change of either clears it.
  String? _bookmarkTag;

  /// Per-tab artist work tag filter for illust, manga, and novel tabs.
  final Map<_ProfileTab, String?> _workTagFilters = {};
  int _selectedIndex = 0;
  bool _staleBannerVisible = true;

  /// Measured expanded height of the profile header (R1). Null until the
  /// identity block reports its first layout; the delegate renders one
  /// transparent estimate frame before that.
  double? _headerExtent;
  bool _wideHeaderCollapsed = false;

  @override
  void initState() {
    super.initState();
    _outerScrollController = ScrollController()
      ..addListener(_syncWideHeaderCollapsed);
  }

  void _syncWideHeaderCollapsed() {
    if (!_outerScrollController.hasClients) return;
    final collapsed =
        _outerScrollController.offset >=
        WideProfileBannerHeader.collapseThreshold;
    if (collapsed != _wideHeaderCollapsed && mounted) {
      setState(() => _wideHeaderCollapsed = collapsed);
    }
  }

  @override
  void dispose() {
    _tabController
      ?..removeListener(_onTabChanged)
      ..dispose();
    _outerScrollController
      ..removeListener(_syncWideHeaderCollapsed)
      ..dispose();
    super.dispose();
  }

  _ProfileTab? get _selectedTab => _tabs.isEmpty ? null : _tabs[_selectedIndex];

  /// Work types with something to show. Without the detail counters (a
  /// preview snapshot after a failed load) every type stays reachable.
  List<_ProfileTab> _tabsFor(UserEntity user) {
    final works = [
      if (!user.hasDetail || user.totalIllusts > 0) _ProfileTab.illust,
      if (!user.hasDetail || user.totalManga > 0) _ProfileTab.manga,
      if (!user.hasDetail || user.totalNovels > 0) _ProfileTab.novel,
      // The series tab lists illust series only (no endpoint lists a
      // user's novel series), so only they count.
      if (!user.hasDetail || user.totalIllustSeries > 0) _ProfileTab.series,
    ];
    return widget.isMe
        ? [
            _ProfileTab.bookmarks,
            _ProfileTab.following,
            _ProfileTab.fans,
            _ProfileTab.myPixiv,
            ...works,
            _ProfileTab.about,
          ]
        : [
            ...works,
            _ProfileTab.bookmarks,
            _ProfileTab.following,
            _ProfileTab.about,
          ];
  }

  /// Keeps the tab controller in step with [tabs]. The selected tab stays
  /// selected when it survives the change; otherwise the first tab is.
  ParfaitTabController _syncTabs(List<_ProfileTab> tabs) {
    final current = _tabController;
    if (current != null && listEquals(tabs, _tabs)) return current;
    final kept =
        _selectedTab ??
        switch (widget.initialTab) {
          MeTab.bookmarks => _ProfileTab.bookmarks,
          MeTab.following => _ProfileTab.following,
          MeTab.myPixiv => _ProfileTab.myPixiv,
          null => null,
        };
    final index = kept == null ? 0 : math.max(0, tabs.indexOf(kept));
    if (current != null) {
      current.removeListener(_onTabChanged);
      // The tab bar still listens until this frame swaps controllers.
      WidgetsBinding.instance.addPostFrameCallback((_) => current.dispose());
    }
    _tabs = tabs;
    _selectedIndex = index;
    return _tabController = ParfaitTabController(
      length: tabs.length,
      initialIndex: index,
      vsync: this,
    )..addListener(_onTabChanged);
  }

  void _onTabChanged() {
    final controller = _tabController!;
    if (controller.index == _selectedIndex || controller.indexIsChanging) {
      return;
    }
    setState(() => _selectedIndex = controller.index);
  }

  void _onTabTap(int index) {
    if (index == _selectedIndex && !_tabController!.indexIsChanging) {
      _scrollActiveTabToTop();
    }
  }

  /// Names only: a count would widen the labels past an equal share of
  /// the row, and the row would switch to scrolling once the counts load.
  /// Work totals sit above their lists instead ([_worksTotalFor]).
  String _tabLabel(_ProfileTab tab) {
    final l10n = context.l10n;
    return switch (tab) {
      _ProfileTab.illust => l10n.profileIllust,
      _ProfileTab.manga => l10n.profileManga,
      _ProfileTab.novel => l10n.profileNovel,
      _ProfileTab.series => l10n.profileSeries,
      _ProfileTab.bookmarks => l10n.profileBookmarked,
      _ProfileTab.following => l10n.profileFollowing,
      _ProfileTab.fans => l10n.profileFans,
      _ProfileTab.myPixiv => l10n.profileMyPixiv,
      _ProfileTab.about => l10n.profileAbout,
    };
  }

  void _scrollActiveTabToTop() {
    Duration resolve(Duration base) => MotionTokens.resolve(context, base);
    final tab = _selectedTab;
    if (tab == null) return;
    _bodyKeys[tab]?.currentState?.scrollToTop(resolve);
    // The outer controller's position is a _NestedScrollPosition too:
    // animateTo would broadcast through the nested coordinator and rewind
    // every keep-alive inner tab. Drive each attached position locally so
    // only the header expands.
    if (_outerScrollController.hasClients) {
      for (final position in _outerScrollController.positions) {
        _drivePositionToTop(this, position, resolve);
      }
    }
  }

  /// Drives [position] to offset 0 through a local scroll activity. The
  /// selected feed sits on the NestedScrollView's inner controller, whose
  /// positions route jumpTo/animateTo through the nested coordinator, and
  /// the coordinator moves the header along. A [DrivenScrollActivity]
  /// begun directly on the position touches only that offset. [resolve]
  /// turns the base duration into the played one ([MotionTokens.resolve]).
  static void _drivePositionToTop(
    TickerProvider vsync,
    ScrollPosition position,
    Duration Function(Duration base) resolve,
  ) {
    // Every Scrollable position in this app is a
    // ScrollPositionWithSingleContext, which implements the delegate.
    final delegate = position is ScrollActivityDelegate
        ? position as ScrollActivityDelegate
        : null;
    if (delegate == null || !position.hasPixels) return;
    final plan = MotionTokens.scrollToTop(
      position.pixels,
      position.viewportDimension,
    );
    final duration = resolve(plan.duration);
    // A local jumpTo: stop any in-flight activity, then write the offset
    // through the position's own setPixels — minus the coordinator
    // fan-out. setPixels still emits the scroll-position notification.
    void jump(double to) {
      position.beginActivity(IdleScrollActivity(delegate));
      position.setPixels(to);
    }

    if (duration == Duration.zero || position.pixels == 0) {
      jump(0);
      return;
    }
    if (plan.start < position.pixels) jump(plan.start);
    position.beginActivity(
      DrivenScrollActivity(
        delegate,
        from: position.pixels,
        to: 0,
        duration: duration,
        curve: MotionTokens.spatialCurve,
        vsync: vsync,
      ),
    );
  }

  ProfileFeedKey? _feedKeyFor(_ProfileTab tab) {
    final userId = widget.userId;
    return switch (tab) {
      _ProfileTab.illust ||
      _ProfileTab.manga ||
      _ProfileTab.novel ||
      _ProfileTab.series => ProfileFeedKey(
        userId: userId,
        kind: ProfileFeedKind.work,
        workType: tab.section!.wireWorkType,
      ),
      _ProfileTab.bookmarks => ProfileFeedKey(
        userId: userId,
        kind: ProfileFeedKind.bookmarks,
        workType: _bookmarkKind == BookmarkEntityType.novel
            ? UserWorkType.novel
            : UserWorkType.illust,
        restrict: _restrict,
        bookmarkTag: _bookmarkTag,
      ),
      _ProfileTab.following => ProfileFeedKey(
        userId: userId,
        kind: ProfileFeedKind.following,
        restrict: _restrict,
      ),
      _ProfileTab.fans => ProfileFeedKey(
        userId: userId,
        kind: ProfileFeedKind.fans,
      ),
      _ProfileTab.myPixiv => ProfileFeedKey(
        userId: userId,
        kind: ProfileFeedKind.myPixiv,
      ),
      _ProfileTab.about => null,
    };
  }

  void _onRestrictChanged(UserRestrict restrict) {
    setState(() {
      _restrict = restrict;
      _bookmarkTag = null;
    });
  }

  void _onBookmarkKindChanged(BookmarkEntityType kind) {
    setState(() {
      _bookmarkKind = kind;
      _bookmarkTag = null;
    });
  }

  bool _showsIllustGallery(_ProfileTab? tab) =>
      tab == _ProfileTab.illust ||
      tab == _ProfileTab.manga ||
      (tab == _ProfileTab.bookmarks &&
          _bookmarkKind != BookmarkEntityType.novel);

  /// The filters above the bookmarks and follows lists: on someone else's
  /// bookmarks (public ones only) the kind alone.
  Widget? _filterBarFor(_ProfileTab tab) {
    if (!widget.isMe) {
      return tab == _ProfileTab.bookmarks
          ? ProfileFilterBar(
              kind: _bookmarkKind,
              onKindChanged: _onBookmarkKindChanged,
            )
          : null;
    }
    return switch (tab) {
      _ProfileTab.bookmarks => ProfileFilterBar(
        kind: _bookmarkKind,
        onKindChanged: _onBookmarkKindChanged,
        restrict: _restrict,
        onRestrictChanged: _onRestrictChanged,
        tag: _bookmarkTag,
        onTagChanged: (tag) => setState(() => _bookmarkTag = tag),
      ),
      _ProfileTab.following => ProfileFilterBar(
        restrict: _restrict,
        onRestrictChanged: _onRestrictChanged,
      ),
      _ => null,
    };
  }

  /// A work tab's total and progressive tag filter, above its list while loaded
  /// items are present. A preview snapshot has no counters, so it shows none
  /// rather than zero.
  Widget? _worksTotalFor(_ProfileTab tab, UserEntity user) {
    final feedKey = _feedKeyFor(tab);
    final count = user.hasDetail
        ? switch (tab) {
            _ProfileTab.illust => user.totalIllusts,
            _ProfileTab.manga => user.totalManga,
            _ProfileTab.novel => user.totalNovels,
            _ProfileTab.series => user.totalIllustSeries,
            _ => null,
          }
        : null;
    if (feedKey != null &&
        (tab == _ProfileTab.illust ||
            tab == _ProfileTab.manga ||
            tab == _ProfileTab.novel)) {
      return ProfileWorkTagHeader(
        feedKey: feedKey,
        totalCount: count,
        selectedTag: _workTagFilters[tab],
        onTagChanged: (tag) => setState(() => _workTagFilters[tab] = tag),
      );
    }
    return count == null || count <= 0
        ? null
        : _LiveWorksTotal(userId: widget.userId, tab: tab, count: count);
  }

  /// Opens [tab] — or, when it is already open, scrolls it to the top. Null
  /// when the profile has no such tab.
  VoidCallback? _openTab(_ProfileTab tab) {
    if (!_tabs.contains(tab)) return null;
    return () {
      final index = _tabs.indexOf(tab);
      if (index == _selectedIndex) {
        _scrollActiveTabToTop();
      } else {
        _tabController!.animateTo(index);
      }
    };
  }

  /// The header's counters. A preview snapshot has no counters, so it
  /// shows none rather than zeros.
  List<ProfileHeaderStat> _headerStats(UserEntity user) {
    if (!user.hasDetail) return const [];
    final l10n = context.l10n;
    return [
      ProfileHeaderStat(
        id: 'following',
        value: user.totalFollowUsers,
        label: l10n.profileFollowing,
        onTap: _openTab(_ProfileTab.following),
      ),
      ProfileHeaderStat(
        id: 'myPixiv',
        value: user.totalMyPixivUsers,
        label: l10n.profileMyPixiv,
        onTap: _openTab(_ProfileTab.myPixiv),
      ),
    ];
  }

  List<ProfileStatisticData> _profileStatistics(UserEntity user) => [
    ProfileStatisticData(
      id: 'following',
      icon: AppIcons.follow,
      label: context.l10n.profileFollowing,
      value: user.totalFollowUsers,
      onTap: _openTab(_ProfileTab.following),
    ),
    ProfileStatisticData(
      id: 'myPixiv',
      icon: AppIcons.friend,
      label: context.l10n.profileMyPixiv,
      value: user.totalMyPixivUsers,
      onTap: _openTab(_ProfileTab.myPixiv),
    ),
    ProfileStatisticData(
      id: 'illust',
      icon: AppIcons.palette,
      label: context.l10n.profileIllust,
      value: user.totalIllusts,
      onTap: _openTab(_ProfileTab.illust),
    ),
    ProfileStatisticData(
      id: 'manga',
      icon: AppIcons.novel,
      label: context.l10n.profileManga,
      value: user.totalManga,
      onTap: _openTab(_ProfileTab.manga),
    ),
    ProfileStatisticData(
      id: 'novel',
      icon: AppIcons.localNovel,
      label: context.l10n.profileNovel,
      value: user.totalNovels,
      onTap: _openTab(_ProfileTab.novel),
    ),
    ProfileStatisticData(
      id: 'series',
      icon: AppIcons.series,
      label: context.l10n.profileSeries,
      // The series tab hosts illust series only, so the count mirrors what
      // the destination lists (W3 D4: novel series stays unlisted).
      value: user.totalIllustSeries,
      onTap: _openTab(_ProfileTab.series),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(userDetailControllerProvider(widget.userId));
    final body = async.when(
      loading: () => const ProfileSkeleton(),
      error: (error, _) => _ProfileStatusPage(
        icon: AppIcons.cloudOff,
        title: context.l10n.profileLoadFailed,
        error: error,
        onRetry: () => ref
            .read(userDetailControllerProvider(widget.userId).notifier)
            .reload(),
      ),
      data: _buildLoaded,
    );
    // The skeleton hands over to the profile with a fade; status pages are
    // FeedEmpty, which fades in by itself.
    return PrimaryScrollController(
      controller: _outerScrollController,
      automaticallyInheritForPlatforms: const {},
      child: ParfaitScaffold(
        body: StateFade(kind: body is ProfileSkeleton, child: body),
      ),
    );
  }

  Widget _buildLoaded(UserDetailState state) {
    return switch (state) {
      UserDetailLoading() => const ProfileSkeleton(),
      UserDetailNotFound() => _ProfileStatusPage(
        icon: AppIcons.userOff,
        title: context.l10n.profileNotFound,
      ),
      UserDetailBlocked() => _ProfileStatusPage(
        icon: AppIcons.ban,
        title: context.l10n.profileBlocked,
      ),
      UserDetailReady(:final user) => _buildProfile(user),
      UserDetailError(:final error, :final snapshot) when snapshot != null =>
        _buildProfile(snapshot, staleError: error),
      UserDetailError(:final error) => _ProfileStatusPage(
        icon: AppIcons.cloudOff,
        title: context.l10n.profileLoadFailed,
        error: error,
        onRetry: () => ref
            .read(userDetailControllerProvider(widget.userId).notifier)
            .reload(),
      ),
    };
  }

  Future<void> _reloadProfile() async {
    if (mounted && !_staleBannerVisible) {
      setState(() => _staleBannerVisible = true);
    }
    await ref
        .read(userDetailControllerProvider(widget.userId).notifier)
        .reload();
  }

  Future<void> _downloadAuthorWorks() async {
    final submitted = await showAppDialog<int>(
      context: context,
      builder: (dialogContext) => AuthorWorksDownloadDialog(
        userId: widget.userId,
        enumerator: AuthorWorksEnumerator(ref.read(userRepositoryProvider)),
      ),
    );
    if (submitted != null && mounted) {
      showDownloadSubmittedSnackBar(context, alreadyQueued: submitted == 0);
    }
  }

  Widget _buildProfile(UserEntity user, {ApiError? staleError}) {
    final tabController = _syncTabs(_tabsFor(user));
    final selectedTab = _selectedTab;
    final statistics = _profileStatistics(user);
    final followEntry = widget.isMe
        ? null
        : ref.watch(followStoreProvider.select((state) => state[user.id]));
    final followed = widget.isMe
        ? user.isFollowed ?? false
        : followEntry?.shown ?? user.isFollowed ?? false;
    final followRestrict = followEntry?.restrict;
    final canBulkDownload =
        selectedTab == _ProfileTab.illust || selectedTab == _ProfileTab.manga;
    final muted = ref.watch(
      effectiveMutesProvider.select((state) => state.isUserMuted(user.id)),
    );
    final onDownloadAll = canBulkDownload ? _downloadAuthorWorks : null;
    void onCopyLink() => unawaited(_copyProfileLink(context, user));
    final onFollowPrivately = widget.isMe
        ? null
        : () => unawaited(
            showFollowActionsSheet(
              context,
              userId: user.id,
              userName: user.name,
              userAccount: user.account,
            ),
          );
    final onToggleMute = widget.isMe
        ? null
        : () => unawaited(
            toggleUserMute(
              context,
              MutedUser(
                userId: user.id,
                name: user.name,
                account: user.account,
                profileImageUrl: user.profileImageUrl,
              ),
            ),
          );
    final staleBanner = Reveal(
      child: staleError == null || !_staleBannerVisible
          ? null
          : ParfaitInlineBanner(
              content: Text(context.l10n.profileLoadFailed),
              actions: [
                ParfaitButton.quiet(
                  key: const ValueKey('profile-stale-error-retry'),
                  compact: true,
                  onPressed: _reloadProfile,
                  child: Text(context.l10n.profileRetry),
                ),
                ParfaitButton.iconCircle(
                  key: const ValueKey('profile-stale-error-dismiss'),
                  tooltip: context.l10n.closeButtonTooltip,
                  onPressed: () => setState(() => _staleBannerVisible = false),
                  icon: UiIcons.close,
                ),
              ],
            ),
    );
    final size = HomeShellChrome.contentSizeOf(context);
    final wideSplit =
        size.width >= AppBreakpoints.expanded &&
        size.height >= AppBreakpoints.compactHeight;
    if (wideSplit) {
      return _buildWideProfile(
        context,
        user: user,
        tabController: tabController,
        statistics: statistics,
        followed: followed,
        followRestrict: followRestrict,
        muted: muted,
        staleBanner: staleBanner,
        onFollowPrivately: onFollowPrivately,
        onDownloadAll: onDownloadAll,
        onCopyLink: onCopyLink,
        onToggleMute: onToggleMute,
      );
    }
    return Column(
      children: [
        staleBanner,
        Expanded(
          child: DesktopInspectableGallery(
            active: _showsIllustGallery(selectedTab),
            scopeKey: selectedTab,
            child: NestedScrollView(
              key: const ValueKey('profile-nested-scroll'),
              controller: _outerScrollController,
              // The outer position must share the inner feeds' physics family:
              // the coordinator runs one ballistic simulation per position over
              // the combined metrics, and the feeds fling with the app's
              // FuncScrollPhysics (PullToRefresh keeps it under EasyRefresh's
              // nested physics). The widget default would pin the outer to
              // Clamping, whose simulation diverges from it at low release
              // speeds — the header then stops short while the feed is
              // already rolling ("dip"), and a light pull-down dies on the
              // edge ("stuck"). On top, the outer scroll holds while a feed's
              // refresh header is pulled out, so a reversed pull retracts it.
              physics: NestedRefreshOuterPhysics(
                parent: ScrollConfiguration.of(
                  context,
                ).getScrollPhysics(context),
              ),
              headerSliverBuilder: (context, innerBoxIsScrolled) => [
                SliverPersistentHeader(
                  pinned: true,
                  delegate: ReplicaProfileHeaderDelegate(
                    user: user,
                    isMe: widget.isMe,
                    // The expanded height is measured from the real identity
                    // content (R1): the delegate reports it after every
                    // layout, so font scale, language and stat-count changes
                    // all land without any hard-coded extent.
                    expandedExtent: _headerExtent,
                    onExpandedExtentMeasured: (extent) {
                      if (!mounted) return;
                      if (_headerExtent == null ||
                          (extent - _headerExtent!).abs() > 0.5) {
                        setState(() => _headerExtent = extent);
                      }
                    },
                    selectedTabIndex: _selectedIndex,
                    onShare: (originContext) =>
                        unawaited(_shareProfile(originContext, ref, user)),
                    isFollowed: followed,
                    followRestrict: followRestrict,
                    onToggleFollow: widget.isMe
                        ? null
                        : () => toggleFollowWithUndo(context, user.id),
                    onFollowPrivately: onFollowPrivately,
                    onCopyLink: onCopyLink,
                    stats: _headerStats(user),
                    onEditProfile: widget.isMe ? widget.onEditProfile : null,
                    onDownloadAll: onDownloadAll,
                    isMuted: muted,
                    onToggleMute: onToggleMute,
                    topInset: MediaQuery.viewPaddingOf(context).top,
                  ),
                ),
                SliverPersistentHeader(
                  pinned: true,
                  delegate: ReplicaProfileTabsDelegate(
                    controller: tabController,
                    labels: [for (final tab in _tabs) _tabLabel(tab)],
                    onTabTap: _onTabTap,
                    scrolled: innerBoxIsScrolled,
                  ),
                ),
              ],
              body: ParfaitTabBarView(
                controller: tabController,
                children: [
                  for (final (index, tab) in _tabs.indexed)
                    _SelectedTabScroll(
                      selected: index == _selectedIndex,
                      child: _buildTabBody(tab, user, statistics),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTabBody(
    _ProfileTab tab,
    UserEntity user,
    List<ProfileStatisticData> statistics,
  ) => _ProfileTabBody(
    key: _bodyKeys.putIfAbsent(tab, GlobalKey.new),
    user: user,
    userId: widget.userId,
    isSeries: tab == _ProfileTab.series,
    feedKey: _feedKeyFor(tab),
    header: _filterBarFor(tab) ?? _worksTotalFor(tab, user),
    localFilter: _workTagFilters[tab],
    onClearLocalFilter: _workTagFilters[tab] == null
        ? null
        : () => setState(() => _workTagFilters.remove(tab)),
    statistics: statistics,
  );

  Widget _buildWideProfile(
    BuildContext context, {
    required UserEntity user,
    required ParfaitTabController tabController,
    required List<ProfileStatisticData> statistics,
    required bool followed,
    required FollowRestrict? followRestrict,
    required bool muted,
    required Widget staleBanner,
    required VoidCallback? onFollowPrivately,
    required VoidCallback? onDownloadAll,
    required VoidCallback onCopyLink,
    required VoidCallback? onToggleMute,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final tokens = theme.extension<FuncSemanticTokens>();
    final hairline =
        tokens?.neutralHairline ?? theme.colorScheme.outlineVariant;
    final useDesktopChrome = DesktopCommandBarScope.isActiveOf(context);
    final bio = user.comment?.trim();
    final stats = _headerStats(user);
    final overflowMenu = ProfileSecondaryMenuButton(
      isMe: widget.isMe,
      isFollowed: followed,
      followRestrict: followRestrict,
      includePrimary: _wideHeaderCollapsed,
      onShare: (originContext) =>
          unawaited(_shareProfile(originContext, ref, user)),
      onEditProfile: widget.isMe ? widget.onEditProfile : null,
      onToggleFollow: widget.isMe
          ? null
          : () => unawaited(toggleFollowWithUndo(context, user.id)),
      onFollowPrivately: onFollowPrivately,
      onDownloadAll: onDownloadAll,
      onCopyLink: onCopyLink,
      isMuted: muted,
      onToggleMute: onToggleMute,
    );
    final hasEditAction = widget.isMe && widget.onEditProfile != null;
    final hasFollowAction = !widget.isMe;
    final shareButton = Builder(
      builder: (buttonContext) => IconButton(
        tooltip: l10n.profileShare,
        onPressed: () => unawaited(_shareProfile(buttonContext, ref, user)),
        icon: const Icon(AppIcons.share),
      ),
    );
    final Widget? primaryAction = hasEditAction
        ? FilledButton.tonal(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(
                horizontal: FuncSpacing.md,
                vertical: FuncSpacing.xs,
              ),
              minimumSize: const Size(0, 42),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: widget.onEditProfile,
            child: Text(l10n.profileEditTitle, textAlign: TextAlign.center),
          )
        : (hasFollowAction
              ? FollowSwitchButton(
                  userId: user.id,
                  userName: user.name,
                  userAccount: user.account,
                )
              : null);
    final scrollBehavior = ScrollConfiguration.of(context);
    final tabDragBehavior = scrollBehavior.copyWith(
      dragDevices: {
        ...scrollBehavior.dragDevices,
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
      },
    );
    return KeyedSubtree(
      key: const ValueKey('profile-wide-split'),
      child: Column(
        children: [
          if (!useDesktopChrome)
            AppTopBar(
              title: Text(
                user.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [overflowMenu],
            ),
          staleBanner,
          Expanded(
            child: DesktopInspectableGallery(
              active: _showsIllustGallery(_selectedTab),
              scopeKey: _selectedTab,
              child: NestedScrollView(
                key: const ValueKey('profile-wide-scroll'),
                controller: _outerScrollController,
                physics: NestedRefreshOuterPhysics(
                  parent: ScrollConfiguration.of(
                    context,
                  ).getScrollPhysics(context),
                ),
                headerSliverBuilder: (context, innerBoxIsScrolled) => [
                  SliverToBoxAdapter(
                    child: WideProfileBannerHeader(
                      user: user,
                      bio: bio,
                      stats: stats,
                      primaryAction: primaryAction,
                      shareButton: shareButton,
                    ),
                  ),
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: WideProfileTabsDelegate(
                      controller: tabController,
                      labels: [for (final tab in _tabs) _tabLabel(tab)],
                      onTabTap: _onTabTap,
                      dragBehavior: tabDragBehavior,
                      scrolled: innerBoxIsScrolled,
                      collapsed: _wideHeaderCollapsed,
                      user: user,
                      useDesktopChrome: useDesktopChrome,
                      showsGalleryControls: _showsIllustGallery(_selectedTab),
                      followed: followed,
                      muted: muted,
                      selectedTabKey: _selectedTab,
                      hairline: hairline,
                      trailing: useDesktopChrome
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                DesktopGalleryControls(
                                  visible: _showsIllustGallery(_selectedTab),
                                ),
                                overflowMenu,
                                const SizedBox(width: FuncSpacing.xs),
                              ],
                            )
                          : null,
                    ),
                  ),
                ],
                body: ParfaitTabBarView(
                  controller: tabController,
                  children: [
                    for (final (index, tab) in _tabs.indexed)
                      _SelectedTabScroll(
                        selected: index == _selectedIndex,
                        child: _buildTabBody(tab, user, statistics),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveWorksTotal extends ConsumerWidget {
  const _LiveWorksTotal({
    required this.userId,
    required this.tab,
    required this.count,
  });

  final int userId;
  final _ProfileTab tab;
  final int count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (tab != _ProfileTab.series) return const SizedBox.shrink();
    final feed = ref.watch(userSeriesFeedProvider(userId)).value;
    if (feed == null || feed.showInitialError || feed.ids.isEmpty) {
      return const SizedBox.shrink();
    }
    final hasVisibleItems = ref.watch(
      illustSeriesStoreProvider.select(
        (store) => feed.ids.any(store.containsKey),
      ),
    );
    if (!hasVisibleItems) return const SizedBox.shrink();
    return _WorksTotal(count: count);
  }
}

class _ProfileStatusPage extends StatelessWidget {
  const _ProfileStatusPage({
    required this.icon,
    required this.title,
    this.detail,
    this.error,
    this.onRetry,
  });

  final IconData icon;
  final String title;
  final String? detail;
  final Object? error;
  final Future<void> Function()? onRetry;

  @override
  Widget build(BuildContext context) {
    return ReplicaScaffold(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(FuncSpacing.xl),
          child: FeedEmpty(
            icon: icon,
            title: title,
            detail: detail,
            error: error,
            onRefresh: onRetry,
            retryLabel: context.l10n.profileRetry,
          ),
        ),
      ),
    );
  }
}

Future<void> _shareProfile(
  BuildContext originContext,
  WidgetRef ref,
  UserEntity user,
) async {
  final payload = SharePayload.user(id: user.id, name: user.name);
  final outcome = await ref
      .read(shareServiceProvider)
      .share(payload, sharePositionOrigin: shareOriginOf(originContext));
  if (outcome == ShareOutcome.copiedToClipboard && originContext.mounted) {
    showAppSnackBar(originContext, originContext.l10n.linkCopied);
  }
}

Future<void> _copyProfileLink(BuildContext context, UserEntity user) async {
  final payload = SharePayload.user(id: user.id, name: user.name);
  await copyToClipboard(
    context,
    payload.text,
    message: context.l10n.linkCopied,
  );
}
