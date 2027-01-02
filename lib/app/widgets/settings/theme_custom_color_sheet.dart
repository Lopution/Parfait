import 'package:flutter/services.dart' show LengthLimitingTextInputFormatter;
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../../l10n/context.dart';
import '../../format/app_format.dart';
import '../../haptics/app_haptics.dart';
import '../../icons/ui_icons.dart';
import '../../motion/app_overlays.dart';
import '../../ui/ui.dart';
import '../fit_label.dart';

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
}) => showAppAdaptiveDialog<CustomAccentPickResult>(
  context: context,
  maxWidth: 440,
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

final _hexPattern = RegExp(r'^#?[0-9a-fA-F]{6}$');

Color? _parseHex(String raw) {
  final trimmed = raw.trim();
  if (!_hexPattern.hasMatch(trimmed)) return null;
  final clean = trimmed.startsWith('#') ? trimmed.substring(1) : trimmed;
  return Color(0xFF000000 | int.parse(clean, radix: 16));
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
  bool _hexInvalid = false;

  @override
  void dispose() {
    _draft.dispose();
    _hexController.dispose();
    super.dispose();
  }

  void _setDraft(Color next, {bool updateHex = true}) {
    if (_draft.value != next) _draft.value = next;
    if (updateHex) {
      _syncingHex = true;
      _hexController.text = _toHex(next);
      _syncingHex = false;
    }
    if (_hexInvalid) setState(() => _hexInvalid = false);
  }

  void _onHexChanged(String text) {
    if (_syncingHex) return;
    final parsed = _parseHex(text);
    if (parsed != null) {
      _setDraft(parsed, updateHex: false);
    } else if (!_hexInvalid) {
      setState(() => _hexInvalid = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final topPad = useWideOverlay(context)
        ? ParfaitSpacing.lg
        : ParfaitSpacing.sm;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        ParfaitSpacing.lg,
        topPad,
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
            builder: (context, seed, _) {
              Widget card(Brightness b, String label) => Expanded(
                child: _DualBrightnessPreview(
                  label: label,
                  tokens: ParfaitColorEngine.resolve(
                    brightness: b,
                    pureBlack: b == Brightness.dark && widget.pureBlackDarkMode,
                    accentPalette: AccentPalette.custom,
                    customAccentArgb: seed.toARGB32(),
                    colorStyle: widget.colorStyle,
                  ),
                ),
              );
              return Row(
                children: [
                  card(Brightness.light, l10n.light),
                  const SizedBox(width: ParfaitSpacing.sm),
                  card(Brightness.dark, l10n.dark),
                ],
              );
            },
          ),
          if (widget.colorStyle == ThemeColorStyle.monochrome) ...[
            const SizedBox(height: ParfaitSpacing.xs),
            Text(
              l10n.themeCustomColorMonochromeNotice,
              style: theme.typography.bodySmall.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ],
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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                spacing: ParfaitSpacing.xs,
                children: [
                  ExcludeSemantics(
                    child: Visibility(
                      visible: false,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: Text(
                        ' ',
                        maxLines: 1,
                        style: theme.typography.labelLarge,
                      ),
                    ),
                  ),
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
                ],
              ),
              const SizedBox(width: ParfaitSpacing.sm),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final tp = TextPainter(
                      text: TextSpan(
                        text: l10n.themeCustomColorHexInvalid,
                        style: LabelFit.paintedStyle(
                          context,
                          DefaultTextStyle.of(context).style
                              .merge(theme.typography.bodySmall),
                        ),
                      ),
                      textDirection: Directionality.of(context),
                      textScaler: MediaQuery.textScalerOf(context),
                      locale: Localizations.maybeLocaleOf(context),
                    )..layout(maxWidth: constraints.maxWidth);
                    final errorHeight = tp.height;
                    tp.dispose();
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ParfaitTextField(
                          key: const ValueKey('custom-accent-hex-input'),
                          controller: _hexController,
                          dense: true,
                          hintText: '#E05288',
                          labelText: l10n.themeCustomColorHexLabel,
                          errorText: _hexInvalid
                              ? l10n.themeCustomColorHexInvalid
                              : null,
                          inputFormatters: [
                            LengthLimitingTextInputFormatter(7),
                          ],
                          onChanged: _onHexChanged,
                        ),
                        if (!_hexInvalid)
                          SizedBox(height: ParfaitSpacing.xs + errorHeight),
                      ],
                    );
                  },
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
                    onPressed: _hexInvalid
                        ? null
                        : () => Navigator.of(context)
                              .pop(CustomAccentPicked(_draft.value.toARGB32())),
                    child: Text(l10n.searchApply),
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
    final ratio = ParfaitColorEngine.contrastRatio(
      tokens.onAccent,
      tokens.accentFill,
    );
    final grade = ratio >= 7.0
        ? 'AAA'
        : ratio >= 4.5
        ? 'AA'
        : context.l10n.themeCustomColorContrastLow;
    final contrastText = '$grade ${AppFormat.decimal(context, ratio)}:1';
    return ParfaitSurface(
      color: tokens.surfaces.pageGrouped,
      borderRadius: ParfaitShape.control,
      borderSide: BorderSide(color: tokens.divider),
      padding: const EdgeInsets.all(ParfaitSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: ParfaitSpacing.xs,
            runSpacing: ParfaitSpacing.xxs,
            children: [
              Text(
                label,
                style: typography.labelSmall.copyWith(
                  color: tokens.textSecondary,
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
                    contrastText,
                    style: typography.labelSmall
                        .copyWith(
                          color: tokens.onAccent,
                          fontWeight: FontWeight.w700,
                        )
                        .tabular,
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
      spacing: ParfaitSpacing.xs,
      runSpacing: ParfaitSpacing.xs,
      children: [
        for (final color in _curatedSwatches)
          ParfaitTappable(
            onTap: () => onPick(color),
            selected: color.toARGB32() == selected.toARGB32(),
            scaleOnPress: true,
            semanticLabel: _toHex(color),
            borderRadius: ParfaitShape.pill,
            focusRingColor: ring,
            minHitSize: const Size.square(ParfaitSpacing.touchMin),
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
    final l10n = context.l10n;
    final hsv = HSVColor.fromColor(color);
    final valPct = '${(hsv.value * 100).round()}%';
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: ParfaitSpacing.sm,
      children: [
        Semantics(
          container: true,
          label: l10n.themeCustomColorSpectrum,
          value:
              '${l10n.themeCustomColorHue} ${hsv.hue.round()}°, '
              '${l10n.themeCustomColorSaturation} ${(hsv.saturation * 100).round()}%, '
              '${l10n.themeCustomColorBrightness} $valPct',
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              const height = 132.0;
              void updateAt(Offset local) => onChanged(
                HSVColor.fromAHSV(
                  1.0,
                  ((local.dx / width).clamp(0.0, 1.0) * 360.0) % 360,
                  1.0 - (local.dy / height).clamp(0.0, 1.0),
                  hsv.value,
                ).toColor(),
              );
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
        ),
        Semantics(
          label: l10n.themeCustomColorBrightness,
          child: ParfaitSlider(
            value: hsv.value.clamp(0.0, 1.0),
            min: 0.0,
            max: 1.0,
            label: valPct,
            trackGradient: [
              const Color(0xFF000000),
              hsv.withValue(1).toColor(),
            ],
            onChanged: (v) => onChanged(hsv.withValue(v).toColor()),
          ),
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
    final hueStops = [
      for (var h = 0; h <= 360; h += 60)
        HSVColor.fromAHSV(1, h % 360.0, 1, value).toColor(),
    ];
    final grayAtValue = HSVColor.fromAHSV(1, 0, 0, value).toColor();
    canvas.drawRect(
      rect,
      Paint()..shader = LinearGradient(colors: hueStops).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [grayAtValue.withValues(alpha: 0), grayAtValue],
        ).createShader(rect),
    );
    final center = Offset(
      (hue / 360.0).clamp(0.0, 1.0) * size.width,
      (1.0 - saturation).clamp(0.0, 1.0) * size.height,
    );
    for (final (radius, color, width) in const [
      (9.0, Color(0xCC000000), 2.5),
      (7.5, Color(0xFFFFFFFF), 2.2),
    ]) {
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = width,
      );
    }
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
    final l10n = context.l10n;
    final hsv = HSVColor.fromColor(color);
    final theme = ParfaitTheme.of(context);
    final labelStyle = theme.typography.labelMedium;
    final valueStyle = labelStyle
        .copyWith(color: theme.colors.textSecondary)
        .tabular;
    final hueSat = hsv.saturation.clamp(0.25, 1.0);
    final hueVal = hsv.value.clamp(0.35, 1.0);
    final hueGradient = [
      for (var h = 0; h <= 360; h += 60)
        HSVColor.fromAHSV(1.0, h % 360.0, hueSat, hueVal).toColor(),
    ];
    final rows = [
      (
        l10n.themeCustomColorHue,
        '${hsv.hue.round()}°',
        hsv.hue,
        360.0,
        hueGradient,
        (double v) => onChanged(hsv.withHue(v % 360).toColor()),
      ),
      (
        l10n.themeCustomColorSaturation,
        '${(hsv.saturation * 100).round()}%',
        hsv.saturation,
        1.0,
        [hsv.withSaturation(0).toColor(), hsv.withSaturation(1).toColor()],
        (double v) => onChanged(hsv.withSaturation(v).toColor()),
      ),
      (
        l10n.themeCustomColorBrightness,
        '${(hsv.value * 100).round()}%',
        hsv.value,
        1.0,
        [const Color(0xFF000000), hsv.withValue(1).toColor()],
        (double v) => onChanged(hsv.withValue(v).toColor()),
      ),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: ParfaitSpacing.xs,
      children: [
        for (final (label, formatted, value, max, gradient, onSlide)
            in rows) ...[
          ExcludeSemantics(
            child: Row(
              children: [
                Expanded(child: Text(label, style: labelStyle)),
                Text(formatted, style: valueStyle),
              ],
            ),
          ),
          Semantics(
            label: label,
            child: ParfaitSlider(
              value: value.clamp(0.0, max),
              min: 0.0,
              max: max,
              label: formatted,
              trackGradient: gradient,
              onChanged: onSlide,
            ),
          ),
        ],
      ],
    );
  }
}
