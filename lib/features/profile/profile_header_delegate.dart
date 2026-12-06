import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../app/layout/app_breakpoints.dart';
import '../../app/layout/content_widths.dart';
import '../../app/person_avatar.dart';
import '../../app/pixiv_image.dart';
import '../../app/motion/hero_transition.dart' show LiftableBar;
import '../../app/system_ui.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/window/desktop_command_bar_scope.dart';
import '../../core/user/follow_models.dart';
import '../../core/user/user_entity.dart';
import '../../app/widgets/ambient_wash.dart';
import '../../app/widgets/app_menu_button.dart';
import '../../app/widgets/app_tab_bar.dart';
import '../../app/widgets/artwork_controls.dart';
import '../../app/widgets/follow_switch_button.dart';
import '../../core/log.dart';
import '../../l10n/context.dart';
import 'banner_sample.dart';
import 'profile_statistics.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';

/// Pure geometry snapshot used by [ReplicaProfileHeaderDelegate] and tests.
@immutable
class ReplicaProfileHeaderGeometry {
  const ReplicaProfileHeaderGeometry({
    required this.shrinkOffset,
    required this.minExtent,
    required this.maxExtent,
    this.shortWindow = false,
  });

  /// A window under [AppBreakpoints.compactHeight], a turned phone: the
  /// banner fills the toolbar's band alone and the identity is one row
  /// under it, so the tabs and the works start on the first screen.
  static bool isShortWindow(Size window) =>
      window.height < AppBreakpoints.compactHeight;

  /// The avatar in a short window's one-row identity: beside the name, not
  /// on the banner's edge.
  static const shortAvatarRadius = 28.0;

  /// Banner height left visible below the toolbar at full expansion. The
  /// banner's total height is `topInset + kToolbarHeight + 80`, i.e. a
  /// 136dp band excluding the status-bar inset (D1's "about 135dp").
  static const bannerBelowToolbar = 80.0;

  /// 80dp avatar centred on the banner's bottom edge.
  static const avatarRadius = 40.0;

  /// The name row — name, share and the main action — starts this far
  /// below the banner: under the avatar's lower half.
  static const nameRowBelowBanner = avatarRadius + FuncSpacing.sm;

  /// The toolbar background finishes fading in as the banner's bottom edge
  /// approaches the toolbar's bottom edge over this distance.
  static const toolbarFadeDistance = FuncSpacing.xl;

  /// First-frame estimate used until the identity block reports its real
  /// height; the header stays transparent for that frame only.
  static const initialExtentEstimate = 360.0;

  final double shrinkOffset;
  final double minExtent;
  final double maxExtent;

  /// Laid out for a short window ([isShortWindow]).
  final bool shortWindow;

  /// The banner below the toolbar at full expansion: none on a short
  /// window.
  double get bannerBelow => shortWindow ? 0 : bannerBelowToolbar;

  /// How far below the banner the name row starts.
  double get nameRowBelow => shortWindow ? FuncSpacing.sm : nameRowBelowBanner;

  double get collapseRange => math.max(0, maxExtent - minExtent);

  double get progress =>
      collapseRange == 0 ? 1 : (shrinkOffset / collapseRange).clamp(0.0, 1.0);

  bool get isFullyCollapsed => shrinkOffset >= collapseRange - 0.5;

  /// Vertical translation applied to the banner and the identity block —
  /// both scroll out of the header with the content.
  double get contentOffset => -shrinkOffset;

  /// 0 while the banner still fills the toolbar, 1 once its bottom edge has
  /// scrolled past; fades over [toolbarFadeDistance] before that, or from
  /// the first scroll when the banner is no taller than the toolbar.
  double get toolbarOpacity =>
      ((shrinkOffset - math.max(0.0, bannerBelow - toolbarFadeDistance)) /
              toolbarFadeDistance)
          .clamp(0.0, 1.0);

  /// While true, the banner is still painted behind the toolbar: the back
  /// and overflow controls take the image-overlay style and the status bar
  /// asks for light icons over the artwork.
  bool get bannerBehindToolbar => toolbarOpacity < 0.5;

  /// Whether the name row has started sliding under the toolbar. From then
  /// on its share and main action are cut off, so the overflow lists them.
  bool get nameRowUnderToolbar => shrinkOffset > bannerBelow + nameRowBelow;
}

