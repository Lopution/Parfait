import 'dart:async';

import 'package:flutter/services.dart'
    show FilteringTextInputFormatter, LengthLimitingTextInputFormatter;
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../../l10n/context.dart';
import '../../haptics/app_haptics.dart';
import '../../icons/ui_icons.dart';
import '../../motion/app_overlays.dart';
import '../../ui/ui.dart';

/// Result returned when closing the custom accent picker sheet.
sealed class CustomAccentPickResult {
  const CustomAccentPickResult();
}

final class CustomAccentPicked extends CustomAccentPickResult {
  const CustomAccentPicked(this.argb);
  final int argb;
}

final class CustomAccentReset extends CustomAccentPickResult {
  const CustomAccentReset();
}

/// Opens the non-Material custom accent color picker sheet (`Grid / Spectrum /
/// HSV Sliders + #HEX input + side-by-side light & dark mini previews`).
///
/// Dragging color controls updates only a local [ValueNotifier<Color>] inside
/// the sheet; the caller receives [CustomAccentPickResult] only after the
/// sheet closes so full-screen `ThemeCrossFade` snapshots never run mid-drag.
Future<CustomAccentPickResult?> showCustomAccentColorSheet(
  BuildContext context, {
  required Color initialColor,
  required ThemeColorStyle colorStyle,
  required bool pureBlackDarkMode,
}) => showAppBottomSheet<CustomAccentPickResult>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => _CustomAccentColorSheet(
    initialColor: initialColor,
    colorStyle: colorStyle,
    pureBlackDarkMode: pureBlackDarkMode,
  ),
);

enum _PickerTab { grid, spectrum, sliders }

const _curatedSwatches = <Color>[
  Color(0xFFE05288),
  Color(0xFFE84C6F),
  Color(0xFFE55B3C),
  Color(0xFFD97706),
  Color(0xFFC99B00),
  Color(0xFF65A30D),
  Color(0xFF10B981),
  Color(0xFF0D9488),
  Color(0xFF0284C7),
  Color(0xFF2563EB),
  Color(0xFF4F46E5),
  Color(0xFF7C3AED),
  Color(0xFFA21CAF),
  Color(0xFFDB2777),
  Color(0xFFBE123C),
  Color(0xFFB45309),
  Color(0xFF047857),
  Color(0xFF0369A1),
];

String _toHex(Color c) {
  final r = (c.r * 255).round().toRadixString(16).padLeft(2, '0');
  final g = (c.g * 255).round().toRadixString(16).padLeft(2, '0');
  final b = (c.b * 255).round().toRadixString(16).padLeft(2, '0');
  return '#${(r + g + b).toUpperCase()}';
}

Color? _parseHex(String raw) {
  final clean = raw.trim().replaceFirst('#', '');
  if (clean.length != 6) return null;
  final parsed = int.tryParse(clean, radix: 16);
  if (parsed == null) return null;
  return Color(0xFF000000 | parsed);
}

class _CustomAccentColorSheet extends StatefulWidget {
  const _CustomAccentColorSheet({
    required this.initialColor,
    required this.colorStyle,
    required this.pureBlackDarkMode,
  });

  final Color initialColor;
  final ThemeColorStyle colorStyle;
  final bool pureBlackDarkMode;

  @override
  State<_CustomAccentColorSheet> createState() =>
      _CustomAccentColorSheetState();
}

class _CustomAccentColorSheetState extends State<_CustomAccentColorSheet> {
  late final ValueNotifier<Color> _draft = ValueNotifier<Color>(
    widget.initialColor,
  );
  late final TextEditingController _hexController = TextEditingController(
    text: _toHex(widget.initialColor),
  );
  _PickerTab _tab = _PickerTab.grid;
  bool _syncingHex = false;

  @override
  void dispose() {
    _draft.dispose();
    _hexController.dispose();
    super.dispose();
  }

  void _setDraft(Color next, {bool updateHex = true}) {
    if (_draft.value == next) return;
    _draft.value = next;
    if (updateHex) {
      _syncingHex = true;
      _hexController.text = _toHex(next);
      _syncingHex = false;
    }
  }

