import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';

import '../../../core/entity/illust_entity.dart';
import '../../../core/image/image_worker.dart';
import '../../../core/image/image_worker_providers.dart';
import '../../../core/mute/mute_models.dart';
import '../../../core/mute/mute_store.dart';
import '../../../core/settings/app_settings.dart';
import '../../../core/settings/settings_controller.dart';
import '../../layout/app_breakpoints.dart';
import '../../layout/form_factor.dart';
import '../../layout/input_modality.dart';
import '../../layout/sliver_cache_ramp.dart';
import '../../layout/sliver_width_builder.dart';
import '../../layout/window_layout_spec.dart';
import '../../motion/motion_tokens.dart';
import '../../navigation/home_shell_metrics.dart';
import '../../pixiv_image.dart';
import '../../ui/ui.dart';
import 'desktop_inspector_scope.dart';
import 'feed_item_cache.dart';
import 'feed_selection.dart';
import 'feed_text_warmup.dart';
import 'illust_card_layout.dart';
import 'illust_pager_source.dart';

/// How far beyond the viewport feed children are built and start resolving
/// their images.
///
/// A viewport multiplier keeps the look-ahead proportional to the device:
/// half a screen ahead is roughly two masonry rows, enough for a card's
/// request+decode to start before it is exposed without keeping a full
/// extra screen of image work alive during a fling.
const ScrollCacheExtent kFeedCacheExtent = ScrollCacheExtent.viewport(0.5);

typedef BookSplitColumns = ({
  double leftWidth,
  double hingeGap,
  EdgeInsets leftPad,
  EdgeInsets rightPad,
  int leftCols,
  int rightCols,
  double leftColWidth,
  double rightColWidth,
});

/// Computes split-column widths and seam padding for book-posture foldable
/// masonry grids and skeletons so cards and bones align pixel-for-pixel.
BookSplitColumns resolveBookSplitColumns(
  BuildContext context, {
  required BookHingeSplit split,
  required EdgeInsets pad,
  required double crossAxisSpacing,
  required FeedDensity density,
}) {
  final seamPad = crossAxisSpacing / 2;
  final leftPad = EdgeInsets.fromLTRB(pad.left, pad.top, seamPad, pad.bottom);
  final rightPad = EdgeInsets.fromLTRB(seamPad, pad.top, pad.right, pad.bottom);
  final leftInner = split.leftWidth - leftPad.horizontal;
  final rightInner = split.rightWidth - rightPad.horizontal;
  double colWidth(double inner, int cols) =>
      (inner - (cols - 1) * crossAxisSpacing) / cols;
  final leftCols = math.max(
    1,
    illustColumnsForContext(context, leftInner, density),
  );
  final rightCols = math.max(
    1,
    illustColumnsForContext(context, rightInner, density),
  );
  return (
    leftWidth: split.leftWidth,
    hingeGap: split.hingeGap,
    leftPad: leftPad,
    rightPad: rightPad,
    leftCols: leftCols,
    rightCols: rightCols,
    leftColWidth: colWidth(leftInner, leftCols),
    rightColWidth: colWidth(rightInner, rightCols),
  );
}

/// Grid-wide card dependencies hoisted once above [SliverMasonryGrid] so
/// [IllustCard] avoids per-card Riverpod subscriptions and redundant lookups.
typedef FeedCardEnv = ({
  PreviewQuality quality,
  EffectiveMutes mutes,
  bool isPointer,
  ValueListenable<int?>? inspectorId,
  ValueChanged<DesktopInspectorTarget>? onInspect,
  bool hasSelectionContainer,
  FeedSelectionController? selection,
  TextStyle titleStyle,
  TextStyle authorStyle,
  Color placeholderColor,
  ImageWorker worker,
});

/// Resolved column geometry and [FeedCardEnv] published once by [IllustFeedGrid].
class FeedItemExtent extends InheritedWidget {
  const FeedItemExtent({
    super.key,
    required this.width,
    this.heightRatio,
    this.decodeWidth,
    this.env,
    this.extentMetrics,
    required super.child,
  });

  final double width;
  final double? heightRatio;
  final int? decodeWidth;
  final FeedCardEnv? env;
  final IllustCardExtentMetrics? extentMetrics;

  static FeedItemExtent? maybeScopeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FeedItemExtent>();
  static double? maybeOf(BuildContext context) => maybeScopeOf(context)?.width;
  static double? maybeHeightRatioOf(BuildContext context) =>
      maybeScopeOf(context)?.heightRatio;

