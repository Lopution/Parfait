import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../format/content_locale.dart';
import '../layout/card_columns.dart';
import '../theme/func_semantic_tokens.dart';
import '../theme/func_tokens.dart';
import 'app_progress_bar.dart';
import 'feed/feed_text_warmup.dart';
import 'middle_click_region.dart';
import '../icons/ui_icons.dart';

/// Slot-based entity row — the shared object-presentation contract
/// (roadmap §5.2). The base widget owns identification (cover, title,
/// author) and the primary tap/long-press actions; rank, dates, progress
/// and update markers all arrive through slots — a page never hand-draws
/// its own variant of the same row.
///
/// A list row, so its press is ink alone (HCI 11): `NovelEntry` and the
/// management lists (watchlist, local novels, download tasks) all render
/// it full-bleed, without card chrome.
class EntityRow extends StatelessWidget {
  const EntityRow({
    super.key,
    required this.leading,
    required this.title,
    this.titleStyle,
    this.overline,
    this.titleLeading,
    this.subtitle,
    this.meta,
    this.metaMaxLines = 1,
    this.footnote,
    this.badge,
    this.progress,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapAt,
    this.onMiddleClick,
    this.selected = false,
    this.semanticLabel,
    this.padding = const EdgeInsets.all(FuncSpacing.md),
  }) : assert(
         progress == null || (progress >= 0 && progress <= 1),
         'progress is a 0..1 fraction; null means "no record"',
       ),
       assert(
         !selected || trailing == null,
         'a selected row is a single selection unit — it cannot carry a '
         'secondary action (M3); leave trailing null',
       );

  /// Identification slot — cover image, icon tile, any visual anchor.
  final Widget leading;

  /// Already-localized primary text.
  final String title;

  /// Title type; null keeps the body style at w600. Lists whose rows carry
  /// a large cover (watchlist series) step it up.
  final TextStyle? titleStyle;

  /// Short label above the title — an episode's "第 N 话".
  final String? overline;

  /// Marker at the start of the title line, baseline-aligned with it — the
  /// ranking position ([EntityRankLabel]).
  final Widget? titleLeading;

  /// Secondary line — the author by convention.
  final String? subtitle;

  /// Semantic meta line (word count, date, progress text…). Rendered with
  /// the shared caption token via [EntityMetaText]; reuse that widget when
  /// the same line must appear outside a row (history grid cells).
  final String? meta;

  /// Maximum line count for [meta]; defaults to 1, while richer multi-part
  /// metadata rows (such as [NovelEntry] with series, words, and bookmarks)
  /// allow wrapping on compact/large-text viewports instead of truncating.
  final int metaMaxLines;

  /// Last line, in the meta look — a novel's tags.
  final String? footnote;

  /// Overlay badge pinned to the leading slot's top-left corner — "New"
  /// markers. Use [EntityBadge] for the shared container.
  final Widget? badge;

  /// Reading-progress slot. `null` = no progress record → nothing renders;
  /// `0.0` = a real record at the start → an empty bar still renders.
  /// The two states are not interchangeable (W5 null↔0 boundary).
  final double? progress;

  /// Trailing action slot (chevron, overflow button, bookmark toggle).
  /// Selection-mode consumers leave it null: a selected row is a single
  /// selection unit and cannot carry nested secondary actions (M3).
  final Widget? trailing;

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final ValueChanged<Offset>? onSecondaryTapAt;
  final VoidCallback? onMiddleClick;

  /// Management-mode selected state: paints the whole row with the
  /// selection surface and appends a check mark.
  final bool selected;

  /// Accessibility label for the whole row. Defaults to
  /// `'$title, $subtitle'` (or just [title] without a subtitle).
  final String? semanticLabel;

  /// Inner padding — the historical novel cards used `EdgeInsets.all(10)`.
  final EdgeInsetsGeometry padding;

  /// The text lines of an unselected row with these slots and the default
  /// title type, exactly as the row lays them out under [context], for
  /// [FeedTextWarmup].
  static List<WarmText> warmTexts(
    BuildContext context, {
    required String title,
    String? subtitle,
    String? meta,
    String? footnote,
  }) {
    // The row's Material resets the default text style to bodyMedium.
    final inherited = Theme.of(context).textTheme.bodyMedium!;
    final caption = FuncSemanticTokens.of(context).caption;
    WarmText line(String text, TextStyle style) =>
        warmLine(context, text, style, inherited: inherited);
    return [
      line(title, _titleStyle(null)),
      if (subtitle != null) line(subtitle, caption),
      if (meta != null) line(meta, caption),
      if (footnote != null) line(footnote, caption),
    ];
  }

