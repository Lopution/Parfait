import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;

import '../../../core/settings/app_settings.dart';
import '../../../l10n/context.dart';
import '../../haptics/app_haptics.dart';
import '../../icons/app_icons.dart';
import '../../icons/ui_icons.dart';
import '../../motion/motion_tokens.dart';
import '../../ui/ui.dart';

/// Interactive 9:17 live miniature phone preview isolated inside its own
/// [RepaintBoundary] so theme studio edits update instantaneously with real
/// [ParfaitTheme] surfaces, active [LiquidGlassSurface] tier, and clickable
/// mini dock exercising [TabTransitionStyle].
class ThemeStudioPhonePreview extends StatefulWidget {
  const ThemeStudioPhonePreview({
    super.key,
    required this.appearance,
    required this.themeCode,
    required this.pureBlackDarkMode,
    required this.floatingBottomBar,
    this.systemAccentLight,
    this.systemAccentDark,
  });

  final ThemeAppearanceSettings appearance;
  final int themeCode;
  final bool pureBlackDarkMode;
  final bool floatingBottomBar;
  final Color? systemAccentLight;
  final Color? systemAccentDark;

  @override
  State<ThemeStudioPhonePreview> createState() =>
      _ThemeStudioPhonePreviewState();
}

class _ThemeStudioPhonePreviewState extends State<ThemeStudioPhonePreview> {
  int _activeTab = 0;

