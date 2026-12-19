import 'package:flutter/widgets.dart';

import '../ui/ui.dart';

import '../../l10n/context.dart';
import '../motion/spring_size.dart';

/// Long text collapsed to [maxLines]. Text that fits shows no toggle. The
/// expanded state is not persisted.
///
/// Collapsed, "Show more" sits at the end of the last line over a fade of
/// the text under it, and a tap anywhere on the text expands it. Links
/// still open: their recognizers enter the gesture arena before the
/// block's, so they win. Expanded, "Show less" sits under the text.
///
/// The fade needs no background colour, so it works on any surface: when
/// collapsed and overflowing, the text is painted twice — clipped once to all
/// lines above the last, and once shifted to just the last line band under a
/// `BlendMode.dstIn` alpha mask. Nothing is cut out of the text itself, which
/// would be fragile for rich text in every language.
class ExpandableText extends StatefulWidget {
  const ExpandableText(this.text, {super.key, this.maxLines = 4, this.style});

  final InlineSpan text;
  final int maxLines;
  final TextStyle? style;

  @override
  State<ExpandableText> createState() => _ExpandableTextState();
}

/// Where the collapsed text's last line starts, its baseline, and the
/// collapsed height.
typedef _Fold = ({double lastLineTop, double baseline, double height});