  static TextStyle _titleStyle(TextStyle? titleStyle, {Color? color}) =>
      (titleStyle ?? const TextStyle()).copyWith(
        fontWeight: FontWeight.w600,
        color: color,
      );

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final tokens = FuncSemanticTokens.of(context);
    // Selected rows paint the whole row primaryContainer, so every glyph on
    // it switches to the on-color; secondary lines keep a slight alpha so
    // the primary/secondary hierarchy survives.
    final selectedText = colorScheme.onPrimaryContainer;
    final selectedSecondary = selectedText.withValues(alpha: 0.8);
    final label =
        semanticLabel ?? (subtitle == null ? title : '$title, $subtitle');

    Widget leadingSlot = leading;
    final badgeWidget = badge;
    if (badgeWidget != null) {
      leadingSlot = Stack(
        clipBehavior: Clip.none,
        children: [
          leading,
          PositionedDirectional(start: 0, top: 0, child: badgeWidget),
        ],
      );
    }

    // Several cards share the width: the row spreads its lines across the
    // whole cell instead of leaving the author, tags and counts in the
    // leading text column (PAGE-16), and bounds each cell with a flat tonal
    // card surface so right-aligned metadata stays grouped with its own cover
    // and title. One card keeps the stacked full-bleed row.
    final spread = CardCellScope.columnsOf(context) > 1;
    final hasSurface = selected || spread;
    final radius = spread ? FuncShape.card : FuncShape.control;
    final resolvedPadding = padding.resolve(Directionality.of(context));
    final effectivePadding = spread
        ? EdgeInsets.fromLTRB(
            math.min(resolvedPadding.left, FuncSpacing.md),
            resolvedPadding.top,
            math.min(resolvedPadding.right, FuncSpacing.md),
            resolvedPadding.bottom,
          )
        : resolvedPadding;
    final titleLineWidget = _titleLine(
      Text(
        title,
        locale: contentLocale(context, title),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: _titleStyle(titleStyle, color: selected ? selectedText : null),
      ),
    );
    final overlineText = overline == null
        ? null
        : Text(
            overline!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelMedium!
                .copyWith(
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? selectedSecondary
                      : colorScheme.onSurfaceVariant,
                )
                .tabular,
          );
    final subtitleText = subtitle == null
        ? null
        : Text(
            subtitle!,
            locale: contentLocale(context, subtitle!),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: selected
                ? tokens.caption.copyWith(color: selectedSecondary)
                : tokens.caption,
          );
    final metaText = meta == null
        ? null
        : EntityMetaText(
            meta!,
            color: selected ? selectedSecondary : null,
            maxLines: metaMaxLines,
          );
    final footnoteText = footnote == null
        ? null
        : EntityMetaText(footnote!, color: selected ? selectedSecondary : null);
    final facts =
        subtitleText != null || metaText != null || footnoteText != null
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (subtitleText != null) Expanded(child: subtitleText),
              if (metaText != null || footnoteText != null) ...[
                if (subtitleText != null) const SizedBox(width: FuncSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [?metaText, ?footnoteText],
                  ),
                ),
              ],
            ],
          )
        : null;

    final shape = RoundedSuperellipseBorder(borderRadius: radius);
    Widget rowBody = Material(
      type: hasSurface ? MaterialType.canvas : MaterialType.transparency,
      color: selected
          ? colorScheme.primaryContainer
          : (spread ? colorScheme.surfaceContainerLow : null),
      shape: hasSurface ? shape : null,
      // Only the selection surface needs the rounded clip — unselected
      // multi-column cards paint their rounded fill directly and clip ink on
      // InkWell without paying a saveLayer per row.
      clipBehavior: selected ? Clip.antiAlias : Clip.none,
      child: InkWell(
        // The outer Semantics already exposes the actions — the ink
        // response must not announce a second unlabeled button.
        excludeFromSemantics: true,
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: onSecondaryTapAt == null ? onLongPress : null,
        onSecondaryTapUp: onSecondaryTapAt == null
            ? null
            : (details) => onSecondaryTapAt!(details.globalPosition),
        // A long-press host plays its own AppHaptics role; the ink
        // response's vibration would double it.
        enableFeedback: onLongPress == null,
        // Full-bleed rows ink edge to edge; rounded selection or multi-column
        // card surfaces clip ink to their border radius.
        customBorder: hasSurface ? shape : null,
        child: Padding(
          padding: effectivePadding,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The row's a11y identity is the Semantics label above —
              // the cover and text children must not repeat it inside
              // the merged label (a labeled node absorbs descendant
              // text). Only [trailing] keeps its own node so embedded
              // actions stay reachable.
              ExcludeSemantics(child: leadingSlot),
              const SizedBox(width: FuncSpacing.md),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: spread
                        ? CrossAxisAlignment.stretch
                        : CrossAxisAlignment.start,
                    children: [
                      if (overlineText != null) ...[
                        overlineText,
                        const SizedBox(height: FuncSpacing.xxs),
                      ],
                      titleLineWidget,
                      if (spread) ...[
                        if (facts != null) ...[
                          const SizedBox(height: FuncSpacing.xs),
                          facts,
                        ],
                      ] else ...[
                        if (subtitleText != null) ...[
                          const SizedBox(height: FuncSpacing.xs),
                          subtitleText,
                        ],
                        if (metaText != null) ...[
                          const SizedBox(height: FuncSpacing.xs),
                          metaText,
                        ],
                        if (footnoteText != null) ...[
                          const SizedBox(height: FuncSpacing.xs),
                          footnoteText,
                        ],
                      ],
                      if (progress != null) ...[
                        const SizedBox(height: FuncSpacing.xs),
                        AppProgressBar(value: progress),
                      ],
                    ],
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: FuncSpacing.sm),
                trailing!,
              ],
              if (selected) ...[
                const SizedBox(width: FuncSpacing.sm),
                Icon(
                  UiIcons.checkCircle,
                  color: colorScheme.onPrimaryContainer,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (spread) {
      rowBody = Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: FuncSpacing.sm,
          vertical: FuncSpacing.xs,
        ),
        child: rowBody,
      );
    }
    if (onMiddleClick != null) {
      rowBody = MiddleClickRegion(onMiddleClick: onMiddleClick, child: rowBody);
    }

    return Semantics(
      container: true,
      button: onTap != null || onLongPress != null,
      selected: selected,
      label: label,
      onTap: onTap,
      onLongPress: onLongPress,
      child: rowBody,
    );
  }

  Widget _titleLine(Widget text) {
    final leading = titleLeading;
    if (leading == null) return text;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        leading,
        const SizedBox(width: FuncSpacing.xs),
        Expanded(child: text),
      ],
    );
  }
}

