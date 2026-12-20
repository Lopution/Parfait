---
prefix: NAV
applies_to:
  - lib/app/navigation/**
  - lib/app/startup_gate.dart
  - lib/app/widgets/home_branch_stack.dart
  - lib/app/widgets/func_bottom_nav*.dart
  - lib/app/ui/chrome/parfait_tab_bar.dart
  - lib/app/widgets/app_top_bar.dart
  - lib/app/widgets/tab_swipe_switcher.dart
  - lib/app/widgets/replica_scaffold.dart
  - lib/app/motion/scroll_hide.dart
  - lib/app/touch_exploration_scope.dart
  - lib/features/home/**
  - lib/features/search/search_input_page.dart
  - lib/features/search/search_page.dart
  - lib/features/illust/detail/illust_detail_page.dart
  - lib/features/illust/detail/widgets/detail_overlay_frame.dart
reviewed: 2026-12-05
---

# Navigation, shell and tabs

## Contents

- [Routes and stacks](#routes-and-stacks)
- [Bottom bar](#bottom-bar)
- [Branch switching and re-tap](#branch-switching-and-re-tap)
- [Top bars, tabs and choices](#top-bars-tabs-and-choices)
- [Resize and keyboard back](#resize-and-keyboard-back)

## Routes and stacks

### NAV-01 Navigate through the typed route facade
- **Rule:** Pages navigate via typed helpers in `route_facade.dart` / `routes.dart` using durable path/query parameters; `extra` carries only optional first-frame snapshots and pages must render without it.
- **Why:** Untyped `extra` routes broke state restoration and deep links.
- **Check:** `test/navigation_restoration_test.dart` "restores the active search branch and its nested route" "viewer page replacement survives route restoration"
- **Code:** `lib/app/navigation/routes.dart`, `lib/app/navigation/route_facade.dart`

### NAV-02 The router instance never rebuilds
- **Rule:** Settings, account, and provider updates never recreate `GoRouter`; restoration scope IDs, `PageStorageKey`s, and `restorationId`s stay stable.
- **Why:** Recreating the router discards every branch stack and restoration state.
- **Check:** manual — the app creates its router once in state
- **Code:** `lib/app/app.dart`, `lib/app/navigation/routes.dart`

### NAV-03 Back at a branch root returns to the start page, which confirms
- **Rule:** Back at any non-start branch root switches to `homeBackDestination` (live choice, or run-opening destination for "last used"). At the start root on Android, back shows `homeExitHint` and arms `homeExitWindow` (2 s) for a second-back exit (cleared on push, overlay, branch switch, or backgrounding); other platforms defer to the OS.
- **Why:** User decision: keeps double-back exit predictable without stale hints or surprise exits.
- **Check:** `test/navigation_router_test.dart` "a rearranged bar starts, goes back and reaches hidden pages" "a second back at the start exits; interruptions reset the hint"; `test/home_destination_test.dart` "back lands on the start page, the one used last where a run opened"
- **Code:** `lib/features/home/home_page.dart`

### NAV-04 Content opens on the current stack
- **Rule:** Content pushes stay on the active branch stack (guarded by a debug assertion rejecting cross-branch pushes); only the bottom bar/rail switches branches. Overlay routes (`/me`, `/reverse-image`, `/downloads`) open anywhere; beside a rail, `/me` and `/downloads` push on the current stack except from the viewer (NAV-20), and "back to work" pops the viewer instead of pushing a duplicate detail page. On desktop `FormFactor.pc`, middle-clicking an unmuted artwork/novel/author/tag or choosing "Open in new tab" opens a detached secondary workspace `Navigator` tab beside the permanent root `StatefulNavigationShell` without recreating `GoRouter` (`NAV-02`) or disturbing feed scroll positions, while `Ctrl/Cmd+Click` remains exclusively reserved for `FEED-24` batch selection.
- **Why:** Cross-branch pushes switched tabs unexpectedly and stacked duplicate pages, while desktop users still need non-disruptive background tabs for multi-item browsing without breaking `GoRouter` or `FEED-24`.
- **Check:** `test/navigation_router_test.dart` "branch pushes are rejected outside the visible branch" "tag search stays on the stack it was opened from"; `test/e2e/desktop_workspace_e2e_test.dart` "Middle-click opens background tabs while preserving muted safety and Ctrl+Click batch selection"
- **Code:** `lib/app/navigation/routes.dart`, `lib/app/navigation/route_facade.dart`, `lib/app/window/desktop_workspace_tabs.dart`, `lib/app/widgets/middle_click_region.dart`

### NAV-05 A page that can be alone on the stack has an up location
- **Rule:** Pages reachable via deep link or startup redirect pass `ReplicaScaffold(upLocation:)` so back with an empty stack navigates there instead of exiting.
- **Why:** Deep-linked pages otherwise exited the app on back.
- **Check:** manual
- **Code:** `lib/app/widgets/replica_scaffold.dart`

### NAV-06 Search swaps routes instead of stacking them
- **Rule:** Full search input and results swap via `pushReplacement`; wide docked panels close first before pushing/replacing results (NAV-25); `context.replace` is reserved for in-page query updates (tab/type).
- **Why:** Prevents back from walking through every prior search query.
- **Check:** `test/navigation_router_test.dart` "search input and results stay on the requesting stack"; `test/search_input_test.dart` "submitting a search replaces input so back returns home"
- **Code:** `lib/app/navigation/routes.dart`, `lib/features/search/search_result_page.dart`, `lib/features/search/docked_search.dart`

### NAV-23 The startup gate rescues only an auth stack
- **Rule:** When signed in, `StartupGate` routes home only when both the top path and base configuration URI (`routerDelegate.currentConfiguration.uri`) are login/welcome/splash. Add-account login pushed over an app page stays and pops on success (including WebView, clipboard import, and external OAuth callback via top-level `/login/callback`, which replaces an active `/login` or `/login/callback` instead of stacking); cold-start shares over splash stay until back returns to splash. The gate listens to `routerDelegate` post-frame as well.
- **Why:** Prevented token refreshes from aborting add-account OAuth or dismissing cold-start shared images, and stopped repeated OAuth callbacks from stacking multiple login pages.
- **Check:** `test/startup_gate_test.dart` "add account survives the gate rebuilding under it" "an image shared into a cold start stays open until back"; `test/login_page_test.dart` "add-account clipboard import pops login and queues clipboard-replaced toast without dropping success toast" "external OAuth callback shows busy spinner, replaces /login without stacking, and pops back on add-account"; `tool/dev_workbench/catalog/os_e2e_flows.json` "os.oauth.callback_recovers_to_home" "os.oauth.callback_zero_errors"
- **Code:** `lib/app/startup_gate.dart`, `lib/features/login/login_page.dart`, `lib/app/navigation/routes.dart`

## Bottom bar

### NAV-10 Pushed pages cover the bar
- **Rule:** While a branch root is covered by a pushed route or an exiting transition (`ExitAwareRouteObserver` tracking popup exits in `didPopNext` plus `didRemove`/`didReplace` stack listeners, and `BranchRootScaffold` caching `BranchStackCoveredNotifier` in `initState` to release post-frame in `dispose` because `ref` is already disposed on unmount), the real bar goes `Offstage` and the root draws an inert copy in place so both overlap seamlessly at push start and pop/removal completion. Scroll-hidden bars (`ScrollHideTracker`, gated by `autoHideFloatingChromeProvider` — toggling off reveals hidden chrome immediately) accept foreground-branch root scroll notifications (including live `dragDetails != null` drags), ignore synthetic zero-delta `ScrollUpdateNotification`s (`announceTabScroll`), reveal on top-edge bouncing pull-downs (`pixels <= minScrollExtent + 0.5`), upward settles at the top edge, and short-range (`< travel`) upward scrolls, and recover via `HomeShellChrome.revealBottomBarOf` on in-branch tab switches, `reTapScrollToTop`, ranking date resets, rail-to-bar resizes, and `AppLifecycleState.resumed` (`HomeBranchStack` keeps `LiquidGlassHost` mounted unconditionally with a stable `BackdropKey`). On phones across Android and iOS, `FuncBottomNav` uses an elevated neutral dock (`FuncBottomNavSurface`, controlled by `BottomBarStyleScope`: `floatingBottomBar` switching between a floating stadium island and a full-width docked bar, with `LiftableBar(floating: true)` capturing only its isolated transparent `RepaintBoundary` during Hero flights) paired with `FuncBottomNavDock` (raw `Listener` instant lens lift/glide without cancelling pressed taps on upward drift off the bar, dual-layer `DockLensComposite` superellipse clipping keeping outside icons unselected/outlined while rendering active filled+tinted icons magnified `1.14x` via a cached strip bitmap strictly inside the lens to avoid Impeller CJK glyph-atlas churn, whole-dock press swell, `MotionSpring.dockJelly`, edge overdrag translation, 100ms fling projection, and lifecycle pointer cancel on app pause/inactivity). `HomeBranchStack` disables root horizontal branch swiping on iOS.
- **Why:** Prevented bottom bars from floating over pushed pages, permanently locking offstage after state-restoration/remount `dispose()`, stranding off-screen across background pauses or bouncing/short feeds, or baking artwork corners into Hero flights; unified mobile navigation around spring physics without a Material pink icon pill.
- **Check:** `test/navigation_router_test.dart` "a pushed branch route covers the bar and hands it back" "removing a branch popup without pop hands the bottom bar back"; `test/motion_test.dart` "bouncing top pull-down, near-top settle, short range, and zero-delta synthesis"; `test/home_branch_stack_test.dart` "hidden bottom bar returns on rail-to-bar resize, in-branch tab switch, and re-tap" "covered BranchRootScaffold dispose releases cover; resume reveals hidden bar and clears stuck dock pointer" "Android and iOS share opaque elastic sliding-lens dock and support drag scrubbing" "bottom nav respects docked floatingBottomBar false" "iOS bottom nav uses opaque sliding lens and blocks root branch swipe"
- **Code:** `lib/app/widgets/func_bottom_nav.dart`, `lib/app/widgets/func_bottom_nav_surface.dart`, `lib/app/motion/scroll_hide.dart`, `lib/app/motion/hero_lifted_bars.dart`, `lib/app/navigation/home_shell_metrics.dart`, `lib/app/widgets/home_branch_stack.dart`, `lib/app/widgets/tab_swipe_switcher.dart`, `lib/core/navigation/route_observer.dart`, `lib/app/ui/glass/liquid_glass_surface.dart`

### NAV-11 The bar does not hide under touch exploration
- **Rule:** Scrolling never hides the bar while touch exploration is active (and enabling it restores a hidden bar); widgets read `MediaQuery.accessibleNavigationOf` as rewritten by `TouchExplorationScope`.
- **Why:** Flutter's raw engine flag is true whenever any accessibility service runs, not only TalkBack.
- **Check:** `test/home_branch_stack_test.dart` "the bottom bar stays on screen while scrolling" "a polluted engine flag does not pin the bar" "starting touch exploration brings a hidden bar back"
- **Code:** `lib/app/touch_exploration_scope.dart`, `lib/app/widgets/home_branch_stack.dart`

### NAV-19 The user arranges the bar; branches keep their numbers
- **Rule:** Bar and rail follow `homeArrangementProvider` (Me stays, >= 2 items remain) while branch indices and routes never renumber; off-bar pages open from Me (and Recommended shows a search action when Search is hidden). `/` lands on `homeStartDestination` (persisting "last used" only on app hide).
- **Why:** User request; renumbering broke restoration and per-switch writes rebuilt the app root.
- **Check:** `test/navigation_router_test.dart` "a rearranged bar starts, goes back and reaches hidden pages"; `test/home_destination_test.dart` "a saved bar keeps Me and two destinations whatever it says" "back lands on the start page, the one used last where a run opened"
- **Code:** `lib/core/navigation/home_destination.dart`, `lib/app/widgets/home_branch_stack.dart`, `lib/features/settings/pages/bottom_bar_settings_page.dart`

## Branch switching and re-tap

### NAV-13 Re-tapping a destination is an edge event
- **Rule:** Active-destination re-tap pops its stack to root and emits once on `ReTapChannel` (`ChangeNotifier`, never `ValueNotifier`); consumers scroll post-frame via `reTapScrollToTop` or trigger `PullToRefresh.trigger` when already at top.
- **Why:** `ValueNotifier` dropped repeat taps and pre-pop scrolls targeted covered pages.
- **Check:** `test/home_branch_stack_test.dart` "a same-destination tap emits one event per tap" "a re-tap pops the branch stack back to its root"
- **Code:** `lib/app/widgets/home_branch_stack.dart`, `lib/app/pull_to_refresh.dart`

## Top bars, tabs and choices

### NAV-17 No Material segmented buttons; peer views use tabs, compact 2–4 option selectors may use ParfaitSegmented
- **Rule:** Peer page-level views use `ParfaitTabBar`; long option lists use `SettingsMenuTile` or `SettingsGroup` of `SettingsChoiceTile`; booleans use `SettingsControl`; list/gallery filters use `FilterMenuButton` / `DesktopGalleryControls`. Raw Material `SegmentedButton` and legacy tab-replacing switches remain banned; borderless solid-pill `ParfaitSegmented` is permitted strictly for compact 2–4 option toggles and inline setting selectors (such as color style or theme controls).
- **Why:** User decision: keeps peer navigation cleanly on tabs and bans bordered Material segmented controls while allowing tactile borderless pill selectors for compact 2–4 option settings.
- **Check:** `test/architecture/ui_conventions_test.dart` "no segmented buttons"
- **Code:** `lib/app/ui/controls/parfait_segmented.dart`, `lib/app/widgets/filter_menu_button.dart`, `lib/app/widgets/feed/desktop_gallery_controls.dart`

### NAV-18 Page top bars are AppTopBar
- **Rule:** All page headers use `AppTopBar` (leading-aligned titles, `ScrollEdgeShadow` on scroll). Under `DesktopCommandBarScope` or `EmbeddedHeaderScope`, non-immersed bars lay out at exact 52dp (`kDesktopPageHeaderHeight`, no extra wrapper inflating height to 56dp) with a 1dp `neutralHairline` bottom edge and omit redundant implicit `BackButton`s (keeping explicit `up` paths).
- **Why:** Unifies bar shadows, removes the 4dp gap below flat headers, and avoids duplicate desktop back arrows beside `DesktopCommandBar`.
- **Check:** `test/architecture/ui_conventions_test.dart` "page top bars are AppTopBar"
- **Code:** `lib/app/widgets/app_top_bar.dart`, `lib/app/widgets/replica_scaffold.dart`, `lib/app/widgets/master_detail_workspace.dart`

## Resize and keyboard back

### NAV-21 A resize keeps every branch, its stack and its place
- **Rule:** Resizing/folding reparents branch Navigators via stable `GlobalKey`s (preserving stacks and scroll offsets), preserves the on-screen image index across single-column <-> two-pane detail transitions (measured from laid-out pages, guarding narrow reveal against visibility overwrite and keeping `DetailImagePager` synced via `didUpdateWidget`), aligns skeleton/stand-in/stage two-pane split ratios via `detailTwoPaneMetrics`, and anchors `DetailOverlayFrame` with a persistent `GlobalKey` across the 960x600 threshold without wrapping it in `LayoutBuilder`.
- **Why:** Prevents losing navigation stacks or reading position, avoids `GlobalKey` build/layout reparenting assertions, and eliminates skeleton-to-stage column jumps when resizing windows or folding devices.
- **Check:** `test/home_branch_stack_test.dart` "a resize keeps every branch, its stack and its scroll"
- **Code:** `lib/app/widgets/home_branch_stack.dart`, `lib/features/illust/detail/illust_detail_page.dart`, `lib/features/illust/detail/illust_detail_scroll.dart`, `lib/features/illust/detail/illust_detail_shells.dart`, `lib/features/illust/detail/widgets/detail_overlay_frame.dart`, `lib/features/illust/detail/widgets/detail_image_pager.dart`, `lib/features/illust/detail/widgets/illust_detail_skeleton.dart`

### NAV-22 Esc goes back
- **Rule:** `KeyboardBack` maps `Esc` to the router's `popRoute` (unfocusing text fields first; no-op at the start root), using a dedicated intent because page routes disable `DismissIntent`.
- **Why:** Gives keyboard users parity with system back.
- **Check:** `test/home_branch_stack_test.dart` "Esc goes back as the system back does, short of leaving"
- **Code:** `lib/app/navigation/keyboard_back.dart`, `lib/app/app.dart`
