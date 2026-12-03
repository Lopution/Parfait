---
prefix: THEME
applies_to:
  - lib/app/theme/**
  - lib/app/icons/**
  - lib/app/widgets/**
  - lib/app/app.dart
reviewed: 2026-11-28
---

# Theme, color and type

## Contents

- [Sources](#sources)
- [Color](#color)
- [Type and spacing](#type-and-spacing)
- [Chrome over artwork](#chrome-over-artwork)
- [Expression](#expression)

## Sources

### THEME-01 One theme, read from context
- **Rule:** `replicaTheme` builds the sole light and dark `ThemeData` (`NoSplash.splashFactory` with visible `onSurface` highlight/hover/focus layers; tinted pills place their fill on the outer `Material`, not inside `InkWell.child`). Feature code reads `Theme.of(context)` instead of building local palettes. `MaterialUiCompatibilityBridge` and `ForuiThemeHost` (`foruiThemeFrom`, localized for all four shipped locales with `FHapticFeedback.none()`) bridge `ColorScheme`, `FuncSemanticTokens`, `MotionScope`, and platform typography one-way without bundled fonts.
- **Why:** Local palettes broke dark mode and system colors; transparent `highlightColor` under `NoSplash` left controls without press feedback.
- **Check:** `test/replica_theme_test.dart` "foruiThemeFrom bridges colors, hairlines, haptics, and keeps platform font"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/theme/forui_theme_bridge.dart`, `lib/l10n/app_localizations_delegates.dart`, `lib/app/app.dart`

### THEME-02 No bundled font
- **Rule:** Never bundle CJK or Latin UI font assets. Android, iOS, and macOS leave `fontFamilyFallback` null to preserve the user's ROM / PingFang / SF Pro platform typography and engine fallback chain; Windows and Linux resolve a locale-aware system CJK fallback chain via `platformFontFamilyFallback` (overridable by the layout test harness). `replicaTheme` copies overridden text roles from `baseTextTheme` to retain platform family/metrics, and `foruiThemeFrom` never falls back to CSS `'system-ui'`.
- **Why:** Preserves mobile ROM fonts and APK size caps while preventing Windows `SimSun` fallback and Linux JP/bitmap CJK mismatches.
- **Check:** `test/architecture/l10n_and_errors_test.dart` "no bundled Montserrat: text uses the platform font"; `test/replica_theme_test.dart` "platformFontFamilyFallback resolves Windows and Linux locale chains without touching mobile or macOS"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/theme/forui_theme_bridge.dart`, `lib/app/app.dart`

## Color

### THEME-04 The accent comes from the color scheme
- **Rule:** Accent painting reads `colorScheme.primary` (text/icons/indicators) or `FuncSemanticTokens.brand` (fills, THEME-18); raw brand constants live only in `func_tokens.dart` and `replica_theme.dart`.
- **Why:** Direct constants bypassed "follow system colors".
- **Check:** `test/architecture/l10n_and_errors_test.dart` "the accent comes from the theme, not the brand constant"
- **Code:** `lib/app/theme/func_tokens.dart`

### THEME-05 System colors drive accent roles only; surfaces stay pure neutral
- **Rule:** When supplied, `systemColors` drives only accent roles (`primary*`, `brand`, `onBrand`, `inversePrimary`, `surfaceTint`), with runtime WCAG 4.5:1 lightness correction on text accents (`primary`, `inversePrimary`) against the neutral surface ladder. The pure neutral surface/container ladder (`OKLCH C = 0`), ink, `neutralHairline`, status colors, and bookmarked heart stay on Parfait's neutral tokens.
- **Why:** User decision: tinted canvases bias artwork color perception via simultaneous contrast and dilute brand accents; keeping 90% of the canvas pure neutral preserves color fidelity across Mika default and dynamic palettes.
- **Check:** `test/replica_theme_test.dart` "a system palette drives accent roles while keeping neutral surfaces"
- **Code:** `lib/app/theme/system_colors.dart`, `lib/app/theme/replica_theme.dart`, `lib/app/theme/func_semantic_tokens.dart`

### THEME-21 No system palette is a fallback, not an error
- **Rule:** `systemColorSchemesProvider` treats `MissingPluginException` as "no system palette" and returns null so startup keeps working on platforms without `dynamic_color` (e.g. iOS).
- **Why:** Uncaught channel exceptions left the app unthemed at startup.
- **Check:** `test/replica_theme_test.dart` "a platform without a dynamic colour plugin has no system colours"
- **Code:** `lib/app/theme/system_colors.dart`

### THEME-06 Text and accents keep 4.5:1 on every neutral surface tier
- **Rule:** The six pure-neutral container tiers (`FuncTokens.lightContainerLowest..Highest`, `darkContainerLowest..Highest`, and optional OLED `darkPureBlackBackground` / `darkPureBlackContainerLowest..Highest` via `AppSettings.pureBlackDarkMode`) stay monotonic and distinguishable; `onSurface`, `onSurfaceVariant`, and `primary` keep >= 4.5:1 on every tier in both themes (selected meta text uses `onPrimaryContainer` at 0.8 alpha). Selection and SnackBar text/actions keep >= 4.5:1, enabled OFF `FSwitch` thumbs use opaque `onSurfaceVariant` (`>= 4.5:1` on `surfaceContainerHighest`), and `ThemeSettingsPage` presents `Setting.themeMode` via three interactive live miniature gallery preview cards (`ThemeModePreviewPicker`) that reflect `pureBlackDarkMode`, `floatingBottomBar`, and `followSystemColors` (`replicaAccentFor`) in real time.
- **Why:** Neutralizing the ladder and tightening light `primary` to `#A83B68` eliminated the old 4.14:1 highest-tier shortfall and low-contrast OFF switch thumbs while letting OLED displays run true pure-black backgrounds and giving users immediate visual feedback on theme and glass choices.
- **Check:** `test/replica_theme_test.dart` "text stays >= 4.5:1 on every surface tier in both themes" "the accent reads at 4.5:1 on every surface tier in both themes" "pure black dark mode uses pitch black canvas with >= 4.5:1 contrast across tiers" "selection and the snackbar action read at 4.5:1 in both themes"; `test/settings_test.dart` "ThemeSettingsPage preview cards select theme mode and react to OLED and floating-bar toggles"
- **Code:** `lib/app/theme/func_tokens.dart`, `lib/app/theme/replica_theme.dart`, `lib/app/theme/forui_theme_bridge.dart`, `lib/app/widgets/entity_row.dart`, `lib/features/settings/pages/theme_settings_page.dart`, `lib/app/widgets/settings/theme_preview_cards.dart`

### THEME-07 Pink is for actions, selection and indicators
- **Rule:** `primary` marks actions, selection, and indicators only (`secondary*` are neutrals; group titles use `onSurfaceVariant`; Settings/Me entries use monochrome `AppIcons` with no color discs, SET-08; tag chips stay neutral except focus rings; structural borders/dividers/tracks use `neutralHairline`; disabled controls use M3 disabled alpha even when on). Bookmarked hearts stay `FuncTokens.bookmarked` (#FF4060); count badges use brand fill; irreversible confirms use `DangerFilledButton` (`error`/`onError`).
- **Why:** User decision: decorative accent and rainbow icons diluted action, selection, and danger semantics.
- **Check:** `test/replica_theme_test.dart` "a disabled switch that is on takes no accent" "text on the error fill reads at 4.5:1 in both themes"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/widgets/settings/settings_tile.dart`, `lib/app/widgets/tag_chips.dart`, `lib/app/widgets/danger_filled_button.dart`, `lib/app/widgets/settings/settings_choice_tile.dart`

### THEME-18 The accent is two colors: text and fill, plus canvas top bars
- **Rule:** Default palette splits `colorScheme.primary` (#A83B68 light / #EBA6C6 dark) for text/icons/outlines from `FuncSemanticTokens.brand` (#E077A6 under white `onBrand`) for fills (`FilledButton`, follow, solid `ReplicaButton`), with tonal selection containers. `AppTopBar` uses `FuncSemanticTokens.canvas` across all five platforms, revealing `topBarShadow` + 1dp `neutralHairline` in `ScrollEdgeShadow` on scroll (while `FuncBottomNav` draws a continuous 1dp top `neutralHairline`). `TextButtonThemeData` and `AppTopBar` leading/actions `IconButtonTheme` keep disabled alpha at 0.48 (>= 0.45); `ProgressIndicatorThemeData` uses `primary` / `neutralHairline` / `StrokeCap.round`.
- **Why:** Brand pink measured 2.9:1 as light-mode text; unified neutral canvas headers and hairlines align all five platforms cleanly.
- **Check:** `test/replica_theme_test.dart` "fills are the brand pink under white; selection stays tonal" "header tokens use clean canvas and keep >= 4.5:1 contrast"; `test/shared_widgets_test.dart` "AppTopBar keeps disabled IconButton and TextButton foreground alpha >= 0.45"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/theme/func_tokens.dart`, `lib/app/theme/func_semantic_tokens.dart`, `lib/app/widgets/app_top_bar.dart`, `lib/app/widgets/func_bottom_nav.dart`

## Type and spacing

### THEME-12 Spacing and radii use tokens
- **Rule:** Outside `lib/app/theme/**`, `EdgeInsets`, `Radius.circular`, and `SizedBox` gaps use `FuncSpacing` and `FuncShape` (`badge` 6, `control` 10, `card` 12, `panel` 16, `dialog` 18, `sheet` top-22, `sheetFloating` 26, `pill` 999); core themed surfaces (`cardTheme`, `dialogTheme`, `bottomSheetTheme`, `popupMenuTheme`, `snackBarTheme`, `chipTheme`, `SettingsCard`, `MeAccountHeader`, `DetailAuthorCard`) use `RoundedSuperellipseBorder` for continuous corners; exceptions require a justified file allowlist entry. The CJK-friendly text ramp orders `headlineSmall` (22 w700) above `titleLarge` (20 w600) and separates `bodyLarge` (15 w500), `bodyMedium` (14 w400), `titleSmall` (14 w600), and `labelLarge` (13.5 w500), while `chipTheme` aligns `AppChoiceChip` / `FilterChip` / `ChoiceChip` to `FuncShape.control` with `neutralHairline` resting borders and `brandTintStroke` selected borders.
- **Why:** Stopped per-page spacing and radius drift.
- **Check:** `test/architecture/ui_conventions_test.dart` "spacing and radius literals use FuncSpacing/FuncShape"
- **Code:** `lib/app/theme/func_semantic_tokens.dart`, `lib/app/theme/func_tokens.dart`

## Chrome over artwork

### THEME-16 Icons are unified outlined vector glyphs; filled marks selection or state
- **Rule:** All UI icons come from `AppIcons` (`assets/icon.ttf`, built by `tool/build_icons.py`) or `UiIcons` (`FLucideIcons` bridge with RTL mirroring, horizontal `UiIcons.more`, and `UiIcons.dropdown`); no raw `FLucideIcons.*` or Material icon classes appear outside `lib/app/icons/` (`BackButtonIcon` remains platform-supplied). Outlined glyphs denote actions/unselected states; `*Filled` twins mark selected destinations or active states (bookmark, watch-later, mute, download status). One glyph, one meaning (`watchLater`, `heart`, `series`, `watchlistAdd`/`watchlistAdded`, `motion`/`playCircle`, `accountManage`; unmuting is text-only).
- **Why:** Unified optical stroke weight and consistent semantic iconography across all five platforms.
- **Check:** `test/architecture/ui_conventions_test.dart` "a filled icon with an outlined twin marks a state", `test/icon_font_test.dart` "pubspec registers the iconFont family pointing at assets/icon.ttf"
- **Code:** `lib/app/icons/app_icons.dart`, `lib/app/icons/ui_icons.dart`, `tool/build_icons.py`, `lib/app/widgets/card_actions/illust_card_actions.dart`, `lib/app/widgets/watchlist_toggle.dart`

### THEME-17 Every icon button names its action
- **Rule:** Every `IconButton` sets a localized `tooltip` (also serving as its screen-reader label); buttons self-labelled via `Semantics` (like the bookmark heart) are pinned in the scan.
- **Why:** Prevents unlabelled "button" announcements and guesswork.
- **Check:** `test/architecture/ui_conventions_test.dart` "every icon button has a tooltip"
- **Code:** `lib/app/widgets/bookmark_switch_button.dart`

## Expression

### THEME-19 Ambient light is the subject's tone, around it
- **Rule:** `AmbientWash` blurs a small decode once (`BlurredImage`) and applies `AmbientTone` (page lightness + share of image hue) in the page's own paint pass with page-color gradient fades (no per-frame filter/mask over scrolling or swiping content; only the static welcome glow uses a widget blur). Used on the detail short-image band (rising via `MotionTokens.ambientRise` after Hero landing), wide detail stage, cover-less profile header (from avatar), and first-run `ScrollableFormShell.brandGlow`.
- **Why:** User decision: warm subject-matched framing without muddy tints or Impeller offscreen-layer frame drops during swipes.
- **Check:** `test/replica_theme_test.dart` "ambient light keeps the page lightness and a share of the colour"
- **Code:** `lib/app/widgets/ambient_wash.dart`, `lib/features/illust/detail/widgets/page_image.dart`, `lib/features/illust/detail/illust_detail_page.dart`, `lib/features/profile/profile_header_delegate.dart`, `lib/app/widgets/scrollable_form_shell.dart`

### THEME-20 A shadow marks a layer, or content under a bar; hairlines stay neutral
- **Rule:** Shadows come only from `FuncSemanticTokens` (`barShadow`/`topBarShadow` over scrolling content, `layerLift` on floating capsules, `cardLift` on standalone author cards) or elevation 6 (`colorScheme.shadow`, neutral black) + 1dp `neutralHairline` on menus, dialogs (`AppAlertDialog`), linear bars (`AppProgressBar`), dividers (`dividerTheme`), outlined buttons (`outlinedButtonTheme`), sheets, popovers, and prompts; dialogs, bottom sheets, and popup menus share `surfaceContainerLowest` in light mode and `surfaceContainerHigh` in dark mode (`bottomSheetTheme.dragHandleColor` keeps 0.4 alpha; `listTileTheme` keeps symmetric `FuncSpacing.lg` horizontal padding). Artwork thumbnails (`IllustHeroCardFrame`), novel covers (`NovelEntry`), and series covers take no shadow and no resting border in either theme (keeping desktop hover/focus rings in `IllustCard`).
- **Why:** User decision: neutral structural borders avoid pink-washing chrome and prevent opaque dark `#5A5A5E` lines, while borderless rounded thumbnails keep artwork edges clean without grey framing artifacts.
- **Check:** `test/replica_theme_test.dart` "overlays and progress indicators share neutralHairline across themes"
- **Code:** `lib/app/theme/func_tokens.dart`, `lib/app/theme/func_semantic_tokens.dart`, `lib/app/theme/replica_theme.dart`, `lib/app/theme/forui_theme_bridge.dart`, `lib/app/motion/hero_transition.dart`, `lib/app/widgets/novel_entry.dart`, `lib/app/widgets/app_dialog.dart`, `lib/app/widgets/app_progress_bar.dart`, `lib/app/motion/app_overlays.dart`, `lib/app/widgets/app_spinner.dart`, `lib/features/illust/detail/widgets/detail_action_bar.dart`