  @override
  bool updateShouldNotify(FeedItemExtent oldWidget) =>
      width != oldWidget.width ||
      heightRatio != oldWidget.heightRatio ||
      decodeWidth != oldWidget.decodeWidth ||
      env != oldWidget.env ||
      extentMetrics != oldWidget.extentMetrics;
}

/// The narrowest card and the fewest columns at each density: a phone
/// fits three, two or one, and wider layouts add columns in proportion.
int _columnsFor(double extent, FeedDensity density, {bool wide = false}) {
  final (minExtent, minCols) = switch (density) {
    FeedDensity.compact => (wide ? 176.0 : 120.0, 3),
    FeedDensity.standard => (wide ? 204.0 : 180.0, 2),
    FeedDensity.comfortable => (wide ? 268.0 : 360.0, 1),
  };
  return extent <= 0
      ? minCols
      : math.max(minCols, (extent / minExtent).floor());
}

/// Column count for a masonry grid with the given cross-axis extent at
/// [density].
int illustColumnsFor(double crossAxisExtent, FeedDensity density) =>
    _columnsFor(crossAxisExtent, density);

/// Column count for a masonry grid with the given cross-axis extent at
/// [density]. Wide viewports (`>= AppBreakpoints.expanded`, 840dp) and PC
/// surfaces use wider card extents so large tablets and desktops avoid cramped
/// 10-column strips, while phone/medium widths keep [illustColumnsFor].
int illustColumnsForContext(
  BuildContext context,
  double crossAxisExtent,
  FeedDensity density,
) => _columnsFor(
  crossAxisExtent,
  density,
  wide:
      FormFactor.of(context) == FormFactor.pc ||
      crossAxisExtent >= AppBreakpoints.expanded,
);

/// Shared masonry sliver used by every feed (recommended, ranking, new,
/// search, history, profile, related). Column count derives from the actual
/// cross-axis extent the sliver receives — under the wide NavigationRail the
/// content width is smaller than the window, so reading `MediaQuery` here
/// would over-count columns.
class IllustFeedGrid extends ConsumerStatefulWidget {
  /// Default layout spacing and padding shared by masonry feeds.
  static const defaultPadding = EdgeInsets.fromLTRB(
    ParfaitSpacing.lg - ParfaitSpacing.xxs,
    ParfaitSpacing.md,
    ParfaitSpacing.lg - ParfaitSpacing.xxs,
    0,
  );
  static const defaultMainAxisSpacing = 12.0;
  static const defaultCrossAxisSpacing = 12.0;

  const IllustFeedGrid({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.padding = defaultPadding,
    this.mainAxisSpacing = defaultMainAxisSpacing,
    this.crossAxisSpacing = defaultCrossAxisSpacing,
    this.itemIds,
    this.pagerLoadMore,
    this.warmTexts,
    this.items,
    this.itemDeps,
    this.leadingSliverItemCount = 0,
    this.leadingSliverBuilder,
    this.exactIllustExtent = false,
    this.illustRank,
  }) : assert(items == null || items.length == itemCount),
       assert(
         !exactIllustExtent || items is List<IllustEntity>,
         'exactIllustExtent requires items to be a List<IllustEntity>',
       );

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsetsGeometry padding;
  final double mainAxisSpacing;
  final double crossAxisSpacing;

  /// Number of leading items handed to [leadingSliverBuilder] (for example,
  /// the `#01-#03` ranking podium) while still sharing this grid's pager,
  /// selection scope, item cache, and text warmup.
  final int leadingSliverItemCount;

  /// Optional leading sliver rendered ahead of the masonry body on non-book
  /// viewports when [itemCount] >= [leadingSliverItemCount].
  final Widget Function(
    BuildContext context,
    double crossAxisExtent,
    EdgeInsets resolvedPadding,
    Widget Function(int index, double width, {double? heightRatio}) buildItem,
  )?
  leadingSliverBuilder;

  /// Stable entity ids aligned with [itemBuilder]'s index order.
  final List<int>? itemIds;

  /// Feed's next-page hook for the work-to-work detail pager: swiping
  /// near the list end calls it, so the paged detail keeps growing instead
  /// of stopping at the loaded edge. Finite lists
  /// leave it null.
  final VoidCallback? pagerLoadMore;

  /// The text lines of the card at an index, as the card lays them out
  /// (`IllustCard.warmTexts`). The lines of the cards just past the built
  /// ones are laid out between frames before those cards are built
  /// ([FeedTextWindow]).
  final WarmTexts? warmTexts;