  void _onHexChanged(String text) {
    if (_syncingHex) return;
    final parsed = _parseHex(text);
    if (parsed != null) {
      _setDraft(parsed, updateHex: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        ParfaitSpacing.lg,
        ParfaitSpacing.sm,
        ParfaitSpacing.lg,
        ParfaitSpacing.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.themeCustomColorTitle,
                  style: theme.typography.titleMedium,
                ),
              ),
              ParfaitButton.iconCircle(
                icon: UiIcons.close,
                tooltip: l10n.closeButtonTooltip,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: ParfaitSpacing.sm),
          // Side-by-side light & dark real ParfaitColorEngine contrast previews
          // driven exclusively by local `_draft` ValueNotifier (zero root rebuilds).
          ValueListenableBuilder<Color>(
            valueListenable: _draft,
            builder: (context, seed, _) => Row(
              children: [
                Expanded(
                  child: _DualBrightnessPreview(
                    label: l10n.light,
                    tokens: ParfaitColorEngine.resolve(
                      brightness: Brightness.light,
                      accentPalette: AccentPalette.custom,
                      customAccentArgb: seed.toARGB32(),
                      colorStyle: widget.colorStyle,
                    ),
                  ),
                ),
                const SizedBox(width: ParfaitSpacing.sm),
                Expanded(
                  child: _DualBrightnessPreview(
                    label: l10n.dark,
                    tokens: ParfaitColorEngine.resolve(
                      brightness: Brightness.dark,
                      pureBlack: widget.pureBlackDarkMode,
                      accentPalette: AccentPalette.custom,
                      customAccentArgb: seed.toARGB32(),
                      colorStyle: widget.colorStyle,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: ParfaitSpacing.md),
          ParfaitSegmented<_PickerTab>(
            selected: _tab,
            options: [
              ParfaitSegmentOption(
                value: _PickerTab.grid,
                label: l10n.themeCustomColorGrid,
              ),
              ParfaitSegmentOption(
                value: _PickerTab.spectrum,
                label: l10n.themeCustomColorSpectrum,
              ),
              ParfaitSegmentOption(
                value: _PickerTab.sliders,
                label: l10n.themeCustomColorSliders,
              ),
            ],
            onSelected: (next) => setState(() => _tab = next),
          ),
          const SizedBox(height: ParfaitSpacing.md),
          ValueListenableBuilder<Color>(
            valueListenable: _draft,
            builder: (context, seed, _) => switch (_tab) {
              _PickerTab.grid => _SwatchGrid(
                selected: seed,
                onPick: (c) {
                  AppHaptics.select();
                  _setDraft(c);
                },
              ),
              _PickerTab.spectrum => _SpectrumPad(
                color: seed,
                onChanged: _setDraft,
              ),
              _PickerTab.sliders => _HsvSliders(
                color: seed,
                onChanged: _setDraft,
              ),
            },
          ),
          const SizedBox(height: ParfaitSpacing.md),
          Row(
            children: [
              ValueListenableBuilder<Color>(
                valueListenable: _draft,
                builder: (_, seed, _) => DecoratedBox(
                  decoration: ShapeDecoration(
                    color: seed,
                    shape: ParfaitShape.superellipse(
                      ParfaitShape.control,
                      side: BorderSide(color: colors.divider),
                    ),
                  ),
                  child: const SizedBox.square(dimension: 40),
                ),
              ),
              const SizedBox(width: ParfaitSpacing.sm),
              Expanded(
                child: ParfaitTextField(
                  key: const ValueKey('custom-accent-hex-input'),
                  controller: _hexController,
                  dense: true,
                  hintText: '#E05288',
                  labelText: l10n.themeCustomColorHexLabel,
                  inputFormatters: [
                    LengthLimitingTextInputFormatter(7),
                    FilteringTextInputFormatter.allow(RegExp(r'[#0-9a-fA-F]')),
                  ],
                  onChanged: _onHexChanged,
                ),
              ),
            ],
          ),
          const SizedBox(height: ParfaitSpacing.lg),
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            spacing: ParfaitSpacing.sm,
            overflowSpacing: ParfaitSpacing.sm,
            overflowAlignment: OverflowBarAlignment.end,
            children: [
              ParfaitButton.quiet(
                onPressed: () =>
                    Navigator.of(context).pop(const CustomAccentReset()),
                child: Text(l10n.themeCustomColorReset),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ParfaitButton.tonal(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(l10n.cancel),
                  ),
                  const SizedBox(width: ParfaitSpacing.sm),
                  ParfaitButton.primary(
                    key: const ValueKey('custom-accent-confirm'),
                    onPressed: () => Navigator.of(
                      context,
                    ).pop(CustomAccentPicked(_draft.value.toARGB32())),
                    child: Text(l10n.confirm),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DualBrightnessPreview extends StatelessWidget {
  const _DualBrightnessPreview({required this.label, required this.tokens});

  final String label;
  final ParfaitColorTokens tokens;

  @override
  Widget build(BuildContext context) {
    final typography = ParfaitTheme.of(context).typography;
    return ParfaitSurface(
      color: tokens.surfaces.pageGrouped,
      borderRadius: ParfaitShape.control,
      borderSide: BorderSide(color: tokens.divider),
      padding: const EdgeInsets.all(ParfaitSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: typography.labelSmall.copyWith(
                    color: tokens.textSecondary,
                  ),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.accentFill,
                  borderRadius: ParfaitShape.pill,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: ParfaitSpacing.sm,
                    vertical: ParfaitSpacing.xxs,
                  ),
                  child: Text(
                    'AA',
                    style: typography.labelSmall.copyWith(
                      color: tokens.onAccent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: ParfaitSpacing.xs),
          ParfaitSurface(
            color: tokens.surfaces.group,
            borderRadius: ParfaitShape.chip,
            padding: const EdgeInsets.symmetric(
              horizontal: ParfaitSpacing.sm,
              vertical: ParfaitSpacing.xs,
            ),
            child: Row(
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.accentGraphic,
                    shape: BoxShape.circle,
                  ),
                  child: const SizedBox.square(dimension: 8),
                ),
                const SizedBox(width: ParfaitSpacing.xs),
                Expanded(
                  child: Text(
                    'Parfait',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: typography.labelSmall.copyWith(
                      color: tokens.accentText,
                      fontWeight: FontWeight.w600,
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

class _SwatchGrid extends StatelessWidget {
  const _SwatchGrid({required this.selected, required this.onPick});

  final Color selected;
  final ValueChanged<Color> onPick;

  @override
  Widget build(BuildContext context) {
    final ring = ParfaitTheme.colorsOf(context).focusRing;
    return Wrap(
      spacing: ParfaitSpacing.sm,
      runSpacing: ParfaitSpacing.sm,
      children: [
        for (final color in _curatedSwatches)
          ParfaitTappable(
            onTap: () => onPick(color),
            selected: color.toARGB32() == selected.toARGB32(),
            scaleOnPress: true,
            semanticLabel: _toHex(color),
            borderRadius: ParfaitShape.pill,
            focusRingColor: ring,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: color,
                shape: const CircleBorder(),
              ),
              child: SizedBox.square(
                dimension: 36,
                child: color.toARGB32() == selected.toARGB32()
                    ? Center(
                        child: Icon(
                          UiIcons.check,
                          size: 16,
                          color: color.computeLuminance() > 0.45
                              ? const Color(0xFF14161A)
                              : const Color(0xFFFFFFFF),
                        ),
                      )
                    : null,
              ),
            ),
          ),
      ],
    );
  }
}

class _SpectrumPad extends StatelessWidget {
  const _SpectrumPad({required this.color, required this.onChanged});

  final Color color;
  final ValueChanged<Color> onChanged;

  @override
  Widget build(BuildContext context) {
    final hsv = HSVColor.fromColor(color);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            const height = 132.0;
            void updateAt(Offset local) {
              final hue = ((local.dx / width).clamp(0.0, 1.0)) * 360.0;
              final sat = 1.0 - (local.dy / height).clamp(0.0, 1.0);
              onChanged(
                HSVColor.fromAHSV(1.0, hue % 360, sat, hsv.value).toColor(),
              );
            }

            return GestureDetector(
              onPanDown: (d) => updateAt(d.localPosition),
              onPanUpdate: (d) => updateAt(d.localPosition),
              child: ClipRSuperellipse(
                borderRadius: ParfaitShape.control,
                child: SizedBox(
                  width: width,
                  height: height,
                  child: CustomPaint(
                    painter: _SpectrumPainter(
                      hue: hsv.hue,
                      saturation: hsv.saturation,
                      value: hsv.value,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: ParfaitSpacing.sm),
        ParfaitSlider(
          value: hsv.value,
          min: 0.2,
          max: 1.0,
          onChanged: (v) => onChanged(hsv.withValue(v).toColor()),
        ),
      ],
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  const _SpectrumPainter({
    required this.hue,
    required this.saturation,
    required this.value,
  });

  final double hue;
  final double saturation;
  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    const hueStops = <Color>[
      Color(0xFFFF0000),
      Color(0xFFFFFF00),
      Color(0xFF00FF00),
      Color(0xFF00FFFF),
      Color(0xFF0000FF),
      Color(0xFFFF00FF),
      Color(0xFFFF0000),
    ];
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(colors: hueStops).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0x00FFFFFF),
            HSVColor.fromAHSV(1, 0, 0, value).toColor(),
          ],
        ).createShader(rect),
    );
    final cx = (hue / 360.0).clamp(0.0, 1.0) * size.width;
    final cy = (1.0 - saturation).clamp(0.0, 1.0) * size.height;
    canvas.drawCircle(
      Offset(cx, cy),
      8,
      Paint()
        ..color = const Color(0xFFFFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
  }

  @override
  bool shouldRepaint(covariant _SpectrumPainter oldDelegate) =>
      oldDelegate.hue != hue ||
      oldDelegate.saturation != saturation ||
      oldDelegate.value != value;
}

class _HsvSliders extends StatelessWidget {
  const _HsvSliders({required this.color, required this.onChanged});

  final Color color;
  final ValueChanged<Color> onChanged;

  @override
  Widget build(BuildContext context) {
    final hsv = HSVColor.fromColor(color);
    final style = ParfaitTheme.of(context).typography.labelMedium;
    Widget row(
      String tag,
      double value,
      double min,
      double max,
      ValueChanged<double> onSlide,
    ) => Row(
      children: [
        SizedBox(width: 22, child: Text(tag, style: style)),
        Expanded(
          child: ParfaitSlider(
            value: value,
            min: min,
            max: max,
            onChanged: onSlide,
          ),
        ),
      ],
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row(
          'H',
          hsv.hue,
          0,
          360,
          (v) => onChanged(hsv.withHue(v % 360).toColor()),
        ),
        row(
          'S',
          hsv.saturation,
          0,
          1,
          (v) => onChanged(hsv.withSaturation(v).toColor()),
        ),
        row(
          'V',
          hsv.value,
          0.15,
          1,
          (v) => onChanged(hsv.withValue(v).toColor()),
        ),
      ],
    );
  }
}
