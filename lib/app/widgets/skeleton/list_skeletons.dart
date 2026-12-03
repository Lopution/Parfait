import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../layout/card_columns.dart';
import '../../layout/content_widths.dart';
import '../../theme/func_semantic_tokens.dart';
import '../feed/illust_card.dart';
import 'func_skeleton.dart';

/// First-load placeholders for lists (R3). Each row repeats the chrome,
/// padding and leading size of the row it stands in for, so the first real
/// row lands where its skeleton was.
///
/// The novel rows mirror the full-bleed `NovelEntry.regular` (68×88 cover,
/// title, author, length, tags); the user rows mirror `UserPreviewRow`
/// (48dp avatar, name, account, compact follow button, three works).
class NovelListSkeleton extends StatelessWidget {
  const NovelListSkeleton({
    super.key,
    required this.label,
    this.overline = false,
  });

  final String label;

  /// Whether the rows carry a label above the title — a series' 「第 n 话」.
  final bool overline;

  @override
  Widget build(BuildContext context) => FuncSkeleton(
    label: label,
    child: _SkeletonList(
      carded: false,
      spreadCardOnWide: true,
      rowExtent: (_) => _novelRowExtent,
      row: (context, {required spread}) => _CoverRowBones(
        coverWidth: _novelCoverWidth,
        coverHeight: _novelCoverHeight,
        padding: spread ? _spreadPadding(_novelRowPadding) : _novelRowPadding,
        overline: overline,
        captionWidths: const [0.4, 0.25, 0.55],
      ),
    ),
  );
}