  /// The entity behind each card. A built card is reused while its entity
  /// is the same instance and [itemDeps] stay equal ([FeedItemCache]).
  final List<Object>? items;

  /// Everything else [itemBuilder] reads, for [items].
  final Object? itemDeps;

  /// When true, [items] is a `List<IllustEntity>` rendered as bare
  /// `IllustCard`s (no `meta`, no height-animating wrapper such as
  /// `Removable`), so [SliverMasonryGrid.mainAxisExtentBuilder] places every
  /// card in O(1) arithmetic without building offscreen widgets.
  final bool exactIllustExtent;

  /// Optional 1-based rank for `sourceIndex` when [exactIllustExtent] is true
  /// (e.g., ranking feeds).
  final int? Function(int index)? illustRank;

  @override
  ConsumerState<IllustFeedGrid> createState() => _IllustFeedGridState();
}

class _IllustFeedGridState extends ConsumerState<IllustFeedGrid>
    with TickerModeWatch {
  /// Work ids + next-page hook for the detail pager. Never disposed by the
  /// grid: a pushed detail route still holds it — its lifetime is the
  /// route's, not the widget's.
  final _pagerSource = IllustPagerSource();

  final _warmup = FeedTextWindow();
  final _cards = FeedItemCache();
  List<Object>? _lastSyncedItems;
  FeedSelectionController? _lastSyncedSelection;
  Object? _extentMetricsKey;
  IllustCardExtentMetrics? _extentMetrics;

  static bool _sameObjectList(List<Object>? a, List<Object> b) {
    if (identical(a, b)) return true;
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    _pagerSource
      ..onNearEnd = widget.pagerLoadMore
      ..update(widget.itemIds ?? const []);
  }

  @override
  void didUpdateWidget(covariant IllustFeedGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    _pagerSource
      ..onNearEnd = widget.pagerLoadMore
      ..update(widget.itemIds ?? const []);
  }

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
        head: widget.itemIds?.firstOrNull,
        texts: warmTexts,
      );
    }
    _cards.update(widget.items, widget.itemDeps);
    final selection = FeedSelectionScope.maybeOf(context);
    if (selection != null && widget.items != null) {
      if (!identical(selection, _lastSyncedSelection) ||
          !_sameObjectList(_lastSyncedItems, widget.items!)) {
        _lastSyncedItems = widget.items;
        _lastSyncedSelection = selection;
        selection.syncItems([
          for (final item in widget.items!)
            if (item is IllustEntity) item,
        ]);
      }
    } else {
      _lastSyncedItems = null;
      _lastSyncedSelection = null;
    }
    final density = ref.watch(feedDensityProvider);
    final theme = ParfaitTheme.of(context);
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context);
    final inspector = DesktopInspectorScope.watchOf(context);
    final cardEnv = (
      quality: ref.watch(previewQualityProvider),
      mutes: ref.watch(effectiveMutesProvider),
      isPointer: isPointerInput(context),
      inspectorId: inspector?.selectedId,
      onInspect: inspector?.onInspect,
      hasSelectionContainer: SelectionContainer.maybeOf(context) != null,
      selection: selection,
      titleStyle: theme.typography.labelLarge.copyWith(
        fontWeight: FontWeight.bold,
      ),
      authorStyle: theme.typography.bodySmall,
      placeholderColor: theme.colors.surfaces.inset,
      worker: ref.watch(imageWorkerProvider),
    );
    final direction = Directionality.of(context);
    final illustEntities = widget.exactIllustExtent
        ? widget.items as List<IllustEntity>?
        : null;
    IllustCardExtentMetrics? extentMetrics;
    if (illustEntities != null) {
      final textScaler = MediaQuery.textScalerOf(context);
      final heightBehavior = DefaultTextHeightBehavior.maybeOf(context);
      final defaultStyle = DefaultTextStyle.of(context).style;
      final appLocale = Localizations.maybeLocaleOf(context);
      final includeRank = widget.illustRank != null;
      final metricsKey = (
        cardEnv.titleStyle,
        cardEnv.authorStyle,
        includeRank ? theme.typography.rank : null,
        includeRank ? theme.typography.rankPodium : null,
        defaultStyle,
        appLocale,
        textScaler,
        direction,
        heightBehavior,
      );
      if (_extentMetricsKey != metricsKey || _extentMetrics == null) {
        _extentMetricsKey = metricsKey;
        _extentMetrics = IllustCardExtentMetrics.measure(
          context,
          titleStyle: cardEnv.titleStyle,
          authorStyle: cardEnv.authorStyle,
          rankStyle: theme.typography.rank,
          rankPodiumStyle: theme.typography.rankPodium,
          includeRank: includeRank,
        );
      }
      extentMetrics = _extentMetrics;
    }
    final pad = widget.padding.resolve(direction);
    final horizontal = pad.horizontal;
    final rail = HomeShellChrome.maybeOf(context)?.railExtent ?? 0.0;
    final leftOrigin = direction == TextDirection.ltr ? rail : 0.0;
    final windowSpec = WindowLayoutSpec.of(context);

    Widget wrapExtent(
      double w,
      Widget c, {
      double? heightRatio,
      IllustCardExtentMetrics? metrics,
    }) => FeedItemExtent(
      width: w,
      heightRatio: heightRatio,
      decodeWidth: PixivImage.feedDecodeWidthFor(w, devicePixelRatio: dpr),
      env: cardEnv,
      extentMetrics: metrics,
      child: c,
    );

    Widget buildItem(
      BuildContext context,
      int index,
      double width, {
      double? heightRatio,
      bool provideExtent = false,
    }) {
      if (widget.warmTexts != null) _warmup.built(context, index);
      final rawItem = widget.items?.elementAtOrNull(index);
      final entityId =
          widget.itemIds?.elementAtOrNull(index) ??
          (rawItem is IllustEntity ? rawItem.id : null);
      final id = entityId ?? index;
      Widget card = _cards.build(context, index, widget.itemBuilder);
      if (selection != null &&
          windowSpec.windowSize.width >= AppBreakpoints.medium &&
          entityId != null) {
        card = FeedSelectableCardDecorator(entityId: entityId, child: card);
      }
      // Keep the widget returned to SliverChildBuilderDelegate unkeyed
      // (FEED-04) and key the inner card subtree by entity ID instead.
      final partitioned = TickerPartition(
        child: KeyedSubtree(key: ValueKey(id), child: card),
      );
      return provideExtent || heightRatio != null
          ? wrapExtent(width, partitioned, heightRatio: heightRatio)
          : partitioned;
    }

    Widget buildMasonry(
      int columns,
      double columnWidth,
      EdgeInsets resolvedPadding,
      int count,
      int Function(int) sourceIndex,
    ) {
      final decodeW = PixivImage.feedDecodeWidthFor(
        columnWidth,
        devicePixelRatio: dpr,
      );
      final metrics = extentMetrics;
      final rankOf = widget.illustRank;
      final double? Function(int, double)? extentBuilder =
          illustEntities != null && metrics != null
          ? (i, _) {
              if (i < 0 || i >= count) return null;
              final srcIdx = sourceIndex(i);
              return metrics.extentFor(
                illustEntities[srcIdx],
                width: columnWidth,
                decodeWidth: decodeW,
                quality: cardEnv.quality,
                rank: rankOf?.call(srcIdx),
              );
            }
          : null;
      return SliverPadding(
        padding: resolvedPadding,
        sliver: SliverCacheRamp(
          // Publish column width & shared card dependencies once above the grid.
          // Keep the sliver mounted across cross-column resizes: 0.9.0 preserves
          // the first visible item anchor via MasonryCache (with
          // mainAxisExtentBuilder, both same-column and cross-column resizes
          // place every card in O(1) math without building offscreen widgets).
          sliver: wrapExtent(
            columnWidth,
            _FeedSliverMasonryGrid(
              gridDelegate: SliverSimpleGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
              ),
              mainAxisSpacing: widget.mainAxisSpacing,
              crossAxisSpacing: widget.crossAxisSpacing,
              mainAxisExtentBuilder: extentBuilder,
              delegate: SliverChildBuilderDelegate(
                (context, i) => buildItem(context, sourceIndex(i), columnWidth),
                childCount: count,
                addAutomaticKeepAlives: false,
              ),
            ),
            metrics: metrics,
          ),
        ),
      );
    }

    return SliverWidthBuilder(
      builder: (context, crossAxisExtent) {
        final bookSplit = windowSpec.bookSplitFor(
          crossAxisExtent,
          leftOrigin: leftOrigin,
        );
        Widget grid;
        if (bookSplit != null) {
          final split = resolveBookSplitColumns(
            context,
            split: bookSplit,
            pad: pad,
            crossAxisSpacing: widget.crossAxisSpacing,
            density: density,
          );
          final totalCols = split.leftCols + split.rightCols;
          final leftIndices = [
            for (var i = 0; i < widget.itemCount; i++)
              if (i % totalCols < split.leftCols) i,
          ];
          final rightIndices = [
            for (var i = 0; i < widget.itemCount; i++)
              if (i % totalCols >= split.leftCols) i,
          ];
          grid = SliverCrossAxisGroup(
            slivers: [
              SliverConstrainedCrossAxis(
                maxExtent: split.leftWidth,
                sliver: buildMasonry(
                  split.leftCols,
                  split.leftColWidth,
                  split.leftPad,
                  leftIndices.length,
                  (i) => leftIndices[i],
                ),
              ),
              if (split.hingeGap > 0)
                SliverConstrainedCrossAxis(
                  maxExtent: split.hingeGap,
                  sliver: const SliverToBoxAdapter(child: SizedBox.shrink()),
                ),
              SliverCrossAxisExpanded(
                flex: 1,
                sliver: buildMasonry(
                  split.rightCols,
                  split.rightColWidth,
                  split.rightPad,
                  rightIndices.length,
                  (i) => rightIndices[i],
                ),
              ),
            ],
          );
        } else {
          final columns = illustColumnsForContext(
            context,
            crossAxisExtent - horizontal,
            density,
          );
          final columnWidth =
              (crossAxisExtent -
                  horizontal -
                  (columns - 1) * widget.crossAxisSpacing) /
              columns;
          final leadingBuilder = widget.leadingSliverBuilder;
          final leadingCount = widget.leadingSliverItemCount;
          if (leadingBuilder != null &&
              leadingCount > 0 &&
              widget.itemCount >= leadingCount) {
            final leadingSliver = leadingBuilder(
              context,
              crossAxisExtent,
              pad,
              (index, width, {heightRatio}) => buildItem(
                context,
                index,
                width,
                heightRatio: heightRatio,
                provideExtent: true,
              ),
            );
            final restCount = widget.itemCount - leadingCount;
            grid = SliverMainAxisGroup(
              slivers: [
                leadingSliver,
                if (restCount > 0)
                  buildMasonry(
                    columns,
                    columnWidth,
                    pad.copyWith(top: widget.mainAxisSpacing),
                    restCount,
                    (i) => leadingCount + i,
                  ),
              ],
            );
          } else {
            grid = buildMasonry(
              columns,
              columnWidth,
              pad,
              widget.itemCount,
              (i) => i,
            );
          }
        }
        // Cards inside a grid with stable ids get the feed's work list as
        // their detail-pager source — tapping one opens the swipeable
        // detail, grids without ids (spotlight rows etc.) leave cards on
        // the single-work route.
        if (widget.itemIds != null) {
          grid = IllustPagerScope(source: _pagerSource, child: grid);
        }
        return grid;
      },
    );
  }
}

