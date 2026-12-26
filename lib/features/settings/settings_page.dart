import 'dart:async';

import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/widgets.dart';

import '../../app/layout/content_widths.dart';
import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/navigation/forward_history.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/parfait_large_title_header.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/master_detail_workspace.dart';
import '../../app/widgets/settings/settings_anchor.dart';
import '../../app/widgets/settings/settings_group.dart';
import '../../app/widgets/settings/settings_tile.dart';
import '../../app/widgets/settings_load_error.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../app/ui/ui.dart';
import '../../core/auth/account_store.dart';
import '../../core/download/download_destination.dart';
import '../../core/download/naming_rule.dart';
import '../../core/translation/translation_service.dart';
import '../../core/mute/mute_store.dart';
import '../../core/navigation/route_observer.dart';
import '../../core/platform/package_info_provider.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/settings_controller.dart';
import '../../l10n/context.dart';
import 'network_probe_page.dart';
import 'network_settings_page.dart';
import 'pages/about_settings_page.dart';
import 'pages/account_settings_page.dart';
import 'pages/backup_settings_page.dart';
import 'pages/bottom_bar_settings_page.dart';
import 'pages/browse_settings_page.dart';
import 'pages/download_destination_page.dart';
import 'pages/download_settings_page.dart';
import 'pages/download_tasks_page.dart';
import 'pages/language_settings_page.dart';
import 'pages/motion_settings_page.dart';
import 'pages/muted_items_page.dart';
import 'pages/navigation_settings_page.dart';
import 'pages/recommendation_profile_page.dart';
import 'pages/theme_settings_page.dart';
import 'pages/translate_settings_page.dart';
import 'pages/translation_credentials_page.dart';
import 'settings_catalog.dart';
import 'settings_helpers.dart';
import 'settings_page_scaffold.dart';
import '../../app/icons/app_icons.dart';

export 'pages/about_settings_page.dart';
export 'pages/account_settings_page.dart';
export 'pages/backup_settings_page.dart';
export 'pages/bottom_bar_settings_page.dart';
export 'pages/muted_items_page.dart';
export 'pages/browse_settings_page.dart';
export 'pages/download_settings_page.dart';
export 'pages/download_destination_page.dart';
export 'pages/download_tasks_page.dart';
export 'pages/language_settings_page.dart';
export 'pages/motion_settings_page.dart';
export 'pages/navigation_settings_page.dart';
export 'pages/recommendation_profile_page.dart';
export 'pages/theme_settings_page.dart';
export 'pages/translate_settings_page.dart';

/// Wraps a settings leaf route so wide desktop/tablet viewports open inside
/// [MasterDetailWorkspace] with the target section active rather than dropping
/// into an isolated single-column page.
class SettingsAdaptiveHost extends StatefulWidget {
  const SettingsAdaptiveHost({
    super.key,
    required this.location,
    required this.narrowPage,
  });

  final String location;
  final Widget narrowPage;

  @override
  State<SettingsAdaptiveHost> createState() => _SettingsAdaptiveHostState();
}

class _SettingsAdaptiveHostState extends State<SettingsAdaptiveHost> {
  final _leafKey = GlobalKey(debugLabel: 'settings-adaptive-leaf');

  @override
  Widget build(BuildContext context) {
    final leaf = KeyedSubtree(key: _leafKey, child: widget.narrowPage);
    if (MasterDetailWorkspace.canDisplay(context)) {
      return SettingsPage(
        initialLocation: widget.location,
        initialLeafPage: leaf,
      );
    }
    return leaf;
  }
}