  Brightness _effectiveBrightness(BuildContext context) =>
      switch (widget.themeCode) {
        AppSettings.lightTheme => Brightness.light,
        AppSettings.darkTheme => Brightness.dark,
        _ => ParfaitTheme.of(context).brightness,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hostTheme = ParfaitTheme.of(context);
    final previewBrightness = _effectiveBrightness(context);
    final systemAccent = previewBrightness == Brightness.dark
        ? widget.systemAccentDark
        : widget.systemAccentLight;
    final previewData = ParfaitThemeData.resolve(
      brightness: previewBrightness,
      platform: hostTheme.platform,
      pureBlack: widget.pureBlackDarkMode,
      accentPalette: widget.appearance.accentPalette,
      customAccentArgb: widget.appearance.customAccentArgb,
      systemAccentSeed: systemAccent,
      colorStyle: widget.appearance.colorStyle,
    );
    final previewColors = previewData.colors;
    final previewDark = previewData.isDark;
    final transition = widget.appearance.tabTransition;
    final glassMode = widget.appearance.glassMode;

    final switchDuration = transition == TabTransitionStyle.none
        ? Duration.zero
        : MotionTokens.resolve(context, MotionTokens.branchSwitch);

    return RepaintBoundary(
      key: const ValueKey('theme-studio-phone-preview'),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.lg,
          vertical: ParfaitSpacing.md,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.0,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 184),
                child: AspectRatio(
                  aspectRatio: 9 / 17,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: previewColors.surfaces.pageGallery,
                      shape: ParfaitShape.superellipse(
                        ParfaitShape.group,
                        side: BorderSide(
                          color: hostTheme.colors.specularBorder,
                          width: 1.5,
                        ),
                      ),
                      shadows: hostTheme.isDark
                          ? ParfaitElevation.floatingDark
                          : ParfaitElevation.floatingLight,
                    ),
                    child: ClipRSuperellipse(
                      borderRadius: ParfaitShape.group,
                      child: ParfaitTheme(
                        data: previewData,
                        child: GlassScope(
                          mode: glassMode,
                          child: LiquidGlassHost(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                AnimatedSwitcher(
                                  duration: switchDuration,
                                  switchInCurve: MotionTokens.branchSwitchCurve,
                                  switchOutCurve:
                                      MotionTokens.branchSwitchCurve,
                                  transitionBuilder: (child, animation) {
                                    if (transition == TabTransitionStyle.none) {
                                      return child;
                                    }
                                    final isGlass =
                                        glassMode != GlassMaterialMode.none;
                                    Widget fadeChild(Widget content) => isGlass
                                        ? LiquidGlassFade(
                                            opacity: animation,
                                            child: content,
                                          )
                                        : DirectFadeTransition(
                                            opacity: animation,
                                            child: content,
                                          );
                                    if (transition == TabTransitionStyle.fade) {
                                      return fadeChild(child);
                                    }
                                    final fromRight =
                                        child.key == ValueKey<int>(_activeTab);
                                    return fadeChild(
                                      SlideTransition(
                                        position: Tween<Offset>(
                                          begin: Offset(
                                            fromRight ? 0.25 : -0.25,
                                            0,
                                          ),
                                          end: Offset.zero,
                                        ).animate(animation),
                                        child: child,
                                      ),
                                    );
                                  },
                                  child: _activeTab == 0
                                      ? _MiniGalleryPane(
                                          key: const ValueKey<int>(0),
                                          colors: previewColors,
                                          isDark: previewDark,
                                          glassMode: glassMode,
                                        )
                                      : _MiniSettingsPane(
                                          key: const ValueKey<int>(1),
                                          colors: previewColors,
                                        ),
                                ),
                                Positioned(
                                  left: widget.floatingBottomBar ? 10 : 0,
                                  right: widget.floatingBottomBar ? 10 : 0,
                                  bottom: widget.floatingBottomBar ? 10 : 0,
                                  child: _buildDock(
                                    colors: previewColors,
                                    isDark: previewDark,
                                    glassMode: glassMode,
                                    galleryLabel: l10n.themeStudioTabGallery,
                                    settingsLabel: l10n.themeStudioTabSettings,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: ParfaitSpacing.sm),
            Text(
              l10n.themeStudioPreviewLabel,
              style: hostTheme.typography.labelMedium.copyWith(
                color: hostTheme.colors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDock({
    required ParfaitColorTokens colors,
    required bool isDark,
    required GlassMaterialMode glassMode,
    required String galleryLabel,
    required String settingsLabel,
  }) {
    final isGlass = glassMode != GlassMaterialMode.none;
    final selectedBg = isGlass
        ? _dockPlatterColor(colors, isDark)
        : colors.surfaces.inset;
    Widget tabBtn(int idx, IconData icon, IconData selectedIcon, String label) {
      final selected = _activeTab == idx;
      return Expanded(
        child: ParfaitTappable(
          key: ValueKey('theme-studio-preview-tab-$idx'),
          onTap: () {
            if (_activeTab == idx) return;
            AppHaptics.select();
            setState(() => _activeTab = idx);
          },
          semanticLabel: label,
          selected: selected,
          borderRadius: ParfaitShape.pill,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: selected ? selectedBg : const Color(0x00000000),
              borderRadius: ParfaitShape.pill,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: ParfaitSpacing.xs),
              child: Icon(
                selected ? selectedIcon : icon,
                size: 13,
                color: selected ? colors.accentGraphic : colors.textSecondary,
              ),
            ),
          ),
        ),
      );
    }

    final row = Padding(
      padding: const EdgeInsets.all(ParfaitSpacing.xxs),
      child: Row(
        children: [
          tabBtn(0, AppIcons.home, AppIcons.homeFilled, galleryLabel),
          tabBtn(1, AppIcons.settings, AppIcons.settingsFilled, settingsLabel),
        ],
      ),
    );

    if (!widget.floatingBottomBar) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaces.floating,
          border: Border(top: BorderSide(color: colors.divider)),
        ),
        child: row,
      );
    }

    return LiquidGlassSurface(
      modeOverride: glassMode,
      style: LiquidGlassStyle.pill(colors),
      borderRadius: ParfaitShape.pill,
      opaqueColor: colors.surfaces.floating,
      shadows: isGlass
          ? ParfaitElevation.none
          : (isDark
                ? ParfaitElevation.floatingDark
                : ParfaitElevation.floatingLight),
      child: row,
    );
  }
}

Color _dockPlatterColor(ParfaitColorTokens colors, bool isDark) {
  final accent = Hct.fromInt(colors.accentFill.toARGB32());
  final argb = Hct.from(
    accent.hue,
    math.min(accent.chroma, 18.0),
    isDark ? 4.0 : 90.0,
  ).toInt();
  return Color(argb).withValues(alpha: 0.85);
}

Widget _miniPill(Color color, double height, [double? width]) => DecoratedBox(
  decoration: BoxDecoration(color: color, borderRadius: ParfaitShape.pill),
  child: SizedBox(width: width, height: height),
);

class _MiniGalleryPane extends StatelessWidget {
  const _MiniGalleryPane({
    super.key,
    required this.colors,
    required this.isDark,
    required this.glassMode,
  });

  final ParfaitColorTokens colors;
  final bool isDark;
  final GlassMaterialMode glassMode;

  @override
  Widget build(BuildContext context) {
    final c1 = isDark ? const Color(0xFF7D5382) : const Color(0xFFD5A9D3);
    final c2 = isDark ? const Color(0xFF43655B) : const Color(0xFF88AD9F);
    final c3 = isDark ? const Color(0xFF47638C) : const Color(0xFF9AB8DE);
    final c4 = isDark ? const Color(0xFF3E5A6E) : const Color(0xFF85B1BE);

    Widget artTile(
      Color top,
      Color bottom,
      double height, {
      bool liked = false,
    }) => ClipRSuperellipse(
      borderRadius: ParfaitShape.control,
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [top, bottom],
                ),
              ),
            ),
            if (liked)
              PositionedDirectional(
                end: 5,
                bottom: 5,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaces.floating.withValues(alpha: 0.88),
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(ParfaitSpacing.xxs),
                    child: Icon(
                      AppIcons.heartFilled,
                      size: 9,
                      color: colors.bookmarked,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    return ColoredBox(
      color: colors.surfaces.pageGallery,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              ParfaitSpacing.sm,
              ParfaitSpacing.xl + ParfaitSpacing.xs,
              ParfaitSpacing.sm,
              ParfaitSpacing.touchMin,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    children: [
                      artTile(c1, c2, 96, liked: true),
                      const SizedBox(height: ParfaitSpacing.xs),
                      artTile(c3, c4, 72),
                    ],
                  ),
                ),
                const SizedBox(width: ParfaitSpacing.xs),
                Expanded(
                  child: Column(
                    children: [
                      artTile(c3, c4, 68),
                      const SizedBox(height: ParfaitSpacing.xs),
                      artTile(c1, c3, 100),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            top: 10,
            left: 10,
            right: 10,
            child: Row(
              children: [
                _miniPill(colors.accentFill, 6, 22),
                const SizedBox(width: ParfaitSpacing.xs),
                _miniPill(colors.textTertiary.withValues(alpha: 0.4), 5, 18),
                const Spacer(),
                LiquidGlassSurface(
                  modeOverride: glassMode,
                  style: LiquidGlassStyle.regular(colors),
                  borderRadius: ParfaitShape.pill,
                  opaqueColor: colors.surfaces.floating,
                  shadows: glassMode != GlassMaterialMode.none
                      ? ParfaitElevation.none
                      : (isDark
                            ? ParfaitElevation.floatingDark
                            : ParfaitElevation.groupLight),
                  child: Padding(
                    padding: const EdgeInsets.all(ParfaitSpacing.xs),
                    child: Icon(
                      AppIcons.search,
                      size: 10,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniSettingsPane extends StatelessWidget {
  const _MiniSettingsPane({super.key, required this.colors});

  final ParfaitColorTokens colors;

  @override
  Widget build(BuildContext context) {
    Widget groupRow({bool active = false}) => Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.sm,
        vertical: ParfaitSpacing.xs,
      ),
      child: Row(
        children: [
          _miniPill(colors.textSecondary.withValues(alpha: 0.45), 5, 52),
          const Spacer(),
          DecoratedBox(
            decoration: BoxDecoration(
              color: active ? colors.accentFill : colors.surfaces.inset,
              borderRadius: ParfaitShape.pill,
            ),
            child: SizedBox(
              width: 22,
              height: 12,
              child: Align(
                alignment: active
                    ? AlignmentDirectional.centerEnd
                    : AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.all(ParfaitSpacing.xxs),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: active ? colors.onAccent : colors.textTertiary,
                      shape: BoxShape.circle,
                    ),
                    child: const SizedBox.square(dimension: 8),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return ColoredBox(
      color: colors.surfaces.pageGrouped,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          ParfaitSpacing.sm,
          ParfaitSpacing.md,
          ParfaitSpacing.sm,
          ParfaitSpacing.touchMin,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.only(bottom: ParfaitSpacing.md),
                child: _miniPill(
                  colors.textPrimary.withValues(alpha: 0.7),
                  7,
                  42,
                ),
              ),
            ),
            ParfaitSurface(
              color: colors.surfaces.group,
              borderRadius: ParfaitShape.control,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  groupRow(active: true),
                  ParfaitDivider(
                    indent: ParfaitSpacing.sm,
                    endIndent: ParfaitSpacing.sm,
                  ),
                  groupRow(),
                ],
              ),
            ),
            const SizedBox(height: ParfaitSpacing.sm),
            ParfaitSurface(
              color: colors.surfaces.group,
              borderRadius: ParfaitShape.control,
              child: Padding(
                padding: const EdgeInsets.all(ParfaitSpacing.sm),
                child: Row(
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.accentSoft,
                        borderRadius: ParfaitShape.pill,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: ParfaitSpacing.sm,
                          vertical: ParfaitSpacing.xs,
                        ),
                        child: Icon(
                          UiIcons.check,
                          size: 10,
                          color: colors.accentText,
                        ),
                      ),
                    ),
                    const SizedBox(width: ParfaitSpacing.xs),
                    Expanded(
                      child: _miniPill(
                        colors.textTertiary.withValues(alpha: 0.35),
                        5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