/// Project-owned profile header. It avoids the old extended_sliver delegate.
///
/// The expanded profile follows the [SliverAppBar] separation: artwork and identity content live in the flexible area,
/// while the pinned toolbar has its own controls. The avatar therefore scrolls
/// out with the name instead of travelling into the toolbar.
class ReplicaProfileHeaderDelegate extends SliverPersistentHeaderDelegate {
  ReplicaProfileHeaderDelegate({
    required this.user,
    required this.isMe,
    required this.selectedTabIndex,
    required this.onShare,
    this.stats = const [],
    this.isFollowed = false,
    this.followRestrict,
    this.onEditProfile,
    this.onToggleFollow,
    this.onFollowPrivately,
    this.onCopyLink,
    this.onDownloadAll,
    this.isMuted = false,
    this.onToggleMute,
    required this.onExpandedExtentMeasured,
    this.expandedExtent,
    this.topInset = 0,
  });

  final UserEntity user;
  final bool isMe;
  final int selectedTabIndex;
  final ValueChanged<BuildContext> onShare;

  /// The counters under the name: following and My Pixiv.
  final List<ProfileHeaderStat> stats;
  final bool isFollowed;
  final FollowRestrict? followRestrict;
  final VoidCallback? onEditProfile;
  final VoidCallback? onToggleFollow;
  final VoidCallback? onFollowPrivately;
  final VoidCallback? onCopyLink;

  /// Works tab only: bulk-downloads every illust/manga work of the author.
  final VoidCallback? onDownloadAll;

  /// Someone else's profile: mutes or unmutes them, as a work card's
  /// "Mute author" does.
  final bool isMuted;
  final VoidCallback? onToggleMute;

  /// Measured expanded height (identity block + banner). Null until the
  /// first layout reports it; the header renders one transparent estimate
  /// frame before that.
  final double? expandedExtent;

  /// Reports the identity block's natural height after each layout, so the
  /// caller can update [expandedExtent] when content (fonts, language,
  /// stats) changes.
  final ValueChanged<double> onExpandedExtentMeasured;
  final double topInset;

  static const double _toolbarHeight = 56.0;

  @override
  double get minExtent => _toolbarHeight + topInset;

  @override
  double get maxExtent => math.max(
    expandedExtent ?? ReplicaProfileHeaderGeometry.initialExtentEstimate,
    minExtent,
  );

  List<_ProfileHeaderAction> _actions(BuildContext context) => [
    _ProfileHeaderAction(
      value: 'share',
      label: context.l10n.profileShare,
      icon: AppIcons.share,
      primary: true,
      onSelected: onShare,
      buildInline: (context) => Builder(
        builder: (buttonContext) => ParfaitButton.iconCircle(
          tooltip: context.l10n.profileShare,
          onPressed: () => onShare(buttonContext),
          icon: AppIcons.share,
        ),
      ),
    ),
    if (isMe && onEditProfile != null)
      _ProfileHeaderAction(
        value: 'editProfile',
        label: context.l10n.profileEditTitle,
        icon: AppIcons.edit,
        primary: true,
        onSelected: (_) => onEditProfile!(),
        // Text sits on the page surface now, so the neutral tonal style is
        // enough — no filled pink or on-artwork white variant.
        buildInline: (context) => ParfaitButton.tonal(
          padding: const EdgeInsets.symmetric(
            horizontal: FuncSpacing.md,
            vertical: FuncSpacing.xs,
          ),
          minSize: const Size(0, 42),
          onPressed: onEditProfile,
          child: Text(
            context.l10n.profileEditTitle,
            textAlign: TextAlign.center,
          ),
        ),
      ),
    if (!isMe && onToggleFollow != null)
      _ProfileHeaderAction(
        value: 'toggleFollow',
        label: isFollowed ? context.l10n.unfollow : context.l10n.follow,
        icon: AppIcons.follow,
        primary: true,
        onSelected: (_) => onToggleFollow!(),
        buildInline: (_) => FollowSwitchButton(
          userId: user.id,
          userName: user.name,
          userAccount: user.account,
        ),
      ),
    ..._secondaryProfileActions(
      context,
      isMe: isMe,
      isFollowed: isFollowed,
      followRestrict: followRestrict,
      onFollowPrivately: onFollowPrivately,
      onDownloadAll: onDownloadAll,
      onCopyLink: onCopyLink,
      isMuted: isMuted,
      onToggleMute: onToggleMute,
    ),
  ];

