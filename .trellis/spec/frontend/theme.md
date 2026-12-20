---
prefix: THEME
applies_to:
  - lib/app/theme/**
  - lib/app/icons/**
  - lib/app/widgets/**
  - lib/app/app.dart
reviewed: 2026-12-13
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
- **Rule:** `ParfaitTheme` (`InheritedModel` + `InheritedTheme`), `SurfaceScope` (`InheritedTheme`), `GlassScope` (`InheritedTheme`), and `ParfaitThemeScope` provide the sole light/dark themes, bridged only at the root via `replicaTheme` (`material_host_adapter.dart`, `NoSplash.splashFactory`). Overlay/popup routes under `lib/app/` preserve inherited themes via `InheritedTheme.capture(...)`. All primitives, chrome, controls, overlays, and opt-in GPU glass (`LiquidGlassSurface`: default `GlassMaterialMode.none`, covered route, or `LiquidGlassSuppressionScope` emit `0` `BackdropFilterLayer`; `reduceMotion` downgrades to static `standard` frost; route push/pop holds fresh GPU backdrop allocation via `RouteAnimationScope` without affecting live scrolling; `standard` blurs at `sigma = 12` with shared `BackdropKey`, `ultra` runs a single-pass `ImageFilter.shader` (`shaders/liquid_glass.frag`) with dual-ring frosted blur, local-luminance adaptive contrast, thick-rim superellipse refraction, chromatic dispersion, catchlights, outer hairline, and touch glow; `<= 3` layers, analytical RRect shadows) live in `lib/app/ui/` with zero `forui`, `smooth_sheets`, `uses-material-design`, `Func*`, or `DangerFilledButton`. `package:material_ui` stays locked to 5 host/input files (`Theme.of` locked to `app.dart` + `material_host_adapter.dart`; `0` in `lib/features/`/`lib/core/`).
- **Why:** Unifying surfaces, tokens, and controls under `lib/app/ui/` with `InheritedTheme` propagation and hard static ratchets prevents Material/token drift and overlay theme loss.
- **Check:** `test/replica_theme_test.dart` "replicaTheme preserves neutral hairlines and platform typography without bundled fonts"; `test/parfait_ui_foundation_test.dart` "LiquidGlassSurface honors none/standard/ultra tiers, LayerCensus budgets, reduceMotion, suppression, and compiles shader"; `test/architecture/ui_conventions_test.dart` "package:forui is completely removed from lib/, test/, and pubspec" "material_ui imports stay strictly inside the shrinking ratchet" "uses-material-design is removed from pubspec.yaml" "retired Material widgets stay banned outside terminal UI allowlist" "retired tokens, host boundaries, and overlay theme capture hold"
- **Code:** `lib/app/ui/theme/parfait_theme_data.dart`, `lib/app/ui/theme/surface_scope.dart`, `lib/app/ui/theme/glass_scope.dart`, `lib/app/ui/theme/material_host_adapter.dart`, `lib/l10n/app_localizations_delegates.dart`, `lib/app/app.dart`, `lib/app/ui/primitives/parfait_surface.dart`, `lib/app/ui/glass/liquid_glass_surface.dart`, `shaders/liquid_glass.frag`

### THEME-02 No bundled font
- **Rule:** Never bundle CJK or Latin UI font assets. Android, iOS, and macOS leave `fontFamilyFallback` null to preserve ROM / PingFang / SF Pro typography and engine fallback; Windows and Linux resolve a locale-aware system CJK fallback chain via `platformFontFamilyFallback` in `ParfaitTypography.resolve` (overridable by the layout test harness), and `replicaTheme` (`material_host_adapter.dart`) preserves platform family/metrics on Material text-input hosts.
- **Why:** Preserves mobile ROM fonts and APK size caps while preventing Windows `SimSun` fallback and Linux JP/bitmap CJK mismatches.
- **Check:** `test/architecture/l10n_and_errors_test.dart` "no bundled Montserrat: text uses the platform font"; `test/replica_theme_test.dart` "platformFontFamilyFallback resolves Windows and Linux locale chains without touching mobile or macOS" "ParfaitColorEngine covers floating/inset/insetDeep, calibrates hints, and drops Android/Linux Roboto"
- **Code:** `lib/app/theme/replica_theme.dart`, `lib/app/ui/tokens/parfait_typography.dart`, `lib/app/ui/theme/material_host_adapter.dart`, `lib/app/app.dart`

## Color

### THEME-04 The accent comes from the color scheme
- **Rule:** Accent painting reads `ParfaitColorTokens` (`accentText` / `accentGraphic` / `accentFill`, THEME-18) from `ParfaitTheme.colorsOf(context)`; raw brand seed constants (`ParfaitPaletteSeeds.*`) and hardcoded sakura hexes live only in `parfait_palette.dart` (consumed by `ParfaitColorEngine` and `theme_settings_page.dart`), and text styles never paint with `accentFill`.
- **Why:** Direct brand constants bypassed user/system palettes, and painting text with `accentFill` fails light-mode WCAG contrast.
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
- **Rule:** `ParfaitColorEngine` resolves curated `AccentPalette` presets (`sakura` default, `azure`, `amber`, `emerald`, `iris`, `monochrome`, `custom`, plus Android `followSystemColors`) and 4 `ThemeColorStyle` modes (`vivid` pure achromatic neutral surfaces, `tinted` strictly capped at quantized sRGB `HCT C <= 8`, `soft`, `monochrome`) across monotonic `ParfaitSurfaceSet` tiers (`pageGallery`, `pageGrouped`, `group`, `inset`, `insetDeep`, `floating`, optional OLED pure-black dark, and dark modal `+1` `elevatedSurfaces` via `SurfaceScope`). Solver-enforced margins keep text/fill `>= 4.6:1` and graphic `>= 3.1:1` on every tier (`>= 4.5:1` WCAG AA); `ParfaitSwitch` keeps high-contrast off/on thumbs; `ThemeSettingsPage` pairs a live 9:17 `ThemeStudioPhonePreview` and `ThemeCustomColorSheet` (`Grid / Spectrum / HSV` + `#HEX` + Light/Dark contrast preview, committing only on confirm) with live updates.
- **Why:** Solver-clamped `ParfaitColorTokens` eliminate contrast shortfalls across all palettes, OLED dark mode, and elevated dark modals with immediate preview feedback.
- **Check:** `test/replica_theme_test.dart` "text stays >= 4.5:1 on every surface tier in both themes" "the accent reads at 4.5:1 on every surface tier in both themes" "pure black dark mode uses pitch black canvas with >= 4.5:1 contrast across tiers" "selection and the snackbar action read at 4.5:1 in both themes"; `test/parfait_ui_foundation_test.dart` "ParfaitColorEngine enforces WCAG AA & tinted chroma cap across full matrix"; `test/settings_test.dart` "ThemeSettingsPage preview cards select theme mode and react to OLED and floating-bar toggles" "Theme Studio live preview switches tabs and custom color sheet commits only on confirm"
- **Code:** `lib/app/ui/tokens/parfait_palette.dart`, `lib/app/ui/tokens/parfait_color_engine.dart`, `lib/app/ui/theme/surface_scope.dart`, `lib/app/ui/controls/parfait_switch.dart`, `lib/app/widgets/entity_row.dart`, `lib/features/settings/pages/theme_settings_page.dart`, `lib/app/widgets/settings/theme_preview_cards.dart`, `lib/app/widgets/settings/theme_studio_preview.dart`, `lib/app/widgets/settings/theme_custom_color_sheet.dart`

### THEME-07 Pink is for actions, selection and indicators
- **Rule:** `ParfaitColorTokens` accents (`accentFill`/`accentGraphic`/`accentText`) mark actions, selection, and indicators only: group titles use `textSecondary`; Settings/Me entries use monochrome `AppIcons` with no color discs (`SET-08`); tag chips stay neutral except `focusRing`; structural borders/dividers/tracks use `neutralHairline` or `divider`; disabled controls drop accent even when on. Bookmarked hearts stay `ParfaitColorTokens.bookmarked` (`#FF4060`); count badges use `accentFill`; irreversible confirms use `ParfaitButton.danger` (`danger`/`onDanger`; `DangerFilledButton` is retired).
- **Why:** User decision: decorative accent and rainbow icons diluted action, selection, and danger semantics.
- **Check:** `test/replica_theme_test.dart` "a disabled switch that is on takes no accent" "text on the error fill reads at 4.5:1 in both themes"
- **Code:** `lib/app/ui/tokens/parfait_color_engine.dart`, `lib/app/widgets/settings/settings_tile.dart`, `lib/app/widgets/tag_chips.dart`, `lib/app/ui/controls/parfait_button.dart`, `lib/app/widgets/settings/settings_choice_tile.dart`

### THEME-18 The accent is split by role, plus canvas top bars
- **Rule:** `ParfaitColorTokens` splits `accentText` (`>= 4.6:1` text/icons/outlines) from `accentFill` (solid fills under `onAccent`, `>= 4.6:1` for `ParfaitButton.primary`/follow) and `accentGraphic` (`>= 3.1:1` for switches/sliders/progress), plus tonal `accentSoft`/`accentSoftBorder`. `AppTopBar` uses `colors.surfaces.pageGallery` across all five platforms, revealing `ParfaitElevation.scrollEdgeDark`/`groupLight` + `1dp` `neutralHairline` in `ScrollEdgeShadow` on scroll (`FuncBottomNav` draws a `1dp` top `neutralHairline`). Disabled `ParfaitButton.quiet` and `ParfaitButton.iconCircle` keep foreground alpha at `0.48` (`>= 0.45`); `ParfaitProgressBar` uses `accentGraphic` / `neutralHairline` / rounded caps.
- **Why:** Brand pink measured 2.9:1 as light-mode text; separating text, fill, and graphic accent roles with unified neutral canvas headers aligns all five platforms cleanly.
- **Check:** `test/replica_theme_test.dart` "fills are the brand pink under white; selection stays tonal" "header tokens use clean canvas and keep >= 4.5:1 contrast"; `test/shared_widgets_test.dart` "AppTopBar keeps disabled ParfaitButton quiet and iconCircle foreground alpha >= 0.45"
- **Code:** `lib/app/ui/tokens/parfait_color_engine.dart`, `lib/app/ui/tokens/parfait_elevation.dart`, `lib/app/ui/controls/parfait_button.dart`, `lib/app/widgets/app_top_bar.dart`, `lib/app/widgets/func_bottom_nav.dart`

## Type and spacing

### THEME-12 Spacing, radii, and type sizes use tokens
- **Rule:** Outside `lib/app/theme/**` and `lib/app/ui/tokens/**`, `EdgeInsets`/`EdgeInsetsDirectional`, `BorderRadius`/`Radius`, `SizedBox(width:/height:/dimension:)` gaps, and `fontSize:` literals resolve to `ParfaitSpacing`, `ParfaitShape` (`coverCompact` 4, `badge`/`cover` 6, `artwork`/`chip` 12, `control` 14, `card` 16, `menu` 22, `group` 24, `sheetDocked` top-28, `dialog` 32, `sheetFloating` 34, `pill` 999), and `ParfaitTypography` (`displayLarge` 28 w700, `titleLarge` 22 w700, `titleMedium` 17 w600, `titleSmall` 14.5 w600, `bodyLarge` 15.5 w500, `bodyMedium` 14 w400, `labelLarge` 13.5 w600, `numeric` 13.5 w600 tabular, `workTitle` 23 w700, `rankPodium` 22 w800); structural geometry exceptions require a pinned allowlist entry. Core themed surfaces use hardware `ClipRSuperellipse` / `RoundedSuperellipseBorder`, and chips use `ParfaitShape.chip` with borderless resting surfaces and `accentSoftBorder` selected borders.
- **Why:** Stops per-page and per-control spacing, radius, and font-size drift under Scheme A.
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
- **Rule:** Shadows come only from `ParfaitElevation` (`scrollEdgeDark`/`groupLight` under scrolling headers, `floatingLight`/`floatingDark` on overlays, `*BarShadow` on bottom composer bars, `*LayerLift` on floating drag tiles) plus `1dp` `neutralHairline`/`divider` on menus (`ParfaitMenu`), dialogs (`ParfaitDialog`), linear bars (`ParfaitProgressBar`), dividers (`ParfaitDivider`), sheets (`ParfaitSheet`), popovers, and prompts. Floating overlays resolve `SurfaceLevel.floating` (with dark `+1` modal elevation via `SurfaceScope(elevated: true)`), while desktop sidebars use `ParfaitDesktopSidebarSurface`. Artwork thumbnails (`IllustHeroCardFrame`), novel covers (`NovelEntry`), and series covers take no shadow and no resting border in either theme (keeping desktop hover/focus rings in `IllustCard`).
- **Why:** User decision: neutral structural borders avoid pink-washing chrome and prevent opaque dark `#5A5A5E` lines, while borderless rounded thumbnails keep artwork edges clean without grey framing artifacts.
- **Check:** `test/replica_theme_test.dart` "ParfaitThemeData surfaces and hairlines stay calibrated across themes"
- **Code:** `lib/app/ui/tokens/parfait_elevation.dart`, `lib/app/ui/tokens/parfait_color_engine.dart`, `lib/app/ui/theme/surface_scope.dart`, `lib/app/motion/hero_transition.dart`, `lib/app/widgets/novel_entry.dart`, `lib/app/ui/overlays/parfait_dialog.dart`, `lib/app/ui/controls/parfait_progress.dart`, `lib/app/motion/app_overlays.dart`, `lib/app/ui/controls/parfait_spinner.dart`, `lib/features/illust/detail/widgets/detail_action_bar.dart`
