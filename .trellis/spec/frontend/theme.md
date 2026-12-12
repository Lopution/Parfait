---
prefix: THEME
applies_to:
  - lib/app/theme/**
  - lib/app/icons/**
  - lib/app/widgets/**
  - lib/app/app.dart
reviewed: 2026-12-04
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
- **Rule:** `ParfaitTheme` (`ParfaitThemeScope` + `SurfaceScope` + `GlassScope`) and its minimal Material host bridge (`replicaTheme` / `material_host_adapter.dart`, `NoSplash.splashFactory` with neutered component themes) provide the sole light and dark themes. All UI primitives, chrome, controls, overlays, and GPU glass (`LiquidGlassSurface`, strictly opt-in: default `GlassMaterialMode.none`, `reduceMotion`, and `LiquidGlassSuppressionScope` emit `0` `BackdropFilterLayer`, while explicit `standard`/`ultra` modes emit `<= 3` `BackdropGroup`-batched bounded layers at rest that pause during active motion with zero per-frame `toImageSync` and zero `ShaderMaskLayer`) live under `lib/app/ui/` with zero `package:forui`, zero `package:smooth_sheets`, zero `uses-material-design`, and zero `MaterialIcons-Regular.otf`. `package:material_ui` imports in `lib/` are permanently locked to exactly 5 terminal host/input files (`lib/app/app.dart`, `lib/app/ui/theme/material_host_adapter.dart`, `lib/app/ui/controls/parfait_text_field.dart`, `lib/app/ui/controls/parfait_selection_area.dart`, `lib/l10n/app_localizations_delegates.dart`; `0` in `lib/features/`, `0` in `lib/core/`).
- **Why:** Local palettes broke dark mode and system colors; unifying surfaces, tokens, and controls under `lib/app/ui/` and locking the 5-file Material boundary removes Material/forui drift and prevents accidental Material widget regressions.
- **Check:** `test/replica_theme_test.dart` "replicaTheme preserves neutral hairlines and platform typography without bundled fonts", `test/architecture/ui_conventions_test.dart` "package:forui is completely removed from lib/, test/, and pubspec" "material_ui imports stay strictly inside the shrinking ratchet" "uses-material-design is removed from pubspec.yaml" "retired Material widgets stay banned outside lib/app/ui/"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/ui/theme/material_host_adapter.dart`, `lib/l10n/app_localizations_delegates.dart`, `lib/app/app.dart`, `lib/app/ui/primitives/parfait_surface.dart`, `lib/app/ui/theme/parfait_theme_data.dart`, `lib/app/ui/theme/surface_scope.dart`, `lib/app/ui/glass/liquid_glass_surface.dart`

### THEME-02 No bundled font
- **Rule:** Never bundle CJK or Latin UI font assets. Android, iOS, and macOS leave `fontFamilyFallback` null to preserve the user's ROM / PingFang / SF Pro platform typography and engine fallback chain; Windows and Linux resolve a locale-aware system CJK fallback chain via `platformFontFamilyFallback` (overridable by the layout test harness). `replicaTheme` copies overridden text roles from `baseTextTheme` to retain platform family/metrics.
- **Why:** Preserves mobile ROM fonts and APK size caps while preventing Windows `SimSun` fallback and Linux JP/bitmap CJK mismatches.
- **Check:** `test/architecture/l10n_and_errors_test.dart` "no bundled Montserrat: text uses the platform font"; `test/replica_theme_test.dart` "platformFontFamilyFallback resolves Windows and Linux locale chains without touching mobile or macOS"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/app.dart`

## Color

### THEME-04 The accent comes from the color scheme
- **Rule:** Accent painting reads `ParfaitColorTokens` (`accentText` / `accentGraphic` / `accentFill`, THEME-18) or `colorScheme.primary` inside Material host adapters; raw brand seed constants live only in `parfait_palette.dart` (consumed by `ParfaitColorEngine`, `material_host_adapter.dart`, and `theme_settings_page.dart`).
- **Why:** Direct constants bypassed "follow system colors".
- **Check:** `test/architecture/l10n_and_errors_test.dart` "the accent comes from the theme, not the brand constant"
- **Code:** `lib/app/ui/tokens/parfait_palette.dart`, `lib/app/ui/tokens/parfait_color_engine.dart`

### THEME-05 System colors drive accent roles only; surfaces stay pure neutral
- **Rule:** When supplied, `systemColors` drives only accent roles (`primary*`, `brand`, `onBrand`, `inversePrimary`, `surfaceTint`), with runtime WCAG 4.5:1 lightness correction on text accents (`primary`, `inversePrimary`) against the neutral surface ladder. The pure neutral surface/container ladder (`OKLCH C = 0`), ink, `neutralHairline`, status colors, and bookmarked heart stay on Parfait's neutral tokens.
- **Why:** User decision: tinted canvases bias artwork color perception via simultaneous contrast and dilute brand accents; keeping 90% of the canvas pure neutral preserves color fidelity across Mika default and dynamic palettes.
- **Check:** `test/replica_theme_test.dart` "a system palette drives accent roles while keeping neutral surfaces"
- **Code:** `lib/app/theme/system_colors.dart`, `lib/app/theme/replica_theme.dart`, `lib/app/ui/tokens/parfait_color_engine.dart`

### THEME-21 No system palette is a fallback, not an error
- **Rule:** `systemColorSchemesProvider` treats `MissingPluginException` as "no system palette" and returns null so startup keeps working on platforms without `dynamic_color` (e.g. iOS).
- **Why:** Uncaught channel exceptions left the app unthemed at startup.
- **Check:** `test/replica_theme_test.dart` "a platform without a dynamic colour plugin has no system colours"
- **Code:** `lib/app/theme/system_colors.dart`

### THEME-06 Text and accents keep 4.5:1 on every neutral surface tier
- **Rule:** `ParfaitColorEngine` resolves curated `AccentPalette` presets (`sakura` default, `azure`, `amber`, `emerald`, `iris`, `monochrome`, `custom`, plus Android `followSystemColors`) and 4 `ThemeColorStyle` modes (`vivid` pure achromatic neutral surfaces by default, `tinted` strictly capped at quantized sRGB `HCT C <= 8`, `soft`, `monochrome`) across monotonic surface tiers (including optional OLED pure-black dark mode and dark modal `+1` elevation via `SurfaceScope`). Solver-enforced margins keep text/fill `>= 4.6:1` and graphic `>= 3.1:1` on every surface tier (`>= 4.5:1` WCAG AA), `ParfaitSwitch` keeps high-contrast off/on thumbs in both themes, and `ThemeSettingsPage` pairs a live interactive 9:17 `ThemeStudioPhonePreview` (`Gallery / Settings` miniature tabs) and `ThemeCustomColorSheet` (`Grid / Spectrum / HSV` + `#HEX` + Light/Dark contrast preview, committing only on confirm) with instant live updates across mode, OLED, floating-bar, glass, palette, and color-style controls.
- **Why:** Neutralizing the ladder and solver-clamping palette tokens eliminated contrast shortfalls across all palettes and dark modals while letting OLED displays run true pure-black backgrounds with immediate visual feedback.
- **Check:** `test/replica_theme_test.dart` "text stays >= 4.5:1 on every surface tier in both themes" "the accent reads at 4.5:1 on every surface tier in both themes" "pure black dark mode uses pitch black canvas with >= 4.5:1 contrast across tiers" "selection and the snackbar action read at 4.5:1 in both themes"; `test/parfait_ui_foundation_test.dart` "ParfaitColorEngine enforces WCAG AA & tinted chroma cap across full matrix"; `test/settings_test.dart` "ThemeSettingsPage preview cards select theme mode and react to OLED and floating-bar toggles" "Theme Studio live preview switches tabs and custom color sheet commits only on confirm"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/ui/tokens/parfait_palette.dart`, `lib/app/ui/tokens/parfait_color_engine.dart`, `lib/app/ui/controls/parfait_switch.dart`, `lib/app/widgets/entity_row.dart`, `lib/features/settings/pages/theme_settings_page.dart`, `lib/app/widgets/settings/theme_preview_cards.dart`, `lib/app/widgets/settings/theme_studio_preview.dart`, `lib/app/widgets/settings/theme_custom_color_sheet.dart`

### THEME-07 Pink is for actions, selection and indicators
- **Rule:** `primary` marks actions, selection, and indicators only (`secondary*` are neutrals; group titles use `onSurfaceVariant`; Settings/Me entries use monochrome `AppIcons` with no color discs, SET-08; tag chips stay neutral except focus rings; structural borders/dividers/tracks use `neutralHairline`; disabled controls use M3 disabled alpha even when on). Bookmarked hearts stay `ParfaitColorTokens.bookmarked` (#FF4060); count badges use brand fill; irreversible confirms use `ParfaitButton.danger` (`danger`/`onDanger`).
- **Why:** User decision: decorative accent and rainbow icons diluted action, selection, and danger semantics.
- **Check:** `test/replica_theme_test.dart` "a disabled switch that is on takes no accent" "text on the error fill reads at 4.5:1 in both themes"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/widgets/settings/settings_tile.dart`, `lib/app/widgets/tag_chips.dart`, `lib/app/ui/controls/parfait_button.dart`, `lib/app/widgets/settings/settings_choice_tile.dart`

### THEME-18 The accent is two colors: text and fill, plus canvas top bars
- **Rule:** Default palette splits `ParfaitColorTokens.accentText` (#A83B68 light / #EBA6C6 dark) for text/icons/outlines from `ParfaitColorTokens.accentFill` (#E077A6 under white `onAccent`) for fills (`ParfaitButton.primary`, follow), with tonal selection containers. `AppTopBar` uses `colors.surfaces.pageGallery` across all five platforms, revealing `ParfaitElevation.scrollEdgeDark`/`groupLight` + 1dp `neutralHairline` in `ScrollEdgeShadow` on scroll (while `FuncBottomNav` draws a continuous 1dp top `neutralHairline`). Disabled `ParfaitButton.quiet` and `ParfaitButton.iconCircle` keep foreground alpha at 0.48 (>= 0.45); `ParfaitProgressBar` uses `accentGraphic` / `neutralHairline` / rounded caps.
- **Why:** Brand pink measured 2.9:1 as light-mode text; unified neutral canvas headers and hairlines align all five platforms cleanly.
- **Check:** `test/replica_theme_test.dart` "fills are the brand pink under white; selection stays tonal" "header tokens use clean canvas and keep >= 4.5:1 contrast"; `test/shared_widgets_test.dart` "AppTopBar keeps disabled ParfaitButton quiet and iconCircle foreground alpha >= 0.45"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/ui/tokens/parfait_color_engine.dart`, `lib/app/ui/controls/parfait_button.dart`, `lib/app/widgets/app_top_bar.dart`, `lib/app/widgets/func_bottom_nav.dart`

## Type and spacing

### THEME-12 Spacing and radii use tokens
- **Rule:** Outside `lib/app/theme/**` and `lib/app/ui/**`, `EdgeInsets`, `Radius.circular`, and `SizedBox` gaps use `ParfaitSpacing` and `ParfaitShape` (`coverCompact` 4, `badge`/`cover` 6, `artwork`/`chip` 12, `control` 14, `card` 16, `menu` 22, `group` 24, `sheetDocked` top-28, `dialog` 32, `sheetFloating` 34, `pill` 999); core themed surfaces (`ParfaitSurface`, `ParfaitDialog`, `ParfaitSheet`, `ParfaitMenu`, `AppChoiceChip`, `SettingsCard`, `MeAccountHeader`, `DetailAuthorCard`) use hardware `ClipRSuperellipse` / `RoundedSuperellipseBorder` for continuous corners; exceptions require a justified file allowlist entry. The CJK-friendly text ramp (`ParfaitTypography`) orders `displayLarge` (22 w700) above `titleLarge` (20 w600) and separates `bodyLarge` (15 w500), `bodyMedium` (14 w400), `titleSmall` (14 w600), and `labelLarge` (13.5 w500), while `ParfaitChip` / `AppChoiceChip` align to `ParfaitShape.chip` with `neutralHairline` resting borders and `brandTintStroke` selected borders.
- **Why:** Stopped per-page spacing and radius drift.
- **Check:** `test/architecture/ui_conventions_test.dart` "spacing and radius literals use ParfaitSpacing/ParfaitShape" "superellipse clipping uses ClipRSuperellipse, not ShapeBorderClipper"
- **Code:** `lib/app/ui/tokens/parfait_spacing.dart`, `lib/app/ui/tokens/parfait_shape.dart`, `lib/app/ui/tokens/parfait_typography.dart`

## Chrome over artwork

### THEME-16 Icons are unified outlined vector glyphs; filled marks selection or state
- **Rule:** All UI icons come from `AppIcons` or `UiIcons` (both compiled into `assets/icon.ttf` by `tool/build_icons.py` with RTL mirroring, horizontal `UiIcons.more`, `UiIcons.dropdown`, and platform back glyphs via `ParfaitBackButton`); no raw `FLucideIcons.*`, Material `Icons.*`, or `MaterialIcons-Regular.otf` appear anywhere in the app. Outlined glyphs denote actions/unselected states; `*Filled` twins mark selected destinations or active states (bookmark, watch-later, mute, download status). One glyph, one meaning (`watchLater`, `heart`, `series`, `watchlistAdd`/`watchlistAdded`, `motion`/`playCircle`, `accountManage`; unmuting is text-only).
- **Why:** Unified optical stroke weight and consistent semantic iconography across all five platforms.
- **Check:** `test/architecture/ui_conventions_test.dart` "a filled icon with an outlined twin marks a state", `test/icon_font_test.dart` "pubspec registers the iconFont family pointing at assets/icon.ttf"
- **Code:** `lib/app/icons/app_icons.dart`, `lib/app/icons/ui_icons.dart`, `tool/build_icons.py`, `lib/app/widgets/card_actions/illust_card_actions.dart`, `lib/app/widgets/watchlist_toggle.dart`

### THEME-17 Every icon button names its action
- **Rule:** Every `IconButton` and `ParfaitButton.iconCircle` sets a non-empty localized `tooltip` (also serving as its screen-reader label); buttons self-labelled via `Semantics` (like the bookmark heart) are pinned in the scan.
- **Why:** Prevents unlabelled "button" announcements and guesswork.
- **Check:** `test/architecture/ui_conventions_test.dart` "every icon button has a tooltip" "ParfaitButton.iconCircle calls supply a non-empty tooltip"
- **Code:** `lib/app/widgets/bookmark_switch_button.dart`, `lib/app/ui/controls/parfait_button.dart`

## Expression

### THEME-19 Ambient light is the subject's tone, around it
- **Rule:** `AmbientWash` blurs a small decode once (`BlurredImage`) and applies `AmbientTone` (page lightness + share of image hue) in the page's own paint pass with page-color gradient fades (no per-frame filter/mask over scrolling or swiping content; only the static welcome glow uses a widget blur). Used on the detail short-image band (rising via `MotionTokens.ambientRise` after Hero landing), wide detail stage, cover-less profile header (from avatar), and first-run `ScrollableFormShell.brandGlow`.
- **Why:** User decision: warm subject-matched framing without muddy tints or Impeller offscreen-layer frame drops during swipes.
- **Check:** `test/replica_theme_test.dart` "ambient light keeps the page lightness and a share of the colour"
- **Code:** `lib/app/widgets/ambient_wash.dart`, `lib/features/illust/detail/widgets/page_image.dart`, `lib/features/illust/detail/illust_detail_page.dart`, `lib/features/profile/profile_header_delegate.dart`, `lib/app/widgets/scrollable_form_shell.dart`

### THEME-20 A shadow marks a layer, or content under a bar; hairlines stay neutral
- **Rule:** Shadows come only from `ParfaitElevation` (`scrollEdgeDark`/`groupLight` under scrolling headers, `floatingLight`/`floatingDark` on overlays, `*BarShadow` on bottom composer bars, `*LayerLift` on floating drag tiles) + 1dp `neutralHairline` on menus (`ParfaitMenu`), dialogs (`ParfaitDialog`), linear bars (`ParfaitProgressBar`), dividers (`ParfaitDivider`), sheets (`ParfaitSheet`), popovers, and prompts; floating overlays read `SurfaceLevel.floating` (with dark `+1` modal elevation via `SurfaceScope(elevated: true)`), while desktop sidebars use `ParfaitDesktopSidebarSurface` (`DesktopTranslucencyPolicy`). Artwork thumbnails (`IllustHeroCardFrame`), novel covers (`NovelEntry`), and series covers take no shadow and no resting border in either theme (keeping desktop hover/focus rings in `IllustCard`).
- **Why:** User decision: neutral structural borders avoid pink-washing chrome and prevent opaque dark `#5A5A5E` lines, while borderless rounded thumbnails keep artwork edges clean without grey framing artifacts.
- **Check:** `test/replica_theme_test.dart` "ParfaitThemeData surfaces and hairlines stay calibrated across themes"
- **Code:** `lib/app/ui/tokens/parfait_elevation.dart`, `lib/app/ui/tokens/parfait_color_engine.dart`, `lib/app/theme/replica_theme.dart`, `lib/app/motion/hero_transition.dart`, `lib/app/widgets/novel_entry.dart`, `lib/app/ui/overlays/parfait_dialog.dart`, `lib/app/ui/controls/parfait_progress.dart`, `lib/app/motion/app_overlays.dart`, `lib/app/ui/controls/parfait_spinner.dart`, `lib/features/illust/detail/widgets/detail_action_bar.dart`