class _FeedSliverMasonryGrid extends SliverMasonryGrid {
  const _FeedSliverMasonryGrid({
    required super.delegate,
    required super.gridDelegate,
    super.mainAxisSpacing,
    super.crossAxisSpacing,
    super.mainAxisExtentBuilder,
  });

  @override
  RenderSliverMasonryGrid createRenderObject(BuildContext context) {
    final d = delegate;
    return _RenderFeedSliverMasonryGrid(
      childManager: context as SliverMultiBoxAdaptorElement,
      gridDelegate: gridDelegate,
      mainAxisSpacing: mainAxisSpacing,
      crossAxisSpacing: crossAxisSpacing,
      itemCount: d is SliverChildBuilderDelegate ? d.childCount : null,
      mainAxisExtentBuilder: mainAxisExtentBuilder,
    );
  }
}

/// Drops stale far-away children before [RenderSliverMasonryGrid.performLayout]
/// when jumping far backwards (e.g. deep tap-to-top or scrollbar drag) so
/// `flutter_staggered_grid_view` 0.9.0 jumps directly into its cached range
/// instead of walking every skipped item backwards via
/// `insertAndLayoutLeadingChild`.
class _RenderFeedSliverMasonryGrid extends RenderSliverMasonryGrid {
  _RenderFeedSliverMasonryGrid({
    required super.childManager,
    required super.gridDelegate,
    required super.mainAxisSpacing,
    required super.crossAxisSpacing,
    super.itemCount,
    super.mainAxisExtentBuilder,
  });

  @override
  void performLayout() {
    final first = firstChild;
    if (first != null) {
      final firstOffset = childScrollOffset(first);
      final targetEnd =
          constraints.scrollOffset +
          constraints.cacheOrigin +
          constraints.remainingCacheExtent;
      if (firstOffset != null &&
          firstOffset > targetEnd + constraints.viewportMainAxisExtent) {
        collectGarbage(childCount, 0);
      }
    }
    super.performLayout();
  }
}