/// Mirrors the episode rows of a manga series (72×96 cover, episode
/// number, title, date).
class EpisodeListSkeleton extends StatelessWidget {
  const EpisodeListSkeleton({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => FuncSkeleton(
    label: label,
    child: _SkeletonList(
      carded: false,
      spreadCardOnWide: true,
      rowExtent: (_) => episodeCoverSize.height + episodeRowPadding.vertical,
      row: (context, {required spread}) => _CoverRowBones(
        coverWidth: episodeCoverSize.width,
        coverHeight: episodeCoverSize.height,
        padding: spread ? _spreadPadding(episodeRowPadding) : episodeRowPadding,
        overline: true,
        captionWidths: const [0.3],
      ),
    ),
  );
}

EdgeInsets _spreadPadding(EdgeInsets padding) => EdgeInsets.fromLTRB(
  math.min(padding.left, FuncSpacing.md),
  padding.top,
  math.min(padding.right, FuncSpacing.md),
  padding.bottom,
);

/// Episode row cover and padding, shared with the series page's rows.
const episodeCoverSize = Size(72, 96);
const episodeRowPadding = EdgeInsets.symmetric(
  horizontal: FuncSpacing.lg,
  vertical: FuncSpacing.sm,
);

class UserListSkeleton extends StatelessWidget {
  const UserListSkeleton({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => FuncSkeleton(
    label: label,
    child: _SkeletonList(
      carded: true,
      rowExtent: _userRowExtent,
      row: (context, {required spread}) => const _UserRowBones(),
    ),
  );
}

/// First-load placeholder matching [SpotlightArticleCard] (16:9 cover,
/// two-line title, date) inside a single centered [ContentWidths.article]
/// column.
class SpotlightListSkeleton extends StatelessWidget {
  const SpotlightListSkeleton({super.key, required this.label});

  final String label;

  static const _unboundedRows = 3;

  @override
  Widget build(BuildContext context) => FuncSkeleton(
    label: label,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final theme = Theme.of(context);
        final width = constraints.maxWidth;
        final columnWidth = math.min(ContentWidths.article, width);
        final cardWidth = math.max(0.0, columnWidth - 2 * FuncSpacing.lg);
        final side = (width - cardWidth) / 2;
        final titleHeight =
            (theme.textTheme.titleSmall?.fontSize ?? 14) *
            (theme.textTheme.titleSmall?.height ?? 1.4);
        final dateHeight =
            (theme.textTheme.bodySmall?.fontSize ?? 12) *
            (theme.textTheme.bodySmall?.height ?? 1.3);
        final itemExtent =
            cardWidth * 9 / 16 +
            FuncSpacing.xs +
            2 * titleHeight +
            FuncSpacing.xs +
            dateHeight +
            FuncSpacing.sm +
            FuncSpacing.md;
        final rows = constraints.hasBoundedHeight
            ? math.max(
                1,
                ((constraints.maxHeight - FuncSpacing.md) / itemExtent).ceil(),
              )
            : _unboundedRows;
        return ClipRect(
          child: OverflowBox(
            alignment: Alignment.topCenter,
            maxHeight: double.infinity,
            child: Padding(
              padding: EdgeInsets.fromLTRB(side, FuncSpacing.md, side, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < rows; i++) ...[
                    if (i > 0) const SizedBox(height: FuncSpacing.md),
                    const _SpotlightArticleBones(),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _SpotlightArticleBones extends StatelessWidget {
  const _SpotlightArticleBones();

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AspectRatio(
          aspectRatio: 16 / 9,
          child: SkeletonBone(
            height: double.infinity,
            borderRadius: FuncShape.card,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            IllustCard.textIndent,
            FuncSpacing.xs,
            IllustCard.textIndent,
            FuncSpacing.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FractionallySizedBox(
                widthFactor: 0.85,
                child: SkeletonBone.text(style: textTheme.titleSmall),
              ),
              FractionallySizedBox(
                widthFactor: 0.55,
                child: SkeletonBone.text(style: textTheme.titleSmall),
              ),
              const SizedBox(height: FuncSpacing.xs),
              FractionallySizedBox(
                widthFactor: 0.32,
                child: SkeletonBone.text(style: textTheme.bodySmall),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The card margin every list row uses.
const _cardMargin = EdgeInsets.symmetric(
  horizontal: FuncSpacing.md,
  vertical: FuncSpacing.sm,
);

/// Outer margin matching wide `EntityRow` spread cards.
const _spreadCardMargin = EdgeInsets.symmetric(
  horizontal: FuncSpacing.sm,
  vertical: FuncSpacing.xs,
);

const _novelCoverWidth = 68.0;
const _novelCoverHeight = 88.0;

/// Novel row padding, as `NovelEntry` sets it.
const _novelRowPadding = EdgeInsets.symmetric(
  horizontal: FuncSpacing.lg,
  vertical: FuncSpacing.md,
);

/// Novel row height: the cover plus the row padding.
const _novelRowExtent = _novelCoverHeight + 2 * FuncSpacing.md;

/// User row height in a card column [width] wide: the header, the row of
/// three square works and the padding, plus the card margin.
double _userRowExtent(double width) {
  final inner = width - _cardMargin.horizontal - 2 * FuncSpacing.md;
  final work = (inner - 2 * FuncSpacing.xs) / 3;
  return _avatarDiameter +
      FuncSpacing.md +
      work +
      2 * FuncSpacing.md +
      _cardMargin.vertical;
}

const _avatarDiameter = 48.0;
const _followButtonWidth = 96.0;
const _followButtonHeight = 36.0;

/// Rows of skeletons filling the available height; an unbounded height gets
/// three rows.
class _SkeletonList extends StatelessWidget {
  const _SkeletonList({
    required this.carded,
    this.spreadCardOnWide = false,
    required this.rowExtent,
    required this.row,
  });

  /// Whether each row sits on a card, as the user rows do.
  final bool carded;

  /// Whether multi-column layouts wrap rows in a tonal card matching
  /// `EntityRow`'s spread presentation.
  final bool spreadCardOnWide;

  /// A row's height for a column of the given width.
  final double Function(double columnWidth) rowExtent;
  final Widget Function(BuildContext context, {required bool spread}) row;

  static const _unboundedRows = 3;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // Rows lay out in [CardColumns], as the card list they stand in for.
      final columns = CardColumns.of(constraints.maxWidth);
      final spread = spreadCardOnWide && columns > 1;
      final extent =
          rowExtent(constraints.maxWidth / columns) +
          (spread ? _spreadCardMargin.vertical : 0.0);
      final rows = constraints.hasBoundedHeight
          ? math.max(1, (constraints.maxHeight / extent).ceil())
          : _unboundedRows;
      final spreadColor = Theme.of(context).colorScheme.surfaceContainerLow;
      Widget cell(BuildContext context) {
        final child = row(context, spread: spread);
        if (carded) return Card(margin: _cardMargin, child: child);
        if (spread) {
          return Padding(
            padding: _spreadCardMargin,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: spreadColor,
                shape: const RoundedSuperellipseBorder(
                  borderRadius: FuncShape.card,
                ),
              ),
              child: child,
            ),
          );
        }
        return child;
      }

      return ClipRect(
        child: OverflowBox(
          alignment: Alignment.topCenter,
          maxHeight: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < rows; i++)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var column = 0; column < columns; column++)
                      Expanded(child: cell(context)),
                  ],
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// A cover with a column of text bones beside it, padded like the
/// full-bleed `EntityRow` it stands in for.
class _CoverRowBones extends StatelessWidget {
  const _CoverRowBones({
    required this.coverWidth,
    required this.coverHeight,
    required this.padding,
    required this.overline,
    required this.captionWidths,
  });

  final double coverWidth;
  final double coverHeight;
  final EdgeInsets padding;

  /// Whether a label sits above the title (the episode number).
  final bool overline;

  /// One caption bone per secondary line, as fractions of the text column.
  final List<double> captionWidths;

  /// Width of the overline bone, as a fraction of the text column.
  static const _overlineWidth = 0.2;

  @override
  Widget build(BuildContext context) {
    final tokens = FuncSemanticTokens.of(context);
    final titleStyle = DefaultTextStyle.of(
      context,
    ).style.copyWith(fontWeight: FontWeight.w600);
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SkeletonBone(
            width: coverWidth,
            height: coverHeight,
            borderRadius: FuncShape.cover,
          ),
          const SizedBox(width: FuncSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (overline) ...[
                  FractionallySizedBox(
                    widthFactor: _overlineWidth,
                    child: SkeletonBone.text(
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ),
                  const SizedBox(height: FuncSpacing.xxs),
                ],
                SkeletonBone.text(style: titleStyle),
                for (final width in captionWidths) ...[
                  const SizedBox(height: FuncSpacing.xs),
                  FractionallySizedBox(
                    widthFactor: width,
                    child: SkeletonBone.text(style: tokens.caption),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _UserRowBones extends StatelessWidget {
  const _UserRowBones();

  @override
  Widget build(BuildContext context) {
    final tokens = FuncSemanticTokens.of(context);
    return Padding(
      padding: const EdgeInsets.all(FuncSpacing.md),
      child: Column(
        children: [
          Row(
            children: [
              const SkeletonBone.circle(diameter: _avatarDiameter),
              const SizedBox(width: FuncSpacing.lg + FuncSpacing.xs),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FractionallySizedBox(
                      widthFactor: 0.56,
                      child: SkeletonBone.text(style: tokens.title),
                    ),
                    FractionallySizedBox(
                      widthFactor: 0.38,
                      child: SkeletonBone.text(style: tokens.caption),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: FuncSpacing.sm),
              const SkeletonBone(
                width: _followButtonWidth,
                height: _followButtonHeight,
                borderRadius: FuncShape.pill,
              ),
            ],
          ),
          const SizedBox(height: FuncSpacing.md),
          Row(
            children: [
              for (var i = 0; i < 3; i++) ...[
                if (i > 0) const SizedBox(width: FuncSpacing.xs),
                const Expanded(
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: SkeletonBone(
                      height: double.infinity,
                      borderRadius: FuncShape.cover,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
