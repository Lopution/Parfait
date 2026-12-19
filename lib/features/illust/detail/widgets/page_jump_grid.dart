import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../../app/pixiv_image.dart';
import '../../../../app/ui/ui.dart';
import '../../../../app/widgets/entity_row.dart' show EntityBadge;
import '../../../../l10n/context.dart';

/// Thumbnail jump grid shared by the detail jump sheet and the fullscreen
/// viewer: about [_cellExtent] per cell, at least [_minColumns] across.
/// The current page carries a primary outline and opens scrolled into view
/// without `shrinkWrap` full-list layout.
class PageJumpGrid extends StatefulWidget {
  const PageJumpGrid({
    super.key,
    required this.count,
    required this.current,
    required this.thumbnailFor,
    required this.onSelected,
    this.keyPrefix = 'jump-page',
    this.activeBorderColor,
  });

  static const double _cellExtent = 96;
  static const int _minColumns = 3;
  static const double _spacing = ParfaitSpacing.sm;
  static const double _padding = ParfaitSpacing.lg;

  /// The grid scrolls past this share of the screen height.
  static const double _maxHeightFactor = 0.6;

  final int count;
  final int current;
  final String Function(int page) thumbnailFor;
  final ValueChanged<int> onSelected;
  final String keyPrefix;

  /// Defaults to `ParfaitTheme.colorsOf(context).accentGraphic`; dark-stage
  /// callers pass `accentFill` so the outline keeps contrast (`THEME-14`).
  final Color? activeBorderColor;

  @override
  State<PageJumpGrid> createState() => _PageJumpGridState();
}

class _PageJumpGridState extends State<PageJumpGrid> {
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.count <= 0) return const SizedBox.shrink();
    final borderColor =
        widget.activeBorderColor ??
        ParfaitTheme.colorsOf(context).accentGraphic;
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = PageJumpGrid._spacing;
        const padding = PageJumpGrid._padding;
        final inner = math.max(0.0, constraints.maxWidth - padding * 2);
        final columns = math.max(
          PageJumpGrid._minColumns,
          ((inner + spacing) / (PageJumpGrid._cellExtent + spacing)).floor(),
        );
        final cell = (inner - spacing * (columns - 1)) / columns;
        final rows = (widget.count / columns).ceil();
        final rowExtent = cell + spacing;
        final contentHeight = rows * rowExtent - spacing + padding * 2;
        final height = math.min(
          contentHeight,
          MediaQuery.sizeOf(context).height * PageJumpGrid._maxHeightFactor,
        );
        // The current page's row opens with one row of context above it.
        final currentRow = widget.current ~/ columns;
        _scroll ??= ScrollController(
          initialScrollOffset: ((currentRow - 1) * rowExtent)
              .clamp(0.0, math.max(0.0, contentHeight - height))
              .toDouble(),
        );
        return SizedBox(
          height: height,
          child: GridView.builder(
            controller: _scroll,
            padding: const EdgeInsets.all(padding),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: spacing,
              crossAxisSpacing: spacing,
            ),
            itemCount: widget.count,
            itemBuilder: (context, page) => _PageThumbnail(
              keyPrefix: widget.keyPrefix,
              page: page,
              count: widget.count,
              url: widget.thumbnailFor(page),
              extent: cell,
              current: page == widget.current,
              activeBorderColor: borderColor,
              onTap: () => widget.onSelected(page),
            ),
          ),
        );
      },
    );
  }
}

class _PageThumbnail extends StatelessWidget {
  const _PageThumbnail({
    required this.keyPrefix,
    required this.page,
    required this.count,
    required this.url,
    required this.extent,
    required this.current,
    required this.activeBorderColor,
    required this.onTap,
  });

  static const double _outline = 2;
  static const double _badgeInset = ParfaitSpacing.xs;

  final String keyPrefix;
  final int page;
  final int count;
  final String url;
  final double extent;
  final bool current;
  final Color activeBorderColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      key: ValueKey('$keyPrefix-$page'),
      container: true,
      button: true,
      selected: current,
      label: context.l10n.viewerPageLabel(page + 1, count),
      onTap: onTap,
      excludeSemantics: true,
      child: ClipRSuperellipse(
        borderRadius: ParfaitShape.artwork,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PixivImage.feed(url, layoutWidth: extent),
            PositionedDirectional(
              start: _badgeInset,
              bottom: _badgeInset,
              child: EntityBadge(label: '${page + 1}'),
            ),
            ParfaitTappable(
              semanticButton: false,
              borderRadius: ParfaitShape.artwork,
              onTap: onTap,
              child: const SizedBox.expand(),
            ),
            if (current)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: ParfaitShape.artwork,
                    border: Border.all(
                      color: activeBorderColor,
                      width: _outline,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
