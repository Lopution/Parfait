import 'package:go_router/go_router.dart';
import 'package:flutter/widgets.dart';

/// Root-level app overlay prefixes shared by routing, keyboard back-handling,
/// and desktop rail highlighting (`ARCH-03`).
const overlayRootPaths = <String>['/me', '/reverse-image', '/downloads'];

/// Whether [path] is a root overlay or a nested route pushed beneath one.
bool isOverlayPath(String? path) {
  if (path == null) return false;
  for (final root in overlayRootPaths) {
    if (path == root || path.startsWith('$root/')) return true;
  }
  return false;
}

/// Maps a root overlay [uri] (including nested detail routes pushed beneath
/// `/me`, `/downloads`, or `/reverse-image`) to its desktop rail section.
DesktopRailSection? overlayRailSectionForUri(Uri? uri) {
  if (uri == null || !isOverlayPath(uri.path)) return null;
  final path = uri.path;
  if (path == '/downloads' || path.startsWith('/downloads/')) {
    return DesktopRailSection.downloads;
  }
  if (path == '/me' || path.startsWith('/me/')) {
    final tab = uri.queryParameters['tab'];
    return tab == null || tab == 'bookmarks'
        ? DesktopRailSection.bookmarks
        : DesktopRailSection.none;
  }
  return DesktopRailSection.none;
}

/// Resolves the active desktop rail section across root overlays (highest
/// priority, including nested pushes like `/downloads/illust/1`), the branch-4
/// stack, and branch-hosted library routes (`/downloads`, `/me`).
DesktopRailSection resolveDesktopRailSection(
  GoRouter? router, {
  required int currentBranch,
  required int meBranch,
  required GlobalKey<NavigatorState>? branchKey,
}) {
  if (router == null) return DesktopRailSection.none;
  final root = rootTopUri(router);
  if (overlayRailSectionForUri(root) case final overlaySection?) {
    return overlaySection;
  }
  if (currentBranch == meBranch && branchKey != null) {
    final branchSection = desktopRailSectionOfBranch(router, branchKey);
    if (branchSection != DesktopRailSection.none) return branchSection;
  }
  final uri =
      (branchKey == null ? null : branchTopUri(router, branchKey)) ?? root;
  if (uri == null) return DesktopRailSection.none;
  final p = uri.path;
  if (p == '/downloads' || p.endsWith('/downloads')) {
    return DesktopRailSection.downloads;
  }
  final tab = uri.queryParameters['tab'];
  return (p == '/me' || p.endsWith('/me')) &&
          (tab == null || tab == 'bookmarks')
      ? DesktopRailSection.bookmarks
      : DesktopRailSection.none;
}

/// Sub-destinations hosted inside branch 4 (`/settings`) that appear as
/// dedicated entries on the desktop [ShellRail] (`NAV-20`).
enum DesktopRailSection { none, bookmarks, downloads, settings }

const _settingsSubPathSegments = <String>{
  'all',
  'account',
  'theme',
  'language',
  'translate',
  'motion',
  'browse',
  'navigation',
  'muted',
  'network',
  'download',
  'backup',
  'tasks',
  'about',
};

/// Whether [path] belongs to the full Settings workspace (`/settings/all` or
/// any settings leaf page) rather than `我的` (`/settings`) or its library
/// sub-pages (`me`, `downloads`, `history`, etc.).
bool isSettingsSubPath(String? path) {
  if (path == null || !path.startsWith('/settings/')) return false;
  final rest = path.substring('/settings/'.length);
  return _settingsSubPathSegments.contains(rest.split('/').first);
}

ShellRouteMatch? _findBranchMatch(
  List<RouteMatchBase> matches,
  GlobalKey<NavigatorState> branchKey,
) {
  for (final match in matches) {
    if (match is ShellRouteMatch) {
      if (match.navigatorKey == branchKey) return match;
      final nested = _findBranchMatch(match.matches, branchKey);
      if (nested != null) return nested;
    }
  }
  return null;
}

Uri? _uriOfMatch(RouteMatchBase match, Uri configUri) {
  if (match is ImperativeRouteMatch) return match.matches.uri;
  final location = match.matchedLocation;
  if (configUri.path == location) return configUri;
  return Uri.tryParse(location);
}

/// Top-most URI across the root router stack, including imperative `push`es.
Uri? rootTopUri(GoRouter router) {
  final config = router.routerDelegate.currentConfiguration;
  if (config.matches.isEmpty) return config.uri;
  return _uriOfMatch(config.matches.last, config.uri);
}

/// Top-most URI currently visible inside [branchKey]'s navigator.
Uri? branchTopUri(GoRouter router, GlobalKey<NavigatorState> branchKey) {
  final config = router.routerDelegate.currentConfiguration;
  final branch = _findBranchMatch(config.matches, branchKey);
  if (branch == null || branch.matches.isEmpty) return null;
  return _uriOfMatch(branch.matches.last, config.uri);
}

/// Resolves which dedicated desktop rail section owns branch 4's current stack.
///
/// Walks from the top-most match downward so detail pages pushed from `收藏`,
/// `下载`, or `设置` keep their originating rail section highlighted instead of
/// snapping back to `我的`.
DesktopRailSection desktopRailSectionOfBranch(
  GoRouter router,
  GlobalKey<NavigatorState> branchKey,
) {
  final config = router.routerDelegate.currentConfiguration;
  final branch = _findBranchMatch(config.matches, branchKey);
  if (branch == null || branch.matches.isEmpty) return DesktopRailSection.none;
  for (var i = branch.matches.length - 1; i >= 0; i--) {
    final section = desktopRailSectionForUri(
      _uriOfMatch(branch.matches[i], config.uri),
    );
    if (section != DesktopRailSection.none) return section;
  }
  return DesktopRailSection.none;
}

/// Maps a single branch-4 [uri] to its dedicated desktop rail section, if any.
DesktopRailSection desktopRailSectionForUri(Uri? uri) {
  if (uri == null) return DesktopRailSection.none;
  final path = uri.path;
  if (isSettingsSubPath(path)) return DesktopRailSection.settings;
  if (path == '/settings/downloads') return DesktopRailSection.downloads;
  if (path == '/settings/me') {
    final tab = uri.queryParameters['tab'];
    if (tab == null || tab == 'bookmarks') return DesktopRailSection.bookmarks;
  }
  return DesktopRailSection.none;
}