/// Shared meta-line presentation: the caption token, one line, ellipsized,
/// in the text's own script locale (a novel's tags).
/// [EntityRow] renders its `meta` slot through this; grid cells that carry
/// the same kind of line (the history date under a card) reuse it directly
/// so the meta look exists in exactly one place.
class EntityMetaText extends StatelessWidget {
  const EntityMetaText(this.text, {super.key, this.color, this.maxLines = 1});

  final String text;

  /// Overrides the caption color — [EntityRow] passes the selected-state
  /// on-container color; null keeps the shared caption token.
  final Color? color;

  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final caption = FuncSemanticTokens.of(context).caption;
    return Text(
      text,
      locale: contentLocale(context, text),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: color == null ? caption : caption.copyWith(color: color),
    );
  }
}

/// Ranking position leading a title block: plain tabular digits, the top
/// three larger and in `onSurface`, the rest smaller in `onSurfaceVariant`
/// — no medal, no colour. `IllustCard(rank:)` and `NovelEntry(ranking:)`
/// both render it so the marker cannot drift into two look-alikes; the
/// position never sits on the artwork.
class EntityRankLabel extends StatelessWidget {
  const EntityRankLabel(this.rank, {super.key});

  final int rank;

  @override
  Widget build(BuildContext context) {
    final tokens = FuncSemanticTokens.of(context);
    final colors = Theme.of(context).colorScheme;
    if (rank <= 3) {
      return Text(
        '#0$rank',
        style: rank == 1
            ? tokens.rankPodium.copyWith(color: colors.primary)
            : tokens.rankPodium,
      );
    }
    return Text('$rank', style: tokens.rank);
  }
}

/// Corner badge over artwork: one scrim, shape and type scale for every
/// marker, legible on light and dark images alike. The look ignores the
/// theme brightness — the badge sits on the image, not on the page — and
/// no badge picks its own color: R-18 and AI differ by their text.
class EntityBadge extends StatelessWidget {
  const EntityBadge({super.key, this.icon, this.label, this.semanticsLabel})
    : assert(icon != null || label != null, 'a badge shows an icon or text');

  /// Minimum height; larger text scales grow the badge instead of clipping.
  static const double height = 20;
  static const double iconSize = 14;

  /// Badge geometry rather than page spacing, so it stays off the
  /// [FuncSpacing] ladder.
  static const double _inset = 6;

  final IconData? icon;
  final String? label;

  /// Spoken instead of the visible content — an icon-only badge needs it,
  /// and a terse label ("AI") reads better spelled out.
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final icon = this.icon;
    final label = this.label;
    final style = Theme.of(context).textTheme.labelSmall!
        .copyWith(color: FuncTokens.onImageControl, fontWeight: FontWeight.w600)
        .tabular;
    final badge = DecoratedBox(
      decoration: const BoxDecoration(
        color: FuncTokens.imageControl,
        borderRadius: FuncShape.badge,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: height),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: _inset),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null)
                Icon(icon, size: iconSize, color: FuncTokens.onImageControl),
              if (icon != null && label != null)
                const SizedBox(width: FuncSpacing.xxs),
              if (label != null) Text(label, style: style, softWrap: false),
            ],
          ),
        ),
      ),
    );
    final semanticsLabel = this.semanticsLabel;
    if (semanticsLabel == null) return badge;
    return Semantics(
      label: semanticsLabel,
      excludeSemantics: true,
      child: badge,
    );
  }
}