  static List<_ProfileHeaderAction> _secondaryProfileActions(
    BuildContext context, {
    required bool isMe,
    required bool isFollowed,
    FollowRestrict? followRestrict,
    required VoidCallback? onFollowPrivately,
    required VoidCallback? onDownloadAll,
    required VoidCallback? onCopyLink,
    required bool isMuted,
    required VoidCallback? onToggleMute,
  }) => [
    if (!isMe && onFollowPrivately != null)
      _ProfileHeaderAction(
        value: 'followPrivately',
        label: !isFollowed
            ? context.l10n.followPrivately
            : switch (followRestrict) {
                FollowRestrict.private => context.l10n.followSwitchToPublic,
                FollowRestrict.public => context.l10n.followSwitchToPrivate,
                null => context.l10n.followSwitchVisibility,
              },
        icon: AppIcons.lock,
        onSelected: (_) => onFollowPrivately(),
      ),
    if (onDownloadAll != null)
      _ProfileHeaderAction(
        value: 'downloadAll',
        label: context.l10n.downloadAuthorWorks,
        icon: AppIcons.download,
        onSelected: (_) => onDownloadAll(),
      ),
    if (onCopyLink != null)
      _ProfileHeaderAction(
        value: 'copyLink',
        label: context.l10n.copyLink,
        icon: AppIcons.copy,
        onSelected: (_) => onCopyLink(),
      ),
    if (!isMe && onToggleMute != null)
      _ProfileHeaderAction(
        value: 'toggleMute',
        label: isMuted ? context.l10n.unmuteAuthor : context.l10n.muteAuthor,
        icon: isMuted ? AppIcons.userOffFilled : AppIcons.userOff,
        onSelected: (_) => onToggleMute(),
      ),
  ];

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final geometry = ReplicaProfileHeaderGeometry(
      shrinkOffset: shrinkOffset,
      minExtent: minExtent,
      maxExtent: maxExtent,
      shortWindow: ReplicaProfileHeaderGeometry.isShortWindow(
        MediaQuery.sizeOf(context),
      ),
    );
    final colors = ParfaitTheme.of(context).colors;
    final actions = _actions(context);
    final hasCover = user.backgroundImageUrl != null;
    final bannerHeight = topInset + _toolbarHeight + geometry.bannerBelow;
    // Layered header, bottom to top: banner → identity (clipped below the
    // toolbar) → fading toolbar surface → collapsed title → persistent
    // back/overflow controls.
    // The overlay affordance and the cover-scoped status bar share one
    // predicate (R4/R6): only while real artwork still sits behind the
    // toolbar do the persistent controls get the image-overlay style and
    // the status bar icons that contrast with the cover under it. A
    // cover-less surfaceContainerHigh band and the collapsed toolbar both
    // take the normal surface treatment.
    final overArtwork = hasCover && geometry.bannerBehindToolbar;
    return LiftableBar(
      child: _CoverSystemBars(
        coverUrl: user.backgroundImageUrl,
        overArtwork: overArtwork,
        bannerHeight: bannerHeight,
        // The banner scrolls up with the content: the status bar covers its
        // rows from shrinkOffset down.
        statusBarTop: shrinkOffset,
        statusBarBottom: shrinkOffset + topInset,
        child: Opacity(
          // First frame only: the delegate still holds the estimate extent
          // while the real identity height is being measured.
          opacity: expandedExtent == null ? 0 : 1,
          child: ColoredBox(
            color: colors.surfaces.pageGallery,
            child: LayoutBuilder(
              builder: (context, constraints) {
                return Stack(
                  fit: StackFit.expand,
                  clipBehavior: Clip.hardEdge,
                  children: [
                    // 1. Banner band: cover image, or a surfaceContainerHigh
                    // strip so the header separates from the page colour;
                    // either fades into the page at its bottom.
                    Positioned(
                      top: geometry.contentOffset,
                      left: 0,
                      right: 0,
                      height: bannerHeight,
                      child: _ProfileBackground(user: user),
                    ),
                    // 2. Identity block at natural height, clipped below the
                    // toolbar's bottom edge so avatar and text never enter
                    // the toolbar. Stays mounted (Offstage) when collapsed so
                    // the measurement keeps reporting.
                    Positioned(
                      top: minExtent,
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ClipRect(
                        child: OverflowBox(
                          minHeight: 0,
                          maxHeight: double.infinity,
                          alignment: Alignment.topCenter,
                          child: Transform.translate(
                            offset: Offset(
                              0,
                              geometry.contentOffset - minExtent,
                            ),
                            child: Offstage(
                              offstage: geometry.isFullyCollapsed,
                              child: _ReportSize(
                                onSize: (size) =>
                                    onExpandedExtentMeasured(size.height),
                                child: _ExpandedIdentity(
                                  user: user,
                                  bannerHeight: bannerHeight,
                                  shortWindow: geometry.shortWindow,
                                  actions: actions,
                                  stats: stats,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // 3. Toolbar surface fading in as the banner leaves.
                    // Modulate fill alpha directly instead of wrapping in
                    // `Opacity` (avoids an offscreen saveLayer every frame).
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: minExtent,
                      child: IgnorePointer(
                        child: ColoredBox(
                          color: colors.surfaces.pageGallery.withValues(
                            alpha:
                                colors.surfaces.pageGallery.a *
                                geometry.toolbarOpacity,
                          ),
                        ),
                      ),
                    ),
                    // 4. Collapsed toolbar title mounts only at full collapse.
                    if (geometry.isFullyCollapsed)
                      Align(
                        alignment: Alignment.topCenter,
                        child: SizedBox(
                          // The status-bar inset belongs above the actual
                          // 56dp toolbar controls. This keeps pinned chrome
                          // out of the system UI, which edge-to-edge
                          // (enforced from targetSdk 35) draws under.
                          height: minExtent,
                          child: Padding(
                            padding: EdgeInsets.only(top: topInset),
                            child: SizedBox(
                              height: _toolbarHeight,
                              child: _CollapsedProfile(user: user),
                            ),
                          ),
                        ),
                      ),
                    // 5. Persistent controls: mounted and tappable through
                    // the whole collapse interval. They switch to the
                    // image-overlay affordance only while real artwork still
                    // sits behind them (`overArtwork`).
                    PositionedDirectional(
                      top: topInset + FuncSpacing.xs,
                      end: FuncSpacing.sm,
                      // Each action shows once at a time: the name row's
                      // share and main action join the menu only when the
                      // row goes under the toolbar.
                      child: _ProfileHeaderMoreButton(
                        actions: actions,
                        includePrimary: geometry.nameRowUnderToolbar,
                        overArtwork: overArtwork,
                      ),
                    ),
                    // One persistent back button for both header states —
                    // stays mounted through the pop animation instead of
                    // being unmounted by a canPop flip (P3/P4).
                    PositionedDirectional(
                      top: topInset + FuncSpacing.xs,
                      start: FuncSpacing.sm,
                      child: _HeaderBackButton(overArtwork: overArtwork),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant ReplicaProfileHeaderDelegate oldDelegate) {
    return oldDelegate.user != user ||
        oldDelegate.isMe != isMe ||
        oldDelegate.selectedTabIndex != selectedTabIndex ||
        oldDelegate.onEditProfile != onEditProfile ||
        oldDelegate.isFollowed != isFollowed ||
        oldDelegate.followRestrict != followRestrict ||
        oldDelegate.onToggleFollow != onToggleFollow ||
        oldDelegate.onFollowPrivately != onFollowPrivately ||
        oldDelegate.onCopyLink != onCopyLink ||
        oldDelegate.onDownloadAll != onDownloadAll ||
        oldDelegate.isMuted != isMuted ||
        oldDelegate.onToggleMute != onToggleMute ||
        oldDelegate.onShare != onShare ||
        !listEquals(oldDelegate.stats, stats) ||
        oldDelegate.expandedExtent != expandedExtent ||
        oldDelegate.onExpandedExtentMeasured != onExpandedExtentMeasured ||
        oldDelegate.topInset != topInset;
  }
}

/// The status bar style over the profile header. While the cover sits under
/// the status bar, its icons contrast with that part of the cover, read
/// from a small decode of it; until that decode lands (or when it fails, and
/// the banner shows its placeholder) and once the cover has scrolled away,
/// they follow the page.
class _CoverSystemBars extends StatefulWidget {
  const _CoverSystemBars({
    required this.coverUrl,
    required this.overArtwork,
    required this.bannerHeight,
    required this.statusBarTop,
    required this.statusBarBottom,
    required this.child,
  });

  final String? coverUrl;
  final bool overArtwork;
  final double bannerHeight;

  /// The banner rows under the status bar, in banner coordinates.
  final double statusBarTop;
  final double statusBarBottom;

  final Widget child;

  @override
  State<_CoverSystemBars> createState() => _CoverSystemBarsState();
}

class _CoverSystemBarsState extends State<_CoverSystemBars> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  BannerSample? _sample;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stream == null && _sample == null) _resolve();
  }

  @override
  void didUpdateWidget(_CoverSystemBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverUrl != widget.coverUrl) _resolve();
  }

  @override
  void dispose() {
    _stopListening();
    super.dispose();
  }

  void _resolve() {
    _stopListening();
    _sample = null;
    final url = widget.coverUrl;
    if (url == null) return;
    final stream = PixivImage.providerFor(
      context,
      url,
      decodeWidth: BannerSample.decodeWidth,
    ).resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener(
      (info, _) => unawaited(_read(stream, info)),
      // The banner itself shows the failure; the icons follow the page.
      onError: (error, _) => log('profile cover sample failed: $error'),
    );
    _stream = stream..addListener(listener);
    _listener = listener;
  }

  void _stopListening() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _stream = null;
    _listener = null;
  }

  Future<void> _read(ImageStream stream, ImageInfo info) async {
    try {
      final image = info.image;
      final bytes = await image.toByteData();
      if (!mounted || stream != _stream || bytes == null) return;
      _stopListening();
      setState(() {
        _sample = BannerSample(
          rgba: bytes.buffer.asUint8List(),
          width: image.width,
          height: image.height,
        );
      });
    } finally {
      info.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final sample = _sample;
    // One tree shape in every state, so the header below never remounts.
    return LayoutBuilder(
      builder: (context, constraints) => FuncSystemBars(
        background: !widget.overArtwork || sample == null
            ? theme.brightness
            : sample.brightnessUnder(
                box: Size(constraints.maxWidth, widget.bannerHeight),
                top: widget.statusBarTop,
                bottom: widget.statusBarBottom,
                underlay: theme.colors.surfaces.pageGallery,
              ),
        child: widget.child,
      ),
    );
  }
}

/// Profile background banner shared by the collapsible sliver header and the
/// wide two-pane artist sidebar.
class ProfileBannerBackground extends StatelessWidget {
  const ProfileBannerBackground({super.key, required this.user});

  final UserEntity user;

  @override
  Widget build(BuildContext context) => _ProfileBackground(user: user);
}

/// Banner artwork band. Its lower part fades into the page surface, so the
/// banner has no hard edge under the avatar and the identity block. No
/// text is painted over the image, and the overlay controls carry their
/// own filled background.
class _ProfileBackground extends StatelessWidget {
  const _ProfileBackground({required this.user});

  /// Height of the fade at the banner's bottom: most of the band below
  /// the toolbar.
  static const fadeHeight = 64.0;

  final UserEntity user;

  @override
  Widget build(BuildContext context) {
    final surfaces = ParfaitTheme.of(context).colors.surfaces;
    return Stack(
      fit: StackFit.expand,
      children: [
        switch ((user.backgroundImageUrl, user.profileImageUrl)) {
          (final cover?, _) => PixivImage.detail(
            cover,
            fit: BoxFit.cover,
            // Background images have widely varying aspect ratios;
            // anchoring to the top keeps the main subject visible when the
            // header crops the lower part of a tall image.
            alignment: Alignment.topCenter,
          ),
          // No cover uploaded: the avatar's ambient light (THEME-19). It is
          // opaque, so it still hides the feed items scrolling underneath
          // (the tab strip below is opaque, so that seam is covered too).
          (null, final avatar?) => AmbientWash(
            image: PixivImage.providerFor(context, avatar, decodeWidth: 96),
          ),
          // Nothing to light the band: a lighter opaque container
          // separates it from the page colour (THEME-07, THEME-19).
          (null, null) => ColoredBox(color: surfaces.inset),
        },
        Positioned(
          key: const ValueKey('profile-banner-fade'),
          left: 0,
          right: 0,
          bottom: 0,
          height: fadeHeight,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    surfaces.pageGallery.withValues(alpha: 0),
                    surfaces.pageGallery,
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Everything below the toolbar while expanded, laid out at natural
/// height: a banner spacer (the banner itself is painted by the layered
/// header), the overlapping 80dp avatar, the name row — name and @account
/// on the left, share and the main action on the right — and the
/// counters. On a short window the avatar sits at the start of the name
/// row, under the banner, and on a medium-wide one the counters join the
/// row when they fit beside the name and the buttons. The measured height of this widget drives
/// [ReplicaProfileHeaderDelegate.expandedExtent].
class _ExpandedIdentity extends StatelessWidget {
  const _ExpandedIdentity({
    required this.user,
    required this.bannerHeight,
    required this.actions,
    required this.stats,
    this.shortWindow = false,
  });

  /// The main action never takes more than this share of the name row; a
  /// long name ellipsizes first, and the button's own label fitting
  /// handles anything wider.
  static const mainActionMaxShare = 0.50;

  final UserEntity user;
  final double bannerHeight;
  final List<_ProfileHeaderAction> actions;
  final List<ProfileHeaderStat> stats;
  final bool shortWindow;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    _ProfileHeaderAction? share;
    _ProfileHeaderAction? main;
    for (final action in actions) {
      if (action.value == 'share') {
        share = action;
      } else if (action.primary && action.buildInline != null) {
        main ??= action;
      }
    }
    final avatarRadius = shortWindow
        ? ReplicaProfileHeaderGeometry.shortAvatarRadius
        : ReplicaProfileHeaderGeometry.avatarRadius;
    final avatar = KeyedSubtree(
      key: const ValueKey('profile-expanded-avatar'),
      child: _Avatar(user: user, radius: avatarRadius),
    );
    return LayoutBuilder(
      builder: (context, constraints) => _build(
        context,
        theme: theme,
        rowWidth: constraints.maxWidth - 2 * FuncSpacing.lg,
        avatar: avatar,
        avatarRadius: avatarRadius,
        share: share,
        main: main,
      ),
    );
  }

  /// The least room the name keeps when the counters join its row.
  static const _minNameWidth = 96.0;

  /// On a large window the identity block keeps this content width, so the
  /// name and the buttons stay together instead of sitting at the window's
  /// two edges (B3). Left-aligned with the works grid below (LAYOUT-14).
  static const _wideIdentityWidth = ContentWidths.management;

  /// Whether a short window's counters fit in the name row beside the
  /// name, the share button and the main action at its widest.
  bool _statsFitInRow(
    BuildContext context,
    double rowWidth, {
    required bool share,
    required bool main,
  }) {
    if (!shortWindow ||
        stats.isEmpty ||
        !AppBreakpoints.useSideBySideForm(MediaQuery.sizeOf(context))) {
      return false;
    }
    final taken =
        2 * ReplicaProfileHeaderGeometry.shortAvatarRadius +
        FuncSpacing.md +
        (share ? ParfaitSpacing.touchMin : 0) +
        (main ? FuncSpacing.xs + rowWidth * mainActionMaxShare : 0) +
        FuncSpacing.sm;
    return ProfileStatRow.widthOf(context, stats) <=
        rowWidth - taken - _minNameWidth;
  }

  Widget _build(
    BuildContext context, {
    required ParfaitThemeData theme,
    required double rowWidth,
    required Widget avatar,
    required double avatarRadius,
    required _ProfileHeaderAction? share,
    required _ProfileHeaderAction? main,
  }) {
    final statsInRow = _statsFitInRow(
      context,
      rowWidth,
      share: share?.buildInline != null,
      main: main?.buildInline != null,
    );
    // A large window keeps the identity in one readable block: the buttons
    // follow the name instead of being pushed to the window's far edge.
    final wide =
        !shortWindow && rowWidth + 2 * FuncSpacing.lg >= AppBreakpoints.large;
    final nameColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          key: const ValueKey('profile-expanded-name'),
          user.name,
          style: theme.typography.titleLarge.copyWith(
            fontWeight: FontWeight.w700,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (user.account.isNotEmpty)
          Text(
            '@${user.account}',
            style: theme.typography.bodyMedium.copyWith(
              color: theme.colors.textSecondary,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );
    final nameRow = Padding(
      padding: const EdgeInsets.symmetric(horizontal: FuncSpacing.lg),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: wide
                ? _wideIdentityWidth - 2 * FuncSpacing.lg
                : double.infinity,
          ),
          child: Row(
            children: [
              if (shortWindow) ...[
                avatar,
                const SizedBox(width: FuncSpacing.md),
              ],
              if (wide)
                Flexible(fit: FlexFit.loose, child: nameColumn)
              else
                Expanded(child: nameColumn),
              if (statsInRow)
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    end: FuncSpacing.sm,
                  ),
                  child: ProfileStatRow(stats: stats),
                ),
              if (share?.buildInline != null) share!.buildInline!(context),
              if (main?.buildInline != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: FuncSpacing.xs,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: rowWidth * mainActionMaxShare,
                    ),
                    child: main!.buildInline!(context),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(height: bannerHeight),
        // A short window's row starts under the banner; otherwise under
        // the avatar's lower half.
        SizedBox(
          height: shortWindow
              ? FuncSpacing.sm
              : ReplicaProfileHeaderGeometry.nameRowBelowBanner,
        ),
        nameRow,
        if (stats.isNotEmpty && !statsInRow)
          Padding(
            // The blocks carry their own xs inset; line their text up
            // with the name.
            padding: const EdgeInsets.fromLTRB(
              FuncSpacing.lg - FuncSpacing.xs,
              FuncSpacing.xs,
              FuncSpacing.lg - FuncSpacing.xs,
              0,
            ),
            child: ProfileStatRow(stats: stats),
          ),
        const SizedBox(height: FuncSpacing.sm),
      ],
    );
    if (shortWindow) return column;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        column,
        // 80dp avatar centred on the banner's bottom edge, left-aligned.
        PositionedDirectional(
          start: FuncSpacing.lg,
          top: bannerHeight - avatarRadius,
          child: avatar,
        ),
      ],
    );
  }
}

/// Reports its laid-out size after every frame so the delegate's
/// [expandedExtent] tracks real content height (R1) instead of a
/// hard-coded value.
class _ReportSize extends SingleChildRenderObjectWidget {
  const _ReportSize({required this.onSize, required super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReportSize(onSize);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderReportSize renderObject,
  ) {
    renderObject.onSize = onSize;
  }
}

class _RenderReportSize extends RenderProxyBox {
  _RenderReportSize(this.onSize);

  ValueChanged<Size> onSize;
  Size? _lastReported;

  @override
  void performLayout() {
    super.performLayout();
    // A size change must not mark anything dirty during layout; report only
    // when size actually changed instead of scheduling a callback every frame.
    final reported = size;
    if (reported == _lastReported) return;
    _lastReported = reported;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      onSize(reported);
    });
  }
}

@immutable
class _ProfileHeaderAction {
  const _ProfileHeaderAction({
    required this.value,
    required this.label,
    required this.icon,
    required this.onSelected,
    this.primary = false,
    this.buildInline,
  });

  final String value;
  final String label;
  final IconData icon;
  final ValueChanged<BuildContext> onSelected;
  final bool primary;
  final WidgetBuilder? buildInline;
}

class _ProfileHeaderMoreButton extends StatelessWidget {
  const _ProfileHeaderMoreButton({
    required this.actions,
    required this.includePrimary,
    this.overArtwork = false,
  });

  final List<_ProfileHeaderAction> actions;
  final bool includePrimary;

  /// While artwork sits behind the control it takes the shared
  /// [ArtworkControls] look; on the normal surface it is a plain toolbar
  /// icon.
  final bool overArtwork;

  @override
  Widget build(BuildContext context) {
    final entries = actions
        .where((action) => includePrimary || !action.primary)
        .toList();
    if (entries.isEmpty) return const SizedBox.shrink();
    return AppMenuButton<_ProfileHeaderAction>(
      onSelected: (anchorContext, action) => action.onSelected(anchorContext),
      // Only the anchor stands on artwork; the menu keeps the theme's look.
      anchorBuilder: overArtwork
          ? (context, toggle) => ArtworkControls(
              child: ParfaitButton.iconCircle(
                floating: true,
                tooltip: context.l10n.showMenuTooltip,
                icon: UiIcons.more,
                onPressed: toggle,
              ),
            )
          : null,
      entries: [
        for (final action in entries)
          AppMenuEntry(value: action, icon: action.icon, label: action.label),
      ],
    );
  }
}

class _CollapsedProfile extends StatelessWidget {
  const _CollapsedProfile({required this.user});

  final UserEntity user;

  @override
  Widget build(BuildContext context) {
    // Three-section toolbar: leading spacer / centred title / trailing
    // spacer. The persistent back and overflow buttons overlay the two
    // 48px slots, so both ends reserve identical 56px chrome and the
    // title stays centred on screen.
    return Row(
      children: [
        const SizedBox(width: FuncSpacing.sm),
        const SizedBox(width: 48, height: 48),
        Expanded(
          child: Text(
            key: const ValueKey('profile-toolbar-title'),
            user.name,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ParfaitTheme.of(
              context,
            ).typography.titleMedium.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: 48, height: 48),
        const SizedBox(width: FuncSpacing.sm),
      ],
    );
  }
}

/// The profile header's single back affordance. [Navigator.canPop] flips
/// false the moment [Route.pop] removes the route from history — before
/// the pop animation finishes — which would unmount the button mid-slide
/// and leave it out of the pop snapshot. The first evaluation is latched:
/// a pushed page keeps its button until the route is gone.
class _HeaderBackButton extends StatefulWidget {
  const _HeaderBackButton({this.overArtwork = false});

  /// While artwork sits behind the button it takes the shared
  /// [ArtworkControls] look; on the normal surface it is a plain toolbar
  /// icon (R4).
  final bool overArtwork;

  @override
  State<_HeaderBackButton> createState() => _HeaderBackButtonState();
}

class _HeaderBackButtonState extends State<_HeaderBackButton> {
  var _canPop = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_canPop) _canPop = Navigator.of(context).canPop();
  }

  @override
  Widget build(BuildContext context) {
    if (!_canPop ||
        (DesktopCommandBarScope.isActiveOf(context) &&
            !EmbeddedHeaderScope.isActiveOf(context))) {
      return const SizedBox.shrink();
    }
    final tooltip = context.l10n.backButtonTooltip;
    final button = ParfaitBackButton(
      tooltip: tooltip,
      floating: widget.overArtwork,
      onPressed: () => Navigator.of(context).maybePop(),
    );
    return button;
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.user, required this.radius});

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

/// Pinned profile tab bar, a constant 56dp: one tab per work type the user
/// has (with its count), then the profile's other tabs.
class ReplicaProfileTabsDelegate extends SliverPersistentHeaderDelegate {
  ReplicaProfileTabsDelegate({
    required this.controller,
    required this.labels,
    required this.onTabTap,
    this.scrolled = false,
  });

  final ParfaitTabController controller;
  final List<String> labels;
  final ValueChanged<int> onTabTap;

  /// Whether a tab's content has scrolled under the strip. The strip is
  /// the page's top edge then, and casts the top bar's shadow.
  final bool scrolled;

  static const double _toolbarHeight = 56.0;

  @override
  double get minExtent => _toolbarHeight;

  @override
  double get maxExtent => minExtent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final colors = ParfaitTheme.of(context).colors;
    final tokens = FuncSemanticTokens.of(context);
    final scrollBehavior = ScrollConfiguration.of(context);
    final tabDragBehavior = scrollBehavior.copyWith(
      dragDevices: {
        ...scrollBehavior.dragDevices,
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
      },
    );
    return LiftableBar(
      child: ScrollEdgeShadow(
        visible: scrolled,
        child: ColoredBox(
          key: const ValueKey('profile-tabs'),
          color: colors.surfaces.pageGallery,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: scrolled
                  ? null
                  : Border(bottom: BorderSide(color: tokens.neutralHairline)),
            ),
            child: SafeArea(
              top: false,
              bottom: false,
              child: SizedBox(
                height: _toolbarHeight,
                child: ScrollConfiguration(
                  behavior: tabDragBehavior,
                  child: AppTabBar(
                    controller: controller,
                    onTap: onTabTap,
                    labels: labels,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant ReplicaProfileTabsDelegate oldDelegate) =>
      oldDelegate.controller != controller ||
      !listEquals(oldDelegate.labels, labels) ||
      oldDelegate.onTabTap != onTabTap ||
      oldDelegate.scrolled != scrolled;
}
