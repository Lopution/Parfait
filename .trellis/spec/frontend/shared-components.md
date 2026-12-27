---
prefix: UI
applies_to:
  - lib/app/ui/**
  - lib/app/widgets/**
  - lib/features/**
reviewed: 2026-12-13
---

# Shared Component Single-Entry Index

### UI-01 Reuse the single canonical UI entry point; never add pass-through shims
- **Rule:** Before adding a control, container, overlay, feed block, or settings row, import its canonical entry below. Generic primitives and tokens live in `lib/app/ui/ui.dart` (`Parfait*`); stateful app widgets live in `lib/app/widgets/`. Do not add pass-through wrapper widgets (`App*` / `Replica*`) that only forward constructor args to `Parfait*`, and do not duplicate feature-local copies of shared rows, chips, dialogs, images, or skeletons.
- **Why:** Thin pass-through shims and feature-local copies drift in tokens, focus/accessibility, and motion timing while inflating `lib/` without adding behavior.
- **Check:** manual (enforced during code review alongside `tool/code_budget.py` domain and clone ratchets)
- **Code:** `lib/app/ui/ui.dart`, `lib/app/widgets`

| Category | Canonical entry | Notes |
|---|---|---|
| Tokens & theme | `lib/app/ui/ui.dart` | Read `ParfaitTheme.of(context)` / `colorsOf` / `typographyOf`, `SurfaceScope`, `GlassScope` (all `InheritedTheme`s), and Scheme A `ParfaitSpacing` / `ParfaitShape` / `ParfaitElevation` / `ParfaitColorTokens`; zero `Func*` tokens, zero `Theme.of(context)` outside root hosts, zero `material_host_adapter.dart` imports in `lib/features/**`. |
| Primitives & surfaces | `lib/app/ui/ui.dart` | `ParfaitSurface`, `ParfaitTappable` (`scaleOnPress: false` by default for steady rows/cards, opt-in `true` for pills/controls, foreground `ShapeDecoration` hover/press/focus overlay, lazy ticker, `minHitSize` 48dp hit box), `ParfaitDivider`, `ParfaitScrollbar`, `ParfaitTooltip` (`RawTooltip`), `ParfaitStatusBadge`, `LiquidGlassSurface` / `LiquidGlass` / `LiquidGlassHost` / `LiquidGlassFade` / `LiquidGlassVeil` / `ElasticPress` / `LensGlass` (opt-in `none` default / FlClash `standard` single-slot optical refraction shader via root `AppChrome` `LiquidGlassHost` with isolated fallback; zero `BackdropFilterLayer`; live during scroll and Hero Push/Pop via `LiftableBar.floatingBuilder`). |
| Generic controls | `lib/app/ui/ui.dart` | `ParfaitButton` (`primary`, `tonal`, `quiet`, `danger`, `pill`, `iconCircle` with mandatory tooltip and `floating: true` glass pills over artwork), `ParfaitSwitch`, `ParfaitSlider`, `ParfaitProgressBar`, `ParfaitSpinner`, `ParfaitAccordion`, `ParfaitChip`, `ParfaitSegmented`, `ParfaitTextField`, `ParfaitBadge`, `ParfaitFilterButton`, `ParfaitCalendar`, `ParfaitSelectionArea`. |
| Chrome & scaffolds | `lib/app/ui/ui.dart`, `lib/app/widgets/replica_scaffold.dart`, `lib/app/widgets/app_top_bar.dart`, `lib/app/widgets/parfait_large_title_header.dart`, `lib/app/widgets/selection_app_bar.dart`, `lib/app/widgets/page_header.dart`, `lib/app/widgets/series_page_scaffold.dart`, `lib/app/widgets/tab_swipe_switcher.dart`, `lib/app/widgets/local_selection_mixin.dart` | Use `ParfaitTabBar` / `ParfaitPageSearchBar` / `ParfaitTopFadeScrim` / `ParfaitEdgeFadeOverlay` from `ui.dart`; use `ReplicaScaffold`, `AppTopBar` (`scrollableLargeTitle: true` + `ParfaitLargeTitleHeader` for pushed large-title pages), `SeriesPageScaffold`, `ManagedTabsMixin`, and `LocalSelectionMixin` for app-wired headers, tabs, series pages, and local multi-select pages. |
| Overlays & feedback | `lib/app/motion/app_overlays.dart`, `lib/app/widgets/confirm_dialog.dart`, `lib/app/ui/ui.dart`, `lib/app/widgets/app_snack_bar.dart`, `lib/app/widgets/undo_snack_bar.dart`, `lib/app/widgets/prompt_host.dart` | Open modals/sheets via `app_overlays.dart` (`showAppConfirmDialog` for standard cancel/confirm alerts) with `ParfaitDialog` / `ParfaitSheet` / `showParfaitMenu` / `ParfaitMenuAnchor` / `ParfaitBannerCard` / `ParfaitInlineBanner`; use `showAppSnackBar` / `deferAppSnackBar` / `showUndoSnackBar` / `deferUndoSnackBar` for toasts. |
| App-wired controls | `lib/app/widgets/app_menu_button.dart`, `lib/app/widgets/filter_menu_button.dart`, `lib/app/widgets/app_choice_chip.dart`, `lib/app/widgets/app_date_picker.dart` | Only controls carrying localization, adaptive popover behavior, or domain styling beyond `Parfait*`. |
| Images & media | `lib/app/widgets/pixiv_image_surface.dart`, `lib/app/widgets/image_load_progress.dart` | Single image loading, caching, and decode-cap surface for Pixiv artwork and thumbnails. |
| Feeds & cards | `lib/app/widgets/feed/paged_feed_view.dart`, `lib/app/widgets/feed/feed_grid.dart`, `lib/app/widgets/feed/feed_states.dart`, `lib/app/widgets/feed/illust_card.dart`, `lib/app/widgets/feed/feed_selection.dart`, `lib/app/widgets/feed/desktop_inspectable_gallery.dart` | `PagedFeedView` / `PagedFeedScrollHost` lifecycle, masonry grid, empty/error states, artwork cards, multi-select, and desktop split inspector. |
| Entities & actions | `lib/app/widgets/entity_row.dart`, `lib/app/widgets/bookmark_switch_button.dart`, `lib/app/widgets/follow_switch_button.dart`, `lib/app/widgets/tag_chips.dart`, `lib/app/widgets/author_row.dart`, `lib/app/widgets/novel_entry.dart` | Shared user/work rows, optimistic bookmark/follow buttons, and tag chips. |
| Settings & forms | `lib/app/widgets/settings/settings_group.dart`, `lib/app/widgets/settings/settings_tile.dart`, `lib/app/widgets/settings/settings_control.dart`, `lib/app/widgets/scrollable_form_shell.dart` | Grouped settings sections, switches/menus/choices, and narrow centered form layouts. |
| Skeletons & errors | `lib/app/widgets/skeleton/func_skeleton.dart`, `lib/app/widgets/skeleton/list_skeletons.dart`, `lib/features/ranking/ranking_podium_skeleton.dart`, `lib/app/widgets/errors/error_details.dart` | Shared shimmer skeletons (predictable lists & top-3 ranking podium) and expandable error diagnostic panels. |