class _ExpandableTextState extends State<ExpandableText> {
  bool _expanded = false;
  Object? _foldCacheKey;
  _Fold? _foldCacheValue;

  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.systemFonts.addListener(_onSystemFontsChanged);
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_onSystemFontsChanged);
    super.dispose();
  }

  void _onSystemFontsChanged() {
    _foldCacheKey = _foldCacheValue = null;
    if (mounted) setState(() {});
  }

  void _toggle() => setState(() => _expanded = !_expanded);

  /// The style [Text.rich] paints [widget.text] with.
  TextStyle _textStyle(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    return MediaQuery.boldTextOf(context)
        ? style.merge(const TextStyle(fontWeight: FontWeight.bold))
        : style;
  }

  /// The collapsed layout of [widget.text] at [maxWidth], measured with
  /// the [style], scaling and line rules [Text.rich] paints with; null
  /// when the text fits in [ExpandableText.maxLines].
  _Fold? _fold(BuildContext context, TextStyle style, double maxWidth) {
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final defaults = DefaultTextStyle.of(context);
    final key = (
      widget.text,
      style,
      widget.maxLines,
      maxWidth,
      direction,
      scaler,
      locale,
      defaults.textWidthBasis,
      defaults.textHeightBehavior,
    );
    if (_foldCacheKey == key) return _foldCacheValue;
    final painter = TextPainter(
      text: TextSpan(style: style, children: [widget.text]),
      maxLines: widget.maxLines,
      textDirection: direction,
      textScaler: scaler,
      locale: locale,
      textWidthBasis: defaults.textWidthBasis,
      textHeightBehavior: defaults.textHeightBehavior,
    )..layout(maxWidth: maxWidth);
    try {
      _Fold? result;
      if (painter.didExceedMaxLines) {
        final last = painter.computeLineMetrics().last;
        result = (
          lastLineTop: last.baseline - last.ascent,
          baseline: last.baseline,
          height: painter.height,
        );
      }
      _foldCacheKey = key;
      return _foldCacheValue = result;
    } finally {
      painter.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final style = _textStyle(context);
        final fold = _fold(context, style, constraints.maxWidth);
        if (fold == null) return Text.rich(widget.text, style: widget.style);
        return SpringSize(
          child: _expanded
              ? _expandedText(context)
              : _collapsedText(context, style, fold, constraints.maxWidth),
        );
      },
    );
  }

  Widget _expandedText(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text.rich(widget.text, style: widget.style),
      SelectionContainer.disabled(
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          // One node: the button announces its expanded state.
          child: MergeSemantics(
            child: Semantics(
              expanded: true,
              child: ParfaitButton.quiet(
                padding: const EdgeInsetsDirectional.only(
                  start: ParfaitSpacing.md,
                ),
                minSize: const Size(ParfaitSpacing.touchMin, 40),
                onPressed: _toggle,
                child: Text(context.l10n.collapseText),
              ),
            ),
          ),
        ),
      ),
    ],
  );

  Widget _collapsedText(
    BuildContext context,
    TextStyle textStyle,
    _Fold fold,
    double width,
  ) {
    final label = context.l10n.expandText;
    // The end of the text, in its size and the accent, on its last
    // baseline. Links are underlined; this is not.
    final labelStyle = textStyle.copyWith(
      color: ParfaitTheme.colorsOf(context).accentText,
    );
    final direction = Directionality.of(context);
    final labelPainter = TextPainter(
      text: TextSpan(text: label, style: labelStyle),
      textDirection: direction,
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    final labelWidth = labelPainter.width;
    final labelAscent = labelPainter.computeLineMetrics().first.ascent;
    labelPainter.dispose();

    // Laid out at the whole width the fold was measured at: lines shorter
    // than it (a caption's own line breaks) would shrink the block under a
    // loose constraint, landing the label on the text and ending the
    // fade's mask at the text's own end.
    Widget lines() {
      final text = Text.rich(
        widget.text,
        style: widget.style,
        maxLines: widget.maxLines,
      );
      return width.isFinite ? SizedBox(width: width, child: text) : text;
    }

    final lastLineTop = fold.lastLineTop.clamp(0.0, fold.height);
    final fadeEnd = width.isFinite && width > 0
        ? (1 - (labelWidth + _labelGap) / width).clamp(0.0, 1.0)
        : 1.0;
    final fadeStart = width.isFinite && width > 0
        ? (1 - (labelWidth + _labelGap + _fadeWidth) / width).clamp(
            0.0,
            fadeEnd,
          )
        : 0.0;

    return Semantics(
      container: true,
      expanded: false,
      onTapHint: label,
      child: ParfaitTappable(
        onTap: _toggle,
        borderRadius: ParfaitShape.chip,
        child: Stack(
          // The label keeps its own line height, which may outreach a
          // smaller last line's.
          clipBehavior: Clip.none,
          children: [
            ClipRect(
              clipper: _BandClipper(bottom: lastLineTop),
              child: lines(),
            ),
            PositionedDirectional(
              top: lastLineTop,
              start: 0,
              end: 0,
              bottom: 0,
              child: SelectionContainer.disabled(
                child: ExcludeSemantics(
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (bounds) => LinearGradient(
                      begin: AlignmentDirectional.centerStart,
                      end: AlignmentDirectional.centerEnd,
                      // dstIn keeps the text where the mask is opaque; only
                      // alpha counts, so the fade stays surface-independent.
                      colors: const [
                        Color(0xFFFFFFFF),
                        Color(0xFFFFFFFF),
                        Color(0x00FFFFFF),
                        Color(0x00FFFFFF),
                      ],
                      stops: [0.0, fadeStart, fadeEnd, 1.0],
                    ).createShader(bounds, textDirection: direction),
                    child: ClipRect(
                      child: OverflowBox(
                        alignment: AlignmentDirectional.topStart,
                        minHeight: 0,
                        maxHeight: double.infinity,
                        child: Transform.translate(
                          offset: Offset(0, -lastLineTop),
                          child: lines(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            PositionedDirectional(
              top: fold.baseline - labelAscent,
              end: 0,
              child: SelectionContainer.disabled(
                child: ExcludeSemantics(child: Text(label, style: labelStyle)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The clear space between the faded text and "Show more".
  static const _labelGap = ParfaitSpacing.sm;

  /// How far the last line fades out before it clears.
  static const _fadeWidth = ParfaitSpacing.xxxl;
}

/// Clips painted and hit-tested output to `[0, bottom)` across the full width.
class _BandClipper extends CustomClipper<Rect> {
  const _BandClipper({required this.bottom});

  final double bottom;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, 0, size.width, bottom);

  @override
  bool shouldReclip(_BandClipper oldClipper) => oldClipper.bottom != bottom;
}
