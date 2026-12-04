---
prefix: FB
applies_to:
  - lib/app/widgets/app_menu_button.dart
  - lib/app/widgets/prompt_*.dart
  - lib/app/widgets/app_snack_bar.dart
  - lib/app/widgets/undo_snack_bar.dart
  - lib/app/widgets/unmute_undo.dart
  - lib/app/widgets/card_actions/**
  - lib/app/motion/app_overlays.dart
  - lib/app/haptics/**
  - lib/app/clipboard.dart
  - lib/core/platform/image_clipboard.dart
  - lib/app/widgets/bookmark_switch_button.dart
  - lib/app/widgets/follow_switch_button.dart
  - lib/app/widgets/watchlist_toggle.dart
  - lib/app/widgets/comment_composer.dart
  - lib/app/widgets/feed/desktop_gallery_controls.dart
reviewed: 2026-12-04
---

# Menus, overlays, prompts, undo and haptics

## Contents

- [Menus and overlays](#menus-and-overlays)
- [Prompts](#prompts)
- [Undo](#undo)
- [Haptics](#haptics)
- [Late callbacks](#late-callbacks)

## Menus and overlays

### FB-01 Menus are AppMenuButton
- **Rule:** Overflow and choice menus use `AppMenuButton` / `AppMenuEntry`,
  never `PopupMenuButton`. A touch outside closes the menu and is consumed
  (never scrolling or tapping the page below); back closes the menu before
  the page.
- **Why:** The closing touch scrolled or tapped the page below, and back
  bypassed open menus.
- **Check:** `test/app_menu_button_test.dart` "the closing touch never scrolls the page below" "the closing touch never taps the control below" "back closes the menu before the page"
- **Code:** `lib/app/widgets/app_menu_button.dart`

### FB-02 Dialogs and sheets go through app_overlays.dart
- **Rule:** Dialogs and bottom sheets open through `showAppDialog` /
  `showAppBottomSheet` (`PopupRoute` hosting a 2-detent floating-to-docked
  `RoundedSuperellipseBorder` `ParfaitSheet` / `AppBottomSheet` with
  `FuncShape.sheetFloating` corners, horizontal/bottom viewport insets,
  `PromptCover`, and a release-to-dismiss barrier);
  adaptive overlays (`showAppAdaptiveDialog`, `showAppAdaptiveSideSheet`,
  `showAppAdaptivePopover`) decouple wide containers (`useWideOverlay`) from
  pointer anchoring (`usePointerOverlay`). `showAppDatePicker` presents
  `AppDatePickerDialog` backed by `ParfaitCalendar` with local day clamping,
  and dialogs use `AppAlertDialog` backed by `ParfaitDialog` (with inner
  `Material` for `TextField`s). `showAppPanel` hosts docked panels (NAV-25)
  and `showAppContextMenu` opens root-navigator pointer menus (PAGE-18).
- **Why:** Keeps overlay barriers, touch blocking, assistive dismiss actions,
  date clamping, and dialog text-field rendering consistent across platforms.
- **Check:** `test/architecture/ui_conventions_test.dart` "app modal overlays funnel through app_overlays.dart", `test/app_overlays_test.dart` "a drag outside closes it on release, one layer only" "the page below never sees a touch on the scrim" "AppDatePickerDialog clamps out-of-range today and returns a local DateTime" "AppAlertDialog mounts ParfaitDialog with inner Material for TextField" "ParfaitSheet handles scroll handoff, detents and reduced motion"
- **Code:** `lib/app/motion/app_overlays.dart`, `lib/app/widgets/app_dialog.dart`, `lib/app/widgets/app_date_picker.dart`, `lib/app/ui/overlays/parfait_dialog.dart`, `lib/app/ui/controls/parfait_calendar.dart`

### FB-03 Each action appears once at a time
- **Rule:** A menu or sheet lists only actions not already on screen. A
  row's secondary actions open from a ⋮ `AppMenuButton` on the row, not a
  one-entry sheet. The card long-press sheet names its subject (thumbnail,
  title, author) and has no bookmark entry, since every card has a heart.
  A long press is a shortcut, never the only way: the detail page's ⋮
  carries the card sheet's actions and the heart's bookmark sheet, and a
  profile's ⋮ mutes or unmutes its user.
- **Why:** Duplicate entries made users unsure which control acted. Watch
  later, the mutes and tagged bookmarks were reachable only by a long
  press nothing on screen hinted at.
- **Check:** `test/illust_detail_actions_test.dart` "the ⋮ menu carries the long-press actions too", `test/user_profile_test.dart` "someone else's overflow mutes them, then offers the unmute"
- **Code:** `lib/app/widgets/card_actions`

## Prompts

### FB-04 Every prompt goes through PromptHost
- **Rule:** Transient messages use `showAppSnackBar` (errors:
  `showErrorSnackBar`), rendered by `PromptHost` via pure-widgets
  `ParfaitBannerCard` (and top-right `ParfaitBannerStack` when `stack: true` on
  desktop), while inline page banners use `ParfaitInlineBanner`. `SnackBar`,
  `SnackBarAction`, `showSnackBar`, `ScaffoldMessenger`, and `MaterialBanner`
  do not appear in `lib/`; direct `PromptHost` access is pinned to a few files.
  Feedback that lands after an await takes its host first through
  `deferAppSnackBar` (errors: `deferErrorSnackBar`).
- **Why:** The Scaffold path anchored to geometry the floating shell bar
  does not have and read the polluted accessibility flag; pure-widgets banners
  keep notification chrome unified off Material.
- **Check:** `test/architecture/ui_conventions_test.dart` "prompts have exactly one host" "retired Material widgets stay banned outside lib/app/ui/"
- **Code:** `lib/app/widgets/prompt_host.dart`, `lib/app/widgets/app_snack_bar.dart`, `lib/app/ui/overlays/parfait_banner.dart`

### FB-05 Prompt lifetime, dwell and placement
- **Rule:** A prompt belongs to the host and survives push, pop and branch
  switches. A new prompt replaces the current one unless it passes
  `replaceCurrent: false` (ordered steps). The dwell starts after the
  entrance and goes through the platform's recommended timeout; an action
  pins the prompt only under touch exploration. Chrome registers a
  `PromptAnchor` so prompts rest above it; the shell rail registers one
  on its start edge, so prompts centre on the content beside it. A prompt whose message stops
  being true before its dwell ends takes itself down through the callback
  `showAppSnackBar` returns (the exit hint, NAV-03). `PromptCover` compares
  monotonic open/show sequence numbers so modals cover earlier prompts while
  prompts triggered inside an open modal stay visible and clickable until a
  newer modal opens above them.
- **Why:** Prompts died with their page; action prompts stayed forever for
  users of always-on accessibility services. The dwell runs past the
  entrance and the platform timeout, so it cannot time a window.
- **Check:** `test/prompt_host_test.dart` "a new prompt replaces the current one and drops the queue" "a prompt shown after a modal opens stays visible and clickable until a newer modal covers it", `test/navigation_router_test.dart` "a second back at the start exits; interruptions reset the hint"
- **Code:** `lib/app/widgets/prompt_host.dart`, `lib/app/widgets/prompt_anchor.dart`

## Undo

### FB-06 Reversible actions act at once and offer Undo
- **Rule:** Reversible actions (unfollow, unmute, watch-later removal,
  batch removals) run immediately and offer Undo through
  `showUndoSnackBar`; only irreversible ones (deleting a file, clearing
  history, cancelling downloads) confirm first. Unbookmark offers no Undo:
  tapping the heart again is the undo. A mute offers no Undo either, the
  same entry now unmutes; it confirms with a plain prompt, since the
  detail page and a profile do not change otherwise.
- **Why:** User decision, following Shaft. A mute from the detail page
  or a profile gave no sign it had landed.
- **Check:** `test/undo_flows_test.dart` "a removed bookmark offers no Undo; the heart brings it back private with its tags"
- **Code:** `lib/app/widgets/undo_snack_bar.dart`

### FB-07 Undo restores exactly or not at all
- **Rule:** Undo re-adds with the original visibility and tags. When those
  are unknown (lookup failed, offline queue, failed delete), the removal
  still happens but no Undo is offered. Never guess "public".
- **Why:** Restoring a private bookmark or follow as public would expose it.
- **Check:** `test/undo_flows_test.dart` "a private follow comes back private" "without the original visibility there is no Undo"
- **Code:** `lib/core/bookmark`, `lib/core/user`

### FB-08 Undo outlives its page
- **Rule:** `showUndoSnackBar` and `deferUndoSnackBar` capture the
  `ProviderContainer`, prompt host and localizations before any await; `onUndo`
  receives the container. Flows that animate or write before showing Undo
  capture the account boundary and entry snapshot up front so quick back keeps
  Undo on the prior route while an account switch never deletes another
  account's rows or shows cross-account Undo.
- **Why:** Undo pressed after the page closed used a disposed context, and
  gating Undo on `mounted` or reading the account after an exit animation
  dropped Undo on quick back and deleted the new account's matching rows.
- **Check:** `test/undo_flows_test.dart` "a private follow comes back private"; `test/watchlater_page_test.dart` "popping mid-exit keeps Undo on previous route and account switch never deletes the other account"
- **Code:** `lib/app/widgets/undo_snack_bar.dart`, `lib/features/watchlater/watchlater_page.dart`, `lib/core/watchlater/watch_later_store.dart`

### FB-09 Bookmark and follow have one UI entry each
- **Rule:** UI code toggles bookmarks through `toggleBookmark` and follows
  through `toggleFollowWithUndo`, never through the action providers
  directly. Both play their haptic on the tap, as the state flips:
  adding plays `success`, removing `select`, a failure adds `error`.
  The failure's prompt comes from whoever sent the request (the entries,
  the sheets, Undo), read before it (FB-15); the buttons do not listen
  for the entry's error.
- **Why:** Those entries own the undo snapshot, the haptic and the error
  prompt; direct calls skipped them. A follow played `select` while a
  bookmark played `success` for the same kind of moment. The buttons'
  error listeners said nothing once a scroll or a refresh had taken the
  button, and the bookmark sheet's failure showed twice.
- **Check:** `test/follow_switch_button_test.dart` "the sheet offers direct actions for each follow state", `test/bookmark_switch_button_test.dart` "a failed add says why, also once its heart is gone" "failed confirm keeps the sheet open and preserves the draft"
- **Code:** `lib/app/widgets/bookmark_switch_button.dart`, `lib/app/widgets/follow_switch_button.dart`

## Haptics

### FB-10 Vibrate only for a state change the user caused
- **Rule:** Haptics confirm a user-caused state change. Navigation taps (tabs,
  bottom bar taps, swipes, opening pages, back), high-frequency events (edges,
  zoom limits, continuous drag frames) and background events (a download
  finishing, a queued action replaying) are silent; only discrete destination
  slot-crossing while drag-scrubbing the bottom bar lens (`FuncBottomNavDock`)
  may play `AppHaptics.tick`. Every visual feedback is complete without haptics.
- **Why:** User decision; vibration for ordinary navigation taps and background
  events read as feedback for something else, while a single detent tick marks
  crossing into a new slot during interactive lens scrubbing.
- **Check:** `test/architecture/ui_conventions_test.dart` "navigation chrome stays silent" "haptics have exactly one owner"
- **Code:** `lib/app/haptics/app_haptics.dart`, `lib/app/widgets/func_bottom_nav_surface.dart`

### FB-11 Callers name a role, not an effect
- **Rule:** Callers play an `AppHaptics` role (`select`, `toggleOn/Off`,
  `tick`, `thresholdOn/Off`, `longPress`, `confirm`, `success`, `error`).
  The role-to-effect tables live only in the platform drivers (Android
  `HapticPlanner.kt` and iOS `IosHapticsDriver`, FB-17). A new role needs a
  real caller and platform mappings.
- **Why:** Effects chosen per call site felt different on every ROM.
- **Check:** `android/app/src/test/kotlin/io/github/lopution/parfait/HapticPlannerTest.kt`
- **Code:** `lib/app/haptics/app_haptics.dart`, `android/app/src/main/kotlin/io/github/lopution/parfait/HapticPlanner.kt`

### FB-12 Controls own their haptic
- **Rule:** Selection controls are used through their wrappers
  (`SettingsControl`, `ReplicaSwitchTile`, `SettingsChoiceTile`,
  `SettingsMenuTile`, `FilterMenuButton`, `DesktopGalleryControls`,
  `AppChoiceChip`, `AppSlider`), which play the haptic for a user change only.
  A carrier with a touch long press sets `enableFeedback: false` and plays
  `longPress` itself; secondary mouse clicks opening context menus stay silent.
- **Why:** Raw controls were silent; Material's own long-press feedback
  doubled the app's, and mouse right-clicks do not warrant touch haptics.
- **Check:** `test/architecture/ui_conventions_test.dart` "selection controls live only in their haptic wrappers"
- **Code:** `lib/app/widgets/settings`, `lib/app/widgets/app_choice_chip.dart`, `lib/app/widgets/feed/desktop_gallery_controls.dart`

### FB-14 Clipboard writes go through copyToClipboard
- **Rule:** UI code copies with `copyToClipboard(context, text, message:)`:
  write, `success` haptic, then the prompt.
- **Why:** Copies without confirmation looked like nothing happened.
- **Check:** `test/architecture/ui_conventions_test.dart` "UI clipboard writes go through copyToClipboard"
- **Code:** `lib/app/clipboard.dart`

### FB-16 Desktop image clipboard copy/paste and file drop use file-path native channels on worker threads and deferAppSnackBar
- **Rule:** On desktop platforms (`isDesktopImageClipboardSupported` on Windows,
  macOS, and Linux), card and detail action sheets expose original-image copy
  via `copyIllustOriginalImageToClipboard`: read strings and prompt host before
  any `await` (`deferAppSnackBar`), resolve the cached original file path
  through `imageWorkerProvider`, invoke `MethodChannel('parfait/image_clipboard')`
  with `copyImageFile` (file path, never loading full multi-megabyte image
  bytes across the Dart codec or platform channel), run native image decoding
  / encoding on a background worker thread (skipping PNG re-compression for PNG
  inputs and guarding stale writes with a monotonic sequence number), emit
  `AppHaptics.success()` on success, and surface `imageCopyFailed` explicitly on
  failure; non-desktop platforms omit this action.
  `ImageClipboard.readImageToTempFile` (`readImageToFile`) writes pasted images
  directly to a temp staging file on a native worker thread (no main-thread
  blocking `gtk_clipboard_store` or sync WIC/NSImage transcode) to back
  `Ctrl/Cmd+V` and the desktop paste button on `ReverseImageSearchPage`,
  surfacing `reverseImagePasteEmpty` when no image is present.
  `DesktopFileDropTarget` listens to `EventChannel('parfait/file_drop/events')`
  only while its route `isCurrent`, paints a `FuncShape.panel` highlight overlay
  during drag hover, and forwards dropped files to `ReverseImageSearchPage` and
  `LocalNovelsPage`.
- **Why:** Passing full image bytes across the platform channel and transcoding
  on the native UI thread froze desktop runners on large artworks; file-path
  channels plus native worker threads keep UI frames responsive while capturing
  prompt hosts upfront so feedback outlives dismissed openers.
- **Check:** `test/illust_detail_actions_test.dart` "ImageClipboard channel and copy-image action copy original bytes with desktop-only gating and deferAppSnackBar"; `test/reverse_image_search_page_test.dart` "desktop Ctrl+V pastes clipboard image, reports empty clipboard, and handles file drop"; `test/local_novel_page_test.dart` "desktop file drop shows highlight, rejects non-TXT, and imports TXT"
- **Code:** `lib/core/platform/image_clipboard.dart`, `lib/core/platform/desktop_file_drop.dart`, `lib/core/reverse_image/desktop_image_input.dart`, `lib/app/widgets/desktop_file_drop_target.dart`, `lib/app/clipboard.dart`, `lib/app/widgets/card_actions/illust_card_actions.dart`, `lib/features/search/reverse_image_search_page.dart`, `lib/features/localnovel/local_novels_page.dart`, `windows/runner/flutter_window.cpp`, `macos/Runner/MainFlutterWindow.swift`, `linux/runner/my_application.cc`

## Late callbacks

### FB-15 A callback that outlives its widget stays inside its owner
- **Rule:** An async callback reads the stores, actions, prompt host and
  texts it needs before its first await (`deferAppSnackBar`,
  `deferErrorSnackBar`, `deferCommentSendError`). After the await it touches the widget only
  if `mounted`, pops a sheet only while its route `isCurrent`, and acts
  only while the account boundary it read (`BookmarkStore.boundaryToken`,
  `CommentDrafts.owner`) is still the same object. A save queued behind
  other account writes asks once more before writing
  (`upsertAccount(stillWanted:)`). Independent cleanups each get their
  own `try` and their own error. A sheet whose opener can go while it is
  open (a card under a refresh) runs its actions on the opener's
  Navigator once the opener is gone (`showCardActionSheet`,
  `showFollowActionsSheet`).
- **Why:** A login left during the token exchange or its queued save
  signed in anyway or touched the gone page; a batch cancel or cleanup
  ending after its page closed used a disposed context;
  a bookmark sheet closed mid-submit popped the page under it, since a
  closed sheet stays mounted while it animates out; a comment error was
  lost with the composer, and its draft landed in the next account; a
  failed account removal was lost with its page, and a failed watch-later
  save with its card. One failed cleanup skipped the next. A card action
  picked after a refresh had taken the card threw on the card's context
  and did nothing; a follow pick was dropped with its button.
- **Check:** `test/login_navigation_test.dart` "leaving during the token exchange drops its outcome", `test/download_tasks_page_test.dart` "a batch cancel ending after the page left is quiet", `test/bookmark_switch_button_test.dart` "a submit outlives its sheet but not its account", `test/comments_replies_test.dart` "a send ending after the detail composer left still lands", `test/account_settings_page_test.dart` "a removal that fails after its page closed is reported", `test/error_details_test.dart` "a settings write that fails after its page closed is reported", `test/card_action_test.dart` "a watch-later save that fails after its card is gone says so${underSheet ? ', gone under the open sheet' : ''}", `test/follow_switch_button_test.dart` "the sheet offers direct actions for each follow state", `test/watchlater_page_test.dart` "a removal that fails brings the works back and says so"
- **Code:** `lib/app/widgets/bookmark_switch_button.dart`, `lib/app/widgets/comment_composer.dart`, `lib/features/settings/pages/account_settings_page.dart`, `lib/app/widgets/settings/persist_settings.dart`, `lib/app/widgets/card_actions/illust_card_actions.dart`, `lib/app/widgets/card_actions/card_action_sheet.dart`, `lib/app/widgets/follow_switch_button.dart`, `lib/features/watchlater/watchlater_page.dart`

### FB-17 iOS Taptic Engine probing and frosted preview card context menu
- **Rule:** On iOS, `IosHapticsDriver` probes `parfait/haptics` (`capabilities`) for Taptic Engine hardware and maps semantic roles through `UINotificationFeedbackGenerator` (`success`, `warning`, `error`) and `UIImpactFeedbackGenerator`, while `hapticsDriverProvider` watches `hapticsCapabilityProvider` and downgrades unsupported devices (hardwareless iPads) to `NoHapticsDriver` at runtime. Touch long-press on `IllustCard` under `TargetPlatform.iOS` replaces the Material bottom sheet with `IosCardContextMenu` (frosted blur backdrop, spring-lifted card preview reusing `PixivImage.feedDecodeWidthOf`, `previewQualityProvider`, and the full `illustCardPreview` tuple while respecting mute blur, compact action menu with deduplicated `Semantics`), reflecting live action state updates.
- **Why:** Hardwareless iPads avoid no-op channel calls while iPhones get system notification waveforms, and frosted card preview keeps visual focus on the long-pressed artwork instead of pulling the thumb across a bottom modal sheet.
- **Check:** `test/app_haptics_test.dart` "notification waveforms map success, warning, and error" "capability distinguishes iPhone Taptic Engine vs hardwareless iPad" "play swallows platform errors on notification channel"
- **Code:** `lib/app/haptics/haptics_driver.dart`, `ios/Runner/AppDelegate.swift`, `lib/app/widgets/card_actions/card_action_sheet.dart`, `lib/app/widgets/card_actions/ios_card_context_menu.dart`
