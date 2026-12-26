import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../ui/ui.dart';

import '../../l10n/context.dart';
import '../motion/spring_size.dart';

/// Long text collapsed to [maxLines]. Text that fits shows no toggle. The
/// expanded state is not persisted.
///
/// Collapsed, "Show more" sits at the end of the last line over a zero-
/// `saveLayer` surface-colour gradient scrim (`0` `ShaderMaskLayer`), and a
/// tap anywhere on the text expands it. Links still open: their recognizers
/// enter the gesture arena before the block's, so they win. Expanded,
/// "Show less" sits under the text.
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

typedef _LabelMetrics = ({double width, double ascent});

class _ExpandableTextState extends State<ExpandableText> {
  bool _expanded = false;
  Object? _foldCacheKey;
  _Fold? _foldCacheValue;
  Object? _labelCacheKey;
  _LabelMetrics? _labelCacheValue;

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
    _labelCacheKey = _labelCacheValue = null;
    if (mounted) setState(() {});
  }

  void _toggle() => setState(() => _expanded = !_expanded);

  TextStyle _textStyle(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    return MediaQuery.boldTextOf(context)
        ? style.merge(const TextStyle(fontWeight: FontWeight.bold))
        : style;
  }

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
    _Fold? result;
    if (painter.didExceedMaxLines) {
      final last = painter.computeLineMetrics().last;
      result = (
        lastLineTop: last.baseline - last.ascent,
        baseline: last.baseline,
        height: painter.height,
      );
    }
    painter.dispose();
    _foldCacheKey = key;
    return _foldCacheValue = result;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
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

  _LabelMetrics _expandLabelMetrics(
    BuildContext context,
    String label,
    TextStyle labelStyle,
  ) {
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final key = (label, labelStyle, direction, scaler, locale);
    if (_labelCacheKey == key && _labelCacheValue != null) {
      return _labelCacheValue!;
    }
    final painter = TextPainter(
      text: TextSpan(text: label, style: labelStyle),
      textDirection: direction,
      textScaler: scaler,
      locale: locale,
    )..layout();
    final result = (
      width: painter.width,
      ascent: painter.computeLineMetrics().first.ascent,
    );
    painter.dispose();
    _labelCacheKey = key;
    return _labelCacheValue = result;
  }

  Widget _collapsedText(
    BuildContext context,
    TextStyle textStyle,
    _Fold fold,
    double width,
  ) {
    final label = context.l10n.expandText;
    final labelStyle = textStyle.copyWith(
      color: ParfaitTheme.colorsOf(context).accentText,
    );
    final (width: labelWidth, ascent: labelAscent) = _expandLabelMetrics(
      context,
      label,
      labelStyle,
    );

    final text = Text.rich(
      widget.text,
      style: widget.style,
      maxLines: widget.maxLines,
    );
    final lastLineTop = fold.lastLineTop.clamp(0.0, fold.height);
    final rawScrim = _fadeWidth + _labelGap + labelWidth;
    final scrimWidth = width.isFinite ? math.min(rawScrim, width) : rawScrim;
    final fadeWidth = math.max(0.0, scrimWidth - _labelGap - labelWidth);
    final fadeStop = scrimWidth > 0
        ? (fadeWidth / scrimWidth).clamp(0.0, 1.0)
        : 0.0;
    final bg = SurfaceScope.resolveSurface(context, level: SurfaceLevel.page);

    return Semantics(
      container: true,
      expanded: false,
      onTapHint: label,
      child: ParfaitTappable(
        onTap: _toggle,
        borderRadius: ParfaitShape.chip,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            width.isFinite ? SizedBox(width: width, child: text) : text,
            PositionedDirectional(
              top: lastLineTop,
              end: 0,
              bottom: 0,
              width: scrimWidth,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: _toggle,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: AlignmentDirectional.centerStart,
                      end: AlignmentDirectional.centerEnd,
                      colors: [bg.withValues(alpha: 0), bg, bg],
                      stops: [0.0, fadeStop, 1.0],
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