/// All settings, grouped by intent, with a search over every setting
/// (`/settings/all`, opened from the "me" dashboard or shell rail). While the
/// search has text, its results replace the groups.
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key, this.initialLocation, this.initialLeafPage});

  /// Optional deep-link location (e.g. `/settings/about`, `/settings/network`,
  /// `/settings/all?section=account`) used to initialize the detail pane on
  /// wide master-detail workspaces.
  final String? initialLocation;

  /// Optional pre-keyed leaf page handed over by [SettingsAdaptiveHost] so
  /// unsaved drafts survive wide↔narrow layout transitions without doubling
  /// the route's outer [SettingsFocusScope].
  final Widget? initialLeafPage;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _query = TextEditingController();
  final _searchFocus = FocusNode();
  final _indexBodyKey = GlobalKey(debugLabel: 'settings-index-body');
  final _selectedTileKey = GlobalKey(debugLabel: 'settings-selected-tile');
  final _detailNavigatorKey = GlobalKey<NavigatorState>(
    debugLabel: 'settings-detail',
  );
  final _draftRegistry = SettingsDraftRegistry();
  late final _detailObserver = SettingsDetailStackObserver(_syncDetailCanPop);
  GoRouter? _router;
  String? _revertedLocation;
  late SettingsPageRef _selectedPage;
  late String _initialDetailLocation;
  late bool _initialIsNestedChild;
  bool _detailCanPop = false;
  bool _pendingRevealSelected = false;
  int _revealAttempts = 0;

  @override
  void initState() {
    super.initState();
    final target = _resolveInitialTarget(widget.initialLocation);
    _selectedPage = target.rootRef;
    _initialDetailLocation = target.detailLocation;
    _initialIsNestedChild = target.isNestedChild;
    _pendingRevealSelected = _selectedPage != SettingsPageRef.account;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = GoRouter.maybeOf(context);
    if (identical(next, _router)) return;
    if (_router != null) {
      ForwardHistoryStack.ofRouter(
        _router!,
      ).unregisterSettingsDetailSync(_openInDetailPane);
    }
    _router = next;
    if (next != null) {
      ForwardHistoryStack.ofRouter(
        next,
      ).registerSettingsDetailSync(_openInDetailPane);
    }
  }

  void _applyOrGuardDetailLocation(String nextLocation, String? previousRoute) {
    if (!_draftRegistry.hasDirtyDraft) {
      _applyDetailLocation(nextLocation);
      return;
    }
    unawaited(
      _draftRegistry.confirmDiscardIfDirty(context).then((leave) {
        if (!mounted) return;
        if (leave) {
          _applyDetailLocation(nextLocation);
        } else if (_router != null &&
            previousRoute != null &&
            liveRouterUri(_router!).toString() != previousRoute) {
          _revertedLocation = previousRoute;
          _router!.go(previousRoute);
        }
      }),
    );
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextLocation = widget.initialLocation;
    if (nextLocation == oldWidget.initialLocation || nextLocation == null) {
      return;
    }
    if (nextLocation == _revertedLocation) {
      _revertedLocation = null;
      return;
    }
    final target = _resolveInitialTarget(nextLocation);
    if (MasterDetailWorkspace.canDisplay(context) &&
        _detailNavigatorKey.currentState != null) {
      if (!_detailCanPop && target.detailLocation == _initialDetailLocation) {
        return;
      }
      final prev = oldWidget.initialLocation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _applyOrGuardDetailLocation(target.detailLocation, prev);
      });
      return;
    }
    _initialDetailLocation = target.detailLocation;
    _initialIsNestedChild = target.isNestedChild;
    if (_selectedPage != target.rootRef) {
      setState(() {
        _selectedPage = target.rootRef;
        _pendingRevealSelected = _selectedPage != SettingsPageRef.account;
        _revealAttempts = 0;
      });
    }
  }

  @override
  void dispose() {
    if (_router != null) {
      ForwardHistoryStack.ofRouter(
        _router!,
      ).unregisterSettingsDetailSync(_openInDetailPane);
    }
    _draftRegistry.dispose();
    _query.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  ({SettingsPageRef rootRef, String detailLocation, bool isNestedChild})
  _resolveInitialTarget(String? rawLocation) {
    if (rawLocation == null || rawLocation.isEmpty) {
      return (
        rootRef: SettingsPageRef.account,
        detailLocation: SettingsPageRef.account.path,
        isNestedChild: false,
      );
    }
    final uri = Uri.parse(rawLocation);
    final section = uri.queryParameters['section'];
    if (section != null && section.isNotEmpty) {
      for (final candidate in SettingsPageRef.values) {
        if (candidate.name == section ||
            candidate.path == '/settings/$section') {
          final root = candidate.parent ?? candidate;
          final focus = uri.queryParameters[focusQuery];
          final loc = focus == null
              ? candidate.path
              : Uri(
                  path: candidate.path,
                  queryParameters: {focusQuery: focus},
                ).toString();
          return (
            rootRef: root,
            detailLocation: loc,
            isNestedChild: candidate.parent != null,
          );
        }
      }
    }
    if (uri.path == '/settings/all' || uri.path == '/settings') {
      return (
        rootRef: SettingsPageRef.account,
        detailLocation: SettingsPageRef.account.path,
        isNestedChild: false,
      );
    }
    final pageRef = _pageRefForPath(uri.path);
    final rootRef =
        pageRef?.parent ??
        pageRef ??
        _rootRefForSubPath(uri.path) ??
        SettingsPageRef.account;
    final isNestedChild =
        (pageRef != null && pageRef.parent != null) ||
        (pageRef == null && _rootRefForSubPath(uri.path) != null);
    return (
      rootRef: rootRef,
      detailLocation: rawLocation,
      isNestedChild: isNestedChild,
    );
  }

  void _syncDetailCanPop() {
    if (!mounted) return;
    final canPop = _detailNavigatorKey.currentState?.canPop() ?? false;
    if (canPop != _detailCanPop) {
      setState(() => _detailCanPop = canPop);
    }
  }

  SettingsPageRef? _pageRefForPath(String path) {
    for (final ref in SettingsPageRef.values) {
      if (ref.path == path) return ref;
    }
    return null;
  }

  SettingsPageRef? _rootRefForSubPath(String path) {
    if (path == '/settings/translate/credentials' ||
        path.startsWith('/settings/translate/credentials/')) {
      return SettingsPageRef.translate;
    }
    if (path == '/settings/about/licenses' ||
        path.startsWith('/settings/about/')) {
      return SettingsPageRef.about;
    }
    if (path == '/settings/tasks') return SettingsPageRef.download;
    return null;
  }

  void _scheduleRevealSelected() {
    if (!_pendingRevealSelected) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _revealSelectedIfReady(),
    );
  }

  void _revealSelectedIfReady() {
    if (!mounted || !_pendingRevealSelected) return;
    final ctx = _selectedTileKey.currentContext;
    if (ctx == null) {
      if (_revealAttempts < 6) {
        _revealAttempts++;
        _scheduleRevealSelected();
      } else {
        _pendingRevealSelected = false;
      }
      return;
    }
    _pendingRevealSelected = false;
    _revealAttempts = 0;
    final renderObject = ctx.findRenderObject();
    if (renderObject == null) return;
    final scrollable = Scrollable.maybeOf(ctx);
    if (scrollable == null) return;
    final viewport = RenderAbstractViewport.maybeOf(renderObject);
    if (viewport == null) return;
    final position = scrollable.position;
    if (!position.hasContentDimensions) return;
    final revealTop = viewport.getOffsetToReveal(renderObject, 0.0).offset;
    final revealBottom = viewport.getOffsetToReveal(renderObject, 1.0).offset;
    if (position.pixels < revealBottom || position.pixels > revealTop) {
      final target = viewport
          .getOffsetToReveal(renderObject, 0.5)
          .offset
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      position.jumpTo(target);
    }
  }

  void _openInDetailPane(String location) {
    if (!_detailCanPop && location == _initialDetailLocation) return;
    if (!_draftRegistry.hasDirtyDraft) return _applyDetailLocation(location);
    unawaited(
      _draftRegistry.confirmDiscardIfDirty(context).then((leave) {
        if (leave && mounted) _applyDetailLocation(location);
      }),
    );
  }

  void _applyDetailLocation(String location) {
    final uri = Uri.parse(location);
    final pageRef = _pageRefForPath(uri.path);
    final rootRef = pageRef?.parent ?? pageRef ?? _rootRefForSubPath(uri.path);
    if (rootRef != null && rootRef != _selectedPage) {
      setState(() {
        _selectedPage = rootRef;
        _pendingRevealSelected = true;
        _revealAttempts = 0;
      });
    }
    final isNestedChild =
        (pageRef != null && pageRef.parent != null) ||
        (pageRef == null && rootRef != null);
    _initialDetailLocation = location;
    _initialIsNestedChild = isNestedChild;
    final navigator = _detailNavigatorKey.currentState;
    if (navigator == null) return;
    if (isNestedChild && rootRef != null) {
      unawaited(
        navigator.pushAndRemoveUntil<void>(
          _buildDetailRoute(rootRef.path, instant: true),
          (_) => false,
        ),
      );
      unawaited(navigator.pushNamed<void>(location));
      return;
    }
    unawaited(navigator.pushNamedAndRemoveUntil<void>(location, (_) => false));
  }

  List<Route<dynamic>> _buildInitialDetailRoutes() => [
    if (_initialIsNestedChild && _initialDetailLocation != _selectedPage.path)
      _buildDetailRoute(_selectedPage.path, instant: true),
    _buildDetailRoute(
      _initialDetailLocation,
      instant: true,
      useInitialLeaf: true,
    ),
  ];

  Future<void> _pushInDetailPane(String location) {
    final navigator = _detailNavigatorKey.currentState;
    if (navigator == null) return Future<void>.value();
    return navigator.pushNamed<void>(location);
  }

  Route<dynamic> _buildDetailRoute(
    String location, {
    bool instant = false,
    bool useInitialLeaf = false,
  }) {
    final uri = Uri.parse(location);
    final page = useInitialLeaf && widget.initialLeafPage != null
        ? widget.initialLeafPage!
        : SettingsFocusScope(
            target: uri.queryParameters[focusQuery],
            child: _buildDetailPage(uri),
          );
    return buildSettingsDetailRoute(
      context,
      location: location,
      page: page,
      instant: instant,
    );
  }

  Widget _buildDetailPage(Uri uri) {
    final path = uri.path;
    const creds = '/settings/translate/credentials';
    if (path == creds || path.startsWith('$creds/')) {
      final p = path == creds ? '' : path.substring(creds.length + 1);
      return TranslationCredentialsPage(baidu: p == 'baidu');
    }
    return switch (path) {
      '/settings/account' => const AccountSettingsPage(),
      '/settings/theme' => const ThemeSettingsPage(),
      '/settings/language' => const LanguageSettingsPage(),
      '/settings/translate' => const TranslateSettingsPage(),
      '/settings/motion' => const MotionSettingsPage(),
      '/settings/browse' => const BrowseSettingsPage(),
      '/settings/browse/recommendation' => const RecommendationProfilePage(),
      '/settings/navigation' => const NavigationSettingsPage(),
      '/settings/navigation/bottom-bar' => const BottomBarSettingsPage(),
      '/settings/muted' => const MutedItemsPage(),
      '/settings/network' => const NetworkSettingsPage(),
      '/settings/network/probe' => const NetworkProbePage(),
      '/settings/network/advanced' => const NetworkAdvancedSettingsPage(),
      '/settings/download' => const DownloadSettingsPage(),
      '/settings/download/destination' => const DownloadDestinationPage(),
      '/settings/download/novel-destination' => const NovelDestinationPage(),
      '/settings/backup' => const BackupSettingsPage(),
      '/settings/tasks' => const DownloadTasksPage(),
      '/settings/about' => const AboutSettingsPage(),
      '/settings/about/licenses' => const _VersionedLicensesSettingsPage(),
      _ => const AccountSettingsPage(),
    };
  }

  Widget _buildSearchField(
    BuildContext context, {
    required EdgeInsetsGeometry padding,
    bool dockTopRight = false,
  }) {
    return Padding(
      padding: padding,
      child: ParfaitPageSearchBar(
        controller: _query,
        focusNode: _searchFocus,
        hintText: context.l10n.settingsSearchHint,
        dockTopRight: dockTopRight,
        maxWidth: double.infinity,
        onChanged: (_) => setState(() {}),
        onClear: () => setState(() {}),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final slice = ref.watch(
      settingsProvider.select((async) {
        final s = async.value;
        return (
          hasError: async.hasError,
          error: async.hasError ? async.error : null,
          summary: s == null
              ? null
              : (
                  themeCode: s.themeCode,
                  languageTag: s.languageTag,
                  translationProvider: s.translationProvider,
                  reduceMotion: s.reduceMotion,
                  animationSpeed: s.animationSpeed,
                  networkMode: s.networkMode,
                  namingPreset: s.namingRule.preset,
                  downloadDestination: s.downloadDestination,
                ),
        );
      }),
    );
    final query = _query.text;
    final masterDetail = MasterDetailWorkspace.canDisplay(context);
    final showLargeTitle =
        !masterDetail && slice.summary != null && query.trim().isEmpty;
    if (masterDetail && _pendingRevealSelected && query.trim().isEmpty) {
      _scheduleRevealSelected();
    }

    final Widget body = KeyedSubtree(
      key: _indexBodyKey,
      child: slice.hasError
          ? SettingsLoadError(
              error: slice.error!,
              onRetry: () => ref.read(settingsProvider.notifier).reload(),
            )
          : slice.summary == null
          ? const FeedLoading()
          : _buildSettingsIndexList(
              context,
              ref,
              summary: slice.summary!,
              query: query,
              selectedPage: masterDetail ? _selectedPage : null,
              selectedTileKey: masterDetail ? _selectedTileKey : null,
              showChevron: !masterDetail,
              onSelectLocation: masterDetail ? _openInDetailPane : null,
            ),
    );

    if (!masterDetail) {
      final paperSurface = settingsPageSurface(context);
      return ParfaitPageSearchBar.shortcutHost(
        context: context,
        focusNode: _searchFocus,
        controller: _query,
        child: ParfaitScaffold(
          backgroundColor: paperSurface,
          resizeToAvoidBottomInset: false,
          appBar: AppTopBar(
            backgroundColor: paperSurface,
            contentWidth: ContentWidths.settings,
            largeTitle: showLargeTitle,
            scrollableLargeTitle: true,
            title: Text(context.l10n.settingsTitle),
          ),
          floatingSearchBar: _buildSearchField(
            context,
            padding: EdgeInsets.zero,
          ),
          body: settingsBottomSearchScrimBody(child: body),
        ),
      );
    }

    return ParfaitPageSearchBar.shortcutHost(
      context: context,
      focusNode: _searchFocus,
      controller: _query,
      child: settingsMasterPopScope(
        draftRegistry: _draftRegistry,
        detailCanPop: _detailCanPop,
        detailNavigatorKey: _detailNavigatorKey,
        child: MasterDetailWorkspace(
          title: Text(context.l10n.settingsTitle),
          masterTop: _buildSearchField(
            context,
            dockTopRight: true,
            padding: const EdgeInsets.fromLTRB(
              ParfaitSpacing.md,
              ParfaitSpacing.sm,
              ParfaitSpacing.md,
              ParfaitSpacing.xs,
            ),
          ),
          masterBody: body,
          detail: SettingsDetailScope(
            onPush: _pushInDetailPane,
            draftRegistry: _draftRegistry,
            child: Navigator(
              key: _detailNavigatorKey,
              observers: [_detailObserver],
              onGenerateInitialRoutes: (navigator, initialRoute) =>
                  _buildInitialDetailRoutes(),
              onGenerateRoute: (routeSettings) => _buildDetailRoute(
                routeSettings.name ?? SettingsPageRef.account.path,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The row icon of each settings page, on the index and in the settings
/// fold of the "me" page.
const settingsPageIcons = <SettingsPageRef, IconData>{
  SettingsPageRef.account: AppIcons.accountManage,
  SettingsPageRef.theme: AppIcons.palette,
  SettingsPageRef.language: AppIcons.globe,
  SettingsPageRef.translate: AppIcons.translate,
  SettingsPageRef.motion: AppIcons.motion,
  SettingsPageRef.browse: AppIcons.illust,
  SettingsPageRef.navigation: AppIcons.layoutNav,
  SettingsPageRef.muted: AppIcons.ban,
  SettingsPageRef.network: AppIcons.network,
  SettingsPageRef.download: AppIcons.download,
  SettingsPageRef.backup: AppIcons.backup,
  SettingsPageRef.about: AppIcons.info,
};

typedef _SettingsIndexSummary = ({
  int themeCode,
  String languageTag,
  TranslationProvider translationProvider,
  bool reduceMotion,
  AnimationSpeed animationSpeed,
  NetworkMode networkMode,
  NamingPreset namingPreset,
  DownloadDestination downloadDestination,
});

Widget _buildSettingsIndexList(
  BuildContext context,
  WidgetRef ref, {
  required _SettingsIndexSummary summary,
  required String query,
  SettingsPageRef? selectedPage,
  GlobalKey? selectedTileKey,
  bool showChevron = true,
  ValueChanged<String>? onSelectLocation,
}) {
  void openLocation(String location) {
    if (onSelectLocation != null) {
      onSelectLocation(location);
    } else {
      openSettingsPage(context, location);
    }
  }

  final trimmedQuery = query.trim();
  final List<Widget> items;
  if (trimmedQuery.isEmpty) {
    items = [
      if (selectedPage == null)
        ParfaitLargeTitleHeader(title: Text(context.l10n.settingsTitle)),
      ..._indexGroups(
        context,
        ref,
        summary,
        selectedPage: selectedPage,
        selectedTileKey: selectedTileKey,
        showChevron: showChevron,
        openLocation: openLocation,
      ),
    ];
  } else {
    final results = searchSettings(context.l10n, query);
    items = results.isEmpty
        ? [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: ParfaitSpacing.xxl),
              child: FeedEmpty(
                icon: AppIcons.searchOff,
                title: context.l10n.settingsSearchEmpty,
              ),
            ),
          ]
        : [
            SettingsGroup(
              children: [
                for (final result in results)
                  SettingsTile(
                    title: result.label,
                    showChevron: showChevron,
                    subtitle: result.path.isEmpty
                        ? null
                        : Text(result.path.join(' › ')),
                    onTap: () => openLocation(result.location),
                  ),
              ],
            ),
          ];
  }

  return NotificationListener<ScrollStartNotification>(
    onNotification: (notification) {
      if (notification.dragDetails != null) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      return false;
    },
    child: settingsNarrowBody(
      SmoothWheelScroll(
        builder: (context, controller, physics) => DeferredCacheListView(
          controller: controller,
          physics: physics,
          // A bounded ~15-tile list: prebuilding it, from the second frame,
          // keeps maxScrollExtent stable during a fling.
          scrollCacheExtent: const ScrollCacheExtent.pixels(2000),
          padding: EdgeInsets.only(
            top: ParfaitSpacing.xs,
            bottom: ParfaitSpacing.xl + BottomInsetScope.of(context),
          ),
          children: items,
        ),
      ),
    ),
  );
}

/// The settings pages grouped by intent, as the index lists them, each
/// row with its monochrome icon and live summary.
List<Widget> _indexGroups(
  BuildContext context,
  WidgetRef ref,
  _SettingsIndexSummary summary, {
  SettingsPageRef? selectedPage,
  GlobalKey? selectedTileKey,
  bool showChevron = true,
  required ValueChanged<String> openLocation,
}) {
  final l10n = context.l10n;
  final groups = <(String, List<SettingsPageRef>)>[
    (l10n.accountSettings, const [SettingsPageRef.account]),
    (
      l10n.settingsGroupAppearance,
      const [
        SettingsPageRef.theme,
        SettingsPageRef.language,
        SettingsPageRef.translate,
        SettingsPageRef.motion,
      ],
    ),
    (
      l10n.settingsGroupBrowse,
      const [
        SettingsPageRef.browse,
        SettingsPageRef.navigation,
        SettingsPageRef.muted,
      ],
    ),
    (
      l10n.settingsGroupNetwork,
      const [SettingsPageRef.network, SettingsPageRef.download],
    ),
    (l10n.settingsGroupData, const [SettingsPageRef.backup]),
    ('Parfait', const [SettingsPageRef.about]),
  ];
  return [
    for (final (title, pages) in groups)
      SettingsGroup(
        title: Text(title),
        children: [
          for (final page in pages)
            KeyedSubtree(
              key: selectedPage == page ? selectedTileKey : null,
              child: SettingsTile.topLevel(
                setting: page,
                icon: settingsPageIcons[page],
                selectedIcon: page == SettingsPageRef.about
                    ? AppIcons.infoFilled
                    : null,
                subtitle: _pageSummary(context, ref, summary, page),
                selected: selectedPage == page,
                showChevron: showChevron,
                onTap: () => openLocation(page.path),
              ),
            ),
        ],
      ),
  ];
}

/// The summary under a settings page's row. Root summaries answer "what
/// is the current value" (Android summary convention): concrete values,
/// never a description of the title. Pages without one natural value
/// (browse, navigation, backup) carry a static hint instead.
Widget _pageSummary(
  BuildContext context,
  WidgetRef ref,
  _SettingsIndexSummary settings,
  SettingsPageRef page,
) {
  final l10n = context.l10n;
  return switch (page) {
    SettingsPageRef.account => Text(
      ref.watch(accountStoreProvider.select((a) => a.value?.current?.name)) ??
          l10n.signedOut,
    ),
    SettingsPageRef.theme => Text(themeModeLabel(context, settings.themeCode)),
    SettingsPageRef.language => Text(languageDisplayName(settings.languageTag)),
    SettingsPageRef.translate => _TranslationSummary(
      provider: settings.translationProvider,
    ),
    SettingsPageRef.motion => Text(
      settings.reduceMotion
          ? l10n.reduceMotion
          : animationSpeedLabel(context, settings.animationSpeed),
    ),
    SettingsPageRef.browse => Text(l10n.settingsBrowseHint),
    SettingsPageRef.navigation => Text(l10n.settingsNavigationHint),
    SettingsPageRef.muted => () {
      final count = ref.watch(
        effectiveMutesProvider.select((m) => m.totalCount),
      );
      return Text(
        count == 0 ? l10n.mutedEmpty : l10n.settingsMutedSummary(count),
      );
    }(),
    SettingsPageRef.network => Text(
      networkModeLabel(context, settings.networkMode),
    ),
    SettingsPageRef.download => Text(
      '${namingPresetLabel(context, settings.namingPreset)}\n'
      '${downloadDestinationLabel(context, settings.downloadDestination)}',
    ),
    SettingsPageRef.backup => Text(l10n.backupHint),
    SettingsPageRef.about => const _VersionSummary(),
    _ => throw ArgumentError.value(page, 'page', 'not on the settings index'),
  };
}

/// Translation summary = provider label, plus the configured/unconfigured
/// state for credential-backed providers (D8). The existence probe only
/// checks key presence — secret values are never read for display.
class _TranslationSummary extends ConsumerStatefulWidget {
  const _TranslationSummary({required this.provider});

  final TranslationProvider provider;

  @override
  ConsumerState<_TranslationSummary> createState() =>
      _TranslationSummaryState();
}

class _TranslationSummaryState extends ConsumerState<_TranslationSummary>
    with RouteAware {
  Future<bool>? _configured;
  RouteObserver<ModalRoute<dynamic>>? _observer;
  ModalRoute<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    _configured = _probe();
  }

  /// Key-existence probe for the *current* provider (D8) — answers
  /// "configured?" without loading secret values.
  Future<bool>? _probe() {
    final store = ref.read(translationCredentialStoreProvider);
    return switch (widget.provider) {
      TranslationProvider.baidu => store.hasBaidu(),
      TranslationProvider.translationLlm => store.hasLlm(),
      _ => null,
    };
  }

  @override
  void didUpdateWidget(_TranslationSummary oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A provider switch must not keep showing the previous provider's
    // credential state under the new label.
    if (oldWidget.provider != widget.provider) {
      _configured = _probe();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final observer = RouteObserverScope.maybeOf(context);
    final route = ModalRoute.of(context);
    if (identical(observer, _observer) && identical(route, _route)) return;
    _unsubscribe();
    _observer = observer;
    _route = route;
    if (observer != null && route != null) {
      observer.subscribe(this, route);
    }
  }

  void _unsubscribe() {
    final observer = _observer;
    final route = _route;
    if (observer != null && route != null) observer.unsubscribe(this);
  }

  /// The credentials page may have written or cleared keys while it
  /// covered this route — re-probe when the settings root resurfaces.
  @override
  void didPopNext() {
    final probe = _probe();
    // Block body: an arrow closure would return the Future to setState,
    // which asserts against exactly that.
    setState(() {
      _configured = probe;
    });
  }

  @override
  void dispose() {
    _unsubscribe();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(translationCredentialsRevisionProvider, (_, _) {
      final probe = _probe();
      if (!mounted) return;
      setState(() {
        _configured = probe;
      });
    });
    final label = translationProviderLabel(context, widget.provider);
    final configured = _configured;
    if (configured == null) return Text(label);
    return FutureBuilder<bool>(
      future: configured,
      builder: (context, snapshot) {
        final state = snapshot.data;
        // Pending or a store error degrades to the bare provider label:
        // the credentials page owns surfacing store failures; the summary
        // never invents a state.
        if (state == null) return Text(label);
        final l10n = context.l10n;
        final status = state
            ? l10n.settingsCredentialConfigured
            : l10n.settingsCredentialNotConfigured;
        return Text('$label · $status');
      },
    );
  }
}

/// Version string under the about entry, shown as the about page shows it:
/// the platform package's version, without the build number.
class _VersionSummary extends ConsumerWidget {
  const _VersionSummary();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final version = ref.watch(packageInfoProvider).asData?.value.version;
    return Text(version ?? '—');
  }
}

/// Hosts the licenses page inside wide master-detail with the resolved package
/// version, matching the standalone `/settings/about/licenses` route.
class _VersionedLicensesSettingsPage extends ConsumerWidget {
  const _VersionedLicensesSettingsPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final version = ref.watch(packageInfoProvider).asData?.value.version;
    return LicensesSettingsPage(applicationVersion: version);
  }
}
