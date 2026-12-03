import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../core/settings/app_settings.dart';
import '../../../l10n/context.dart';
import '../../haptics/app_haptics.dart';
import '../../motion/motion_tokens.dart';
import '../../motion/press_scale.dart';
import '../../theme/func_semantic_tokens.dart';
import '../../theme/func_tokens.dart';
import '../../theme/replica_theme.dart';

/// Interactive three-card visual theme selector (`System`, `Light`, `Dark`)
/// rendering live miniature Parfait gallery screens that respond immediately to
/// [pureBlackDarkMode], [floatingBottomBar], and dynamic system accent colors
/// ([lightAccent] / [darkAccent]).
class ThemeModePreviewPicker extends StatelessWidget {
  const ThemeModePreviewPicker({
    super.key,
    required this.selectedThemeCode,
    required this.pureBlackDarkMode,
    required this.floatingBottomBar,
    required this.onSelected,
    this.lightAccent,
    this.darkAccent,
  });

  final int selectedThemeCode;
  final bool pureBlackDarkMode;
  final bool floatingBottomBar;
  final ValueChanged<int> onSelected;
  final Color? lightAccent;
  final Color? darkAccent;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final items = [
      (AppSettings.systemTheme, l10n.system, _PreviewAppearance.system),
      (AppSettings.lightTheme, l10n.light, _PreviewAppearance.light),
      (AppSettings.darkTheme, l10n.dark, _PreviewAppearance.dark),
    ];
    final theme = Theme.of(context);
    final labelBase =
        theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12);
    final resolvedLightAccent =
        lightAccent ?? replicaAccentFor(Brightness.light);
    final resolvedDarkAccent =
        darkAccent ??
        replicaAccentFor(Brightness.dark, pureBlack: pureBlackDarkMode);

    return Padding(
      padding: const EdgeInsets.all(FuncSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: FuncSpacing.sm),
            Expanded(
              child: _ThemePreviewCard(
                key: ValueKey('theme-preview-${items[i].$1}'),
                label: items[i].$2,
                appearance: items[i].$3,
                selected: selectedThemeCode == items[i].$1,
                pureBlackDarkMode: pureBlackDarkMode,
                floatingBottomBar: floatingBottomBar,
                lightAccent: resolvedLightAccent,
                darkAccent: resolvedDarkAccent,
                labelBase: labelBase,
                onTap: () {
                  if (selectedThemeCode != items[i].$1) {
                    AppHaptics.select();
                  }
                  onSelected(items[i].$1);
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

enum _PreviewAppearance { system, light, dark }

class _ThemePreviewCard extends StatelessWidget {
  const _ThemePreviewCard({
    super.key,
    required this.label,
    required this.appearance,
    required this.selected,
    required this.pureBlackDarkMode,
    required this.floatingBottomBar,
    required this.lightAccent,
    required this.darkAccent,
    required this.labelBase,
    required this.onTap,
  });

  final String label;
  final _PreviewAppearance appearance;
  final bool selected;
  final bool pureBlackDarkMode;
  final bool floatingBottomBar;
  final Color lightAccent;
  final Color darkAccent;
  final TextStyle labelBase;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tokens = FuncSemanticTokens.of(context);
    final duration = MotionTokens.resolve(context, MotionTokens.stateFade);
    final borderSide = selected
        ? BorderSide(color: colors.primary, width: 2)
        : BorderSide(color: tokens.neutralHairline);
    final labelColor = selected ? colors.primary : colors.onSurfaceVariant;
    final labelStyle = labelBase.copyWith(
      color: labelColor,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
    );

    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        child: PressScale(
          scale: MotionTokens.pillPressScale,
          child: Material(
            color: FuncTokens.transparent,
            child: InkWell(
              onTap: onTap,
              overlayColor: pressScaleInkOverlay,
              customBorder: const RoundedSuperellipseBorder(
                borderRadius: FuncShape.card,
              ),
              child: Padding(
                padding: const EdgeInsets.only(bottom: FuncSpacing.xs),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 112),
                      child: AnimatedContainer(
                        duration: duration,
                        curve: MotionTokens.stateFadeCurve,
                        decoration: ShapeDecoration(
                          shape: RoundedSuperellipseBorder(
                            borderRadius: FuncShape.card,
                            side: borderSide,
                          ),
                        ),
                        padding: const EdgeInsets.all(FuncSpacing.xxs),
                        child: ClipRSuperellipse(
                          borderRadius: FuncShape.control,
                          child: ExcludeSemantics(
                            child: AspectRatio(
                              aspectRatio: 0.78,
                              child: CustomPaint(
                                painter: _MiniGalleryPainter(
                                  appearance: appearance,
                                  pureBlackDarkMode: pureBlackDarkMode,
                                  floatingBottomBar: floatingBottomBar,
                                  lightAccent: lightAccent,
                                  darkAccent: darkAccent,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: FuncSpacing.sm),
                    Text(label, textAlign: TextAlign.center, style: labelStyle),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniPalette {
  const _MiniPalette({
    required this.canvas,
    required this.tabMuted,
    required this.accent,
    required this.cardTop,
    required this.cardBottom,
    required this.cardTopAlt,
    required this.cardBottomAlt,
    required this.dockFill,
    required this.dockRim,
    required this.dockLens,
    required this.dockIconMuted,
    required this.hairline,
  });

  final Color canvas;
  final Color tabMuted;
  final Color accent;
  final Color cardTop;
  final Color cardBottom;
  final Color cardTopAlt;
  final Color cardBottomAlt;
  final Color dockFill;
  final Color dockRim;
  final Color dockLens;
  final Color dockIconMuted;
  final Color hairline;

  factory _MiniPalette.light({required Color accent}) {
    return _MiniPalette(
      canvas: const Color(0xFFFFFFFF),
      tabMuted: const Color(0xFF9E9E9E),
      accent: accent,
      cardTop: const Color(0xFFD5A9D3),
      cardBottom: const Color(0xFF88AD9F),
      cardTopAlt: const Color(0xFF9AB8DE),
      cardBottomAlt: const Color(0xFF7FA3B8),
      dockFill: const Color(0xFFFFFFFF),
      dockRim: const Color(0x1F000000),
      dockLens: const Color(0x14000000),
      dockIconMuted: const Color(0xFF6E6E6E),
      hairline: const Color(0x1F000000),
    );
  }

  factory _MiniPalette.dark({required bool pureBlack, required Color accent}) {
    return _MiniPalette(
      canvas: pureBlack ? const Color(0xFF000000) : const Color(0xFF121212),
      tabMuted: const Color(0xFF8C8C8C),
      accent: accent,
      cardTop: const Color(0xFF8F5C8E),
      cardBottom: const Color(0xFF476A61),
      cardTopAlt: const Color(0xFF4F6B94),
      cardBottomAlt: const Color(0xFF3E5E73),
      dockFill: pureBlack ? const Color(0xFF181818) : const Color(0xFF202020),
      dockRim: const Color(0x26FFFFFF),
      dockLens: const Color(0x1FFFFFFF),
      dockIconMuted: const Color(0xFFA0A0A0),
      hairline: const Color(0x26FFFFFF),
    );
  }
}

class _MiniGalleryPainter extends CustomPainter {
  const _MiniGalleryPainter({
    required this.appearance,
    required this.pureBlackDarkMode,
    required this.floatingBottomBar,
    required this.lightAccent,
    required this.darkAccent,
  });

  final _PreviewAppearance appearance;
  final bool pureBlackDarkMode;
  final bool floatingBottomBar;
  final Color lightAccent;
  final Color darkAccent;

  @override
  void paint(Canvas canvas, Size size) {
    final light = _MiniPalette.light(accent: lightAccent);
    final dark = _MiniPalette.dark(
      pureBlack: pureBlackDarkMode,
      accent: darkAccent,
    );

    switch (appearance) {
      case _PreviewAppearance.light:
        _paintScene(canvas, size, light);
      case _PreviewAppearance.dark:
        _paintScene(canvas, size, dark);
      case _PreviewAppearance.system:
        final half = size.width * 0.5;
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(0, 0, half, size.height));
        _paintScene(canvas, size, light);
        canvas.restore();

        canvas.save();
        canvas.clipRect(Rect.fromLTWH(half, 0, size.width - half, size.height));
        _paintScene(canvas, size, dark);
        canvas.restore();

        canvas.drawLine(
          Offset(half, 0),
          Offset(half, size.height),
          Paint()
            ..color = const Color(0x26808080)
            ..strokeWidth = 1,
        );
    }
  }

  void _paintScene(Canvas canvas, Size size, _MiniPalette p) {
    final w = size.width;
    final h = size.height;
    final pad = w * 0.08;
    final gap = w * 0.06;

    // Pure neutral canvas.
    canvas.drawRect(Offset.zero & size, Paint()..color = p.canvas);

    // Top tab strip skeleton + active sakura indicator.
    final tabY = h * 0.11;
    final tabW = (w - pad * 2 - gap * 2) / 3;
    for (var i = 0; i < 3; i++) {
      final x = pad + i * (tabW + gap);
      final pill = RRect.fromRectXY(
        Rect.fromLTWH(x + tabW * 0.15, tabY, tabW * 0.7, h * 0.028),
        2,
        2,
      );
      canvas.drawRRect(
        pill,
        Paint()..color = i == 0 ? p.accent : p.tabMuted.withValues(alpha: 0.45),
      );
      if (i == 0) {
        canvas.drawRRect(
          RRect.fromRectXY(
            Rect.fromLTWH(
              x + tabW * 0.24,
              tabY + h * 0.045,
              tabW * 0.52,
              h * 0.016,
            ),
            1.5,
            1.5,
          ),
          Paint()..color = p.accent,
        );
      }
    }

    // 2x2 miniature gallery artwork cards.
    final gridTop = h * 0.21;
    final cardW = (w - pad * 2 - gap) * 0.5;
    final cardH = h * 0.27;
    final cardR = w * 0.07;
    for (var row = 0; row < 2; row++) {
      for (var col = 0; col < 2; col++) {
        final left = pad + col * (cardW + gap);
        final top = gridTop + row * (cardH + gap * 1.1);
        final rect = Rect.fromLTWH(left, top, cardW, cardH);
        final alt = (row + col).isOdd;
        final paint = Paint()
          ..shader = ui.Gradient.linear(rect.topLeft, rect.bottomRight, [
            alt ? p.cardTopAlt : p.cardTop,
            alt ? p.cardBottomAlt : p.cardBottom,
          ]);
        canvas.drawRRect(RRect.fromRectXY(rect, cardR, cardR), paint);
      }
    }

    // Miniature bottom dock reflecting floatingBottomBar.
    final dockH = h * 0.145;
    final dockRect = floatingBottomBar
        ? Rect.fromLTWH(pad, h - dockH - h * 0.06, w - pad * 2, dockH)
        : Rect.fromLTWH(0, h - dockH, w, dockH);
    final dockRadius = floatingBottomBar ? dockH * 0.5 : 0.0;
    final dockRRect = RRect.fromRectXY(dockRect, dockRadius, dockRadius);

    canvas.drawRRect(dockRRect, Paint()..color = p.dockFill);
    if (floatingBottomBar) {
      canvas.drawRRect(
        dockRRect.deflate(0.4),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8
          ..color = p.hairline,
      );
    } else {
      canvas.drawLine(
        dockRect.topLeft,
        dockRect.topRight,
        Paint()
          ..color = p.hairline
          ..strokeWidth = 0.8,
      );
    }

    // Active neutral sliding lens + 4 destination dots inside the mini dock.
    final innerInset = dockH * 0.14;
    final slotW = (dockRect.width - innerInset * 2) / 4;
    final lensRect = Rect.fromLTWH(
      dockRect.left + innerInset,
      dockRect.top + innerInset,
      slotW,
      dockH - innerInset * 2,
    );
    canvas.drawRRect(
      RRect.fromRectXY(lensRect, lensRect.height * 0.5, lensRect.height * 0.5),
      Paint()..color = p.dockLens,
    );

    final dotR = dockH * 0.16;
    for (var i = 0; i < 4; i++) {
      final cx = dockRect.left + innerInset + slotW * (i + 0.5);
      final cy = dockRect.center.dy;
      canvas.drawCircle(
        Offset(cx, cy),
        dotR,
        Paint()..color = i == 0 ? p.accent : p.dockIconMuted,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MiniGalleryPainter oldDelegate) =>
      oldDelegate.appearance != appearance ||
      oldDelegate.pureBlackDarkMode != pureBlackDarkMode ||
      oldDelegate.floatingBottomBar != floatingBottomBar ||
      oldDelegate.lightAccent != lightAccent ||
      oldDelegate.darkAccent != darkAccent;
}
