---
prefix: SYS
applies_to:
  - lib/app/system_ui.dart
  - lib/app/widgets/app_top_bar.dart
  - lib/features/novel/**
  - lib/features/illust/viewer/**
  - lib/features/profile/profile_header_delegate.dart
reviewed: 2026-12-06
---

# System bars and immersive pages

### SYS-01 system_ui.dart is the only system UI owner
- **Rule:** Only `lib/app/system_ui.dart` mentions `SystemChrome.`,
  `SystemUiOverlayStyle(` or `AnnotatedRegion<SystemUiOverlayStyle>`.
  Other code uses `FuncSystemBars`, `funcSystemBarsStyle` and
  `setSystemUiMode`.
- **Why:** Scattered calls left pages with the wrong bar icons after a
  theme switch or a pop.
- **Check:** `test/architecture/ui_conventions_test.dart` "system UI has exactly one owner"
- **Code:** `lib/app/system_ui.dart`

### SYS-02 Override bar style by wrapping, decoupling top and bottom bars when needed
- **Rule:** A page needing another bar style wraps itself in
  `FuncSystemBars(background:, navBarBackground:)`; unmounting restores the root
  style on the next frame. `funcSystemBarsStyle(statusBarBackground,
  {navBarBackground})` decouples status-bar icon contrast from the bottom
  system navigation bar so top-bar contrast changes never make bottom
  navigation icons illegible.
- **Why:** Imperative resets missed pop paths, and coupling both bars to a
  dark compact header painted white navigation-bar icons onto a light page.
- **Check:** `test/system_ui_test.dart` "a page with no AppBar keeps bar icons inverted to the theme" "a scoped FuncSystemBars overrides the root and restores" "the image viewer pins light bar icons while mounted"
- **Code:** `lib/app/system_ui.dart`, `lib/app/widgets/app_top_bar.dart`

### SYS-03 Immersive pages restore the bars on pop and when covered
- **Rule:** A page hiding system bars enters `immersiveSticky` in `initState`,
  shows `edgeToEdge` with chrome open, subscribes to `RouteObserverScope`
  (`RouteAware`) to restore `edgeToEdge` when covered (`didPushNext`) and
  re-apply `immersiveSticky` on return (`didPopNext` and transition dismissal),
  and restores `edgeToEdge` in `onPopInvokedWithResult` (`didPop`) and
  `dispose`. Every call goes `unawaited` through `setSystemUiMode`. On ColorOS /
  Realme UI / OxygenOS Android 11+ devices, `setSystemUiMode(immersiveSticky)`
  maps to `SystemUiMode.manual(overlays: [SystemUiOverlay.bottom])` so the
  status bar hides edge-to-edge while keeping 120Hz delivery.
- **Why:** Covered pages must never inherit hidden bars, returning from a viewer
  restores hidden bars, popping reveals the underlying page's status bar, and
  ColorOS locks fullscreen `SurfaceView` windows to 60Hz when both bars hide.
- **Check:** `test/system_ui_test.dart` "the viewer hides to immersiveSticky and exits to edgeToEdge" "novel reader restores edgeToEdge when covered and re-enters immersiveSticky on pop" "Oplus immersive policy queries channel once, keeps bottom overlay for 120Hz, and drops stale races"
- **Code:** `lib/app/system_ui.dart`, `lib/features/novel/novel_reader_stage.dart`, `android/app/src/main/kotlin/io/github/lopution/parfait/DisplayPolicyChannel.kt`

### SYS-04 Lay out from stable insets while the bars hide
- **Rule:** A page that hides the system bars does not lay out from live
  `MediaQuery` padding. It keeps each edge's largest with-bars
  `viewPadding` and reseeds only when the screen size changes.
- **Why:** Hidden bars report zero insets; the novel reader repaginated on
  every chrome toggle.
- **Check:** manual — rotating while immersive adjusts the body once on
  the first chrome reveal; the reader's commit gate keeps the anchor.
- **Code:** `lib/features/novel/novel_reader_stage.dart`

### SYS-05 SafeArea goes inside edge-to-edge chrome
- **Rule:** Bars drawn to the screen edge (bottom bar, reader bars, card
  sheet) paint their background surface through the system inset and put
  `SafeArea` inside it to lift the controls.
- **Why:** An outer `SafeArea` moved the reader chrome's background off the
  edge and left a bare strip.
- **Check:** manual
- **Code:** `lib/app/widgets/func_bottom_nav.dart`, `lib/features/novel/novel_reader_stage.dart`

### SYS-06 Status-bar icons contrast with the cover under them
- **Rule:** While a profile cover sits behind the toolbar, the status-bar
  icons take the brightness of the cover rows under the status bar at the
  current scroll offset, read from a 64px-wide decode of the cover
  (`BannerSample`, split at the equal-contrast luminance). Before that
  decode lands, if it fails, once collapsed and without a cover they follow
  the page. The header keeps one tree shape in every case.
- **Why:** Light icons over a light surface were unreadable, and fixed
  light icons were unreadable over a white cover.
- **Check:** `test/banner_sample_test.dart` "the status bar takes the brightness of the cover rows under it"
- **Code:** `lib/features/profile/profile_header_delegate.dart`, `lib/features/profile/banner_sample.dart`

### SYS-07 Pages out of sight keep the insets and constraints they last saw
- **Rule:** Every page route and inactive `TabSlideStack` slot wraps its subtree in `FrozenWhileHidden` (or `FrozenWhileHidden.when(hidden: !active)`): while hidden (`TickerMode` off or `hidden: true`), the subtree keeps the `MediaQueryData`, `HomeShellChrome`, and already-sized `BoxConstraints` it last saw, skipping hidden relayouts on window/keyboard resizes and calling `markNeedsLayout` on reveal.
- **Why:** Covered and hidden subtrees stay attached; without freezing, each reader bar toggle, desktop window resize, or keyboard frame rebuilt and relaid out hidden scaffolds/tabs.
- **Check:** `test/func_page_test.dart` "a page ${covered ? 'covered by a route' : 'in a hidden branch'} keeps the media and shell chrome it saw until it shows again"
- **Code:** `lib/app/navigation/frozen_while_hidden.dart`, `lib/app/navigation/func_page.dart`, `lib/app/widgets/tab_swipe_switcher.dart`, `lib/app/widgets/func_bottom_nav.dart`
