import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../motion/motion_tokens.dart';
import '../navigation/home_shell_metrics.dart';
import '../widgets/feed/feed_item_cache.dart';
import '../widgets/feed/feed_text_warmup.dart';
import 'sliver_cache_ramp.dart';
import 'sliver_width_builder.dart';
import 'window_layout_spec.dart';

/// Card lists (novels, users, series episodes) put their cards side by side
/// on wide surfaces instead of stretching one row across the window: a
/// column per [minColumnWidth], at most [maxColumns].
abstract final class CardColumns {
  /// Narrowest a card column gets before the list drops to fewer columns.
  static const double minColumnWidth = 400;

  static const int maxColumns = 3;

  /// Columns for a list [width] wide.
  static int of(double width) =>
      (width / minColumnWidth).floor().clamp(1, maxColumns);

  /// Rows needed for [count] cards in [columns] columns.
  static int rowCount(int count, int columns) =>
      (count + columns - 1) ~/ columns;
}

/// The column count of the cell a card is laid out in. A row inside a
/// several-column list reads it to spread its facts across the cell
/// instead of stacking them in the narrow leading text column.
class CardCellScope extends InheritedWidget {
  const CardCellScope({super.key, required this.columns, required super.child});

  final int columns;

  /// The enclosing cell's columns; 1 outside a card list or in a
  /// single-column one.
  static int columnsOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CardCellScope>()?.columns ?? 1;

  @override
  bool updateShouldNotify(CardCellScope oldWidget) =>
      oldWidget.columns != columns;
}

/// Row [row] of a [columns]-wide card list: the cards side by side, top
/// aligned; a short last row keeps its cards at column width. Each row is
/// a [TickerPartition].
class CardRow extends StatelessWidget {
  const CardRow({
    super.key,
    required this.row,
    required this.columns,
    required this.count,
    required this.itemBuilder,
  });

  final int row;
  final int columns;
  final int count;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    return TickerPartition(
      child: columns == 1
          ? itemBuilder(context, row)
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var column = 0; column < columns; column++)
                  Expanded(
                    child: row * columns + column < count
                        ? CardCellScope(
                            columns: columns,
                            child: itemBuilder(context, row * columns + column),
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
    );
  }
}

/// A sliver list of [itemCount] cards laid out in [CardColumns] by the
/// sliver's own width.
class SliverCardList extends StatefulWidget {
  const SliverCardList({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.warmTexts,
    this.firstId,
    this.items,
    this.itemDeps,
  }) : assert(items == null || items.length == itemCount);

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// The entity behind each card. A built card is reused while its entity
  /// is the same instance and [itemDeps] stay equal ([FeedItemCache]).
  final List<Object>? items;

  /// Everything else [itemBuilder] reads, for [items].
  final Object? itemDeps;

  /// The text lines of the card at an index, as the card lays them out
  /// (`NovelEntry.warmTexts`). The lines of the cards just past the built
  /// ones are laid out between frames before those cards are built
  /// ([FeedTextWindow]).
  final WarmTexts? warmTexts;

  /// The first card's id, for [warmTexts]: a different one is a refreshed
  /// feed, whose lines are laid out from the start again.
  final Object? firstId;

  @override
  State<SliverCardList> createState() => _SliverCardListState();
}

class _SliverCardListState extends State<SliverCardList> with TickerModeWatch {
  final _warmup = FeedTextWindow();
  final _cards = FeedItemCache();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _warmup.setActive(tickersEnabled);
  }

  @override
  void didChangeTickerMode(bool enabled) {
    _warmup.setActive(enabled);
  }

  @override
  void dispose() {
    _warmup.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final warmTexts = widget.warmTexts;
    if (warmTexts != null) {
      _warmup.update(
        context,
        count: widget.itemCount,
        head: widget.firstId,
        texts: warmTexts,
      );
    }
    _cards.update(widget.items, widget.itemDeps);
    final rail = HomeShellChrome.maybeOf(context)?.railExtent ?? 0.0;
    final leftOrigin = Directionality.of(context) == TextDirection.ltr
        ? rail
        : 0.0;
    final windowSpec = WindowLayoutSpec.of(context);
    return SliverWidthBuilder(
      builder: (context, width) {
        final bookSplit = windowSpec.bookSplitFor(
          width,
          leftOrigin: leftOrigin,
        );
        if (bookSplit != null) {
          final leftCols = CardColumns.of(bookSplit.leftWidth);
          final rightCols = CardColumns.of(bookSplit.rightWidth);
          final columns = leftCols + rightCols;
          return SliverCacheRamp(
            sliver: SliverList.builder(
              itemCount: CardColumns.rowCount(widget.itemCount, columns),
              itemBuilder: (context, row) {
                if (warmTexts != null) {
                  final last =
                      math.min((row + 1) * columns, widget.itemCount) - 1;
                  _warmup.built(context, last);
                }
                final start = row * columns;
                Widget buildWing(int offset, int wingCols) => Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var c = 0; c < wingCols; c++)
                      Expanded(
                        child: start + offset + c < widget.itemCount
                            ? CardCellScope(
                                columns: columns,
                                child: TickerPartition(
                                  child: _cards.build(
                                    context,
                                    start + offset + c,
                                    widget.itemBuilder,
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                  ],
                );
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: bookSplit.leftWidth,
                      child: buildWing(0, leftCols),
                    ),
                    if (bookSplit.hingeGap > 0)
                      SizedBox(width: bookSplit.hingeGap),
                    Expanded(child: buildWing(leftCols, rightCols)),
                  ],
                );
              },
            ),
          );
        }
        final columns = CardColumns.of(width);
        return SliverCacheRamp(
          sliver: SliverList.builder(
            itemCount: CardColumns.rowCount(widget.itemCount, columns),
            itemBuilder: (context, row) {
              if (warmTexts != null) {
                final last =
                    math.min((row + 1) * columns, widget.itemCount) - 1;
                _warmup.built(context, last);
              }
              return CardRow(
                row: row,
                columns: columns,
                count: widget.itemCount,
                itemBuilder: (context, index) =>
                    _cards.build(context, index, widget.itemBuilder),
              );
            },
          ),
        );
      },
    );
  }
}
