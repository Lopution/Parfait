import 'package:flutter/gestures.dart' show kPrimaryButton, kTouchSlop;
import 'package:flutter/rendering.dart'
    show BoxHitTestEntry, BoxHitTestResult, HitTestEntry, RenderProxyBox;
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/format/app_format.dart';
import '../../app/icons/app_icons.dart';
import '../../app/layout/input_modality.dart';
import '../../app/motion/motion_tokens.dart';
import '../../app/navigation/home_shell_metrics.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/pixiv_image.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/entity_row.dart';
import '../../app/widgets/feed/feed_selection.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/selectable_tile.dart';
import '../../core/entity/illust_entity.dart';
import '../../core/entity/illust_store.dart';
import '../../core/history/history_models.dart';
import '../../core/novel/novel_entity.dart';
import '../../core/novel/novel_store.dart';

/// One grid tile in [HistoryPage], wrapping live store cards or snapshot
/// fallbacks with selection and desktop Ctrl/Cmd+Click handling.
class HistoryEntry extends ConsumerWidget {
  const HistoryEntry({
    super.key,
    required this.record,
    required this.recordKey,
    required this.managing,
    required this.selected,
    required this.onToggle,
    required this.onEnterManaging,
  });

  final HistoryRecord record;

  /// The encoded feed key (content type in the high bits) — selection
  /// tracks records by it, so an illust and a novel sharing a numeric id
  /// never collide.
  final int recordKey;
  final bool managing;
  final bool selected;
  final ValueChanged<int> onToggle;
  final ValueChanged<int> onEnterManaging;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Known-illust cells render the shared IllustCard; its own long-press
    // would open the card action sheet, but in history the gesture is the
    // selection-mode entry/toggle, so the page supplies the callback.
    final longPress = managing
        ? () => onToggle(recordKey)
        : () => onEnterManaging(recordKey);
    final child = switch (record.contentType) {
      HistoryContentType.illust => _IllustHistoryEntry(
        record: record,
        entity: ref.watch(illustStoreProvider).get(record.contentId),
        onLongPress: longPress,
      ),
      HistoryContentType.novel => _NovelHistoryEntry(
        record: record,
        entity: ref.watch(
          novelStoreProvider.select((store) => store[record.contentId]),
        ),
      ),
    };
    return _CtrlClickInterceptor(
      touchSlop:
          MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ?? kTouchSlop,
      shouldIntercept: () {
        if (managing) return false;
        final modality =
            InputModalityScope.maybeOf(context) ??
            defaultInputModalityFor(ParfaitTheme.of(context).platform);
        if (modality != InputModality.pointer) return false;
        final kbd = HardwareKeyboard.instance;
        return kbd.isControlPressed || kbd.isMetaPressed;
      },
      onTap: () => onEnterManaging(recordKey),
      child: SelectableTile(
        managing: managing,
        selected: selected,
        onToggle: () => onToggle(recordKey),
        onLongPress: longPress,
        child: child,
      ),
    );
  }
}

/// Intercepts Ctrl/Cmd+Click in pointer mode before the child work card can
/// claim the tap and push a detail route, turning the click into selection
/// mode entry instead.
class _CtrlClickInterceptor extends SingleChildRenderObjectWidget {
  const _CtrlClickInterceptor({
    required this.touchSlop,
    required this.shouldIntercept,
    required this.onTap,
    required super.child,
  });

  final double touchSlop;
  final bool Function() shouldIntercept;
  final VoidCallback onTap;

  @override
  _RenderCtrlClickInterceptor createRenderObject(BuildContext context) =>
      _RenderCtrlClickInterceptor(
        touchSlop: touchSlop,
        shouldIntercept: shouldIntercept,
        onTap: onTap,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCtrlClickInterceptor renderObject,
  ) {
    renderObject
      ..touchSlop = touchSlop
      ..shouldIntercept = shouldIntercept
      ..onTap = onTap;
  }
}

class _RenderCtrlClickInterceptor extends RenderProxyBox {
  _RenderCtrlClickInterceptor({
    required this.touchSlop,
    required this.shouldIntercept,
    required this.onTap,
  });

  double touchSlop;
  bool Function() shouldIntercept;
  VoidCallback onTap;
  int? _activePointer;
  Offset? _downPosition;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    if (shouldIntercept()) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return super.hitTest(result, position: position);
  }

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    if (event is PointerDownEvent &&
        (event.buttons & kPrimaryButton) != 0 &&
        shouldIntercept()) {
      _activePointer = event.pointer;
      _downPosition = event.position;
    } else if (event is PointerUpEvent && event.pointer == _activePointer) {
      final down = _downPosition;
      _activePointer = null;
      _downPosition = null;
      if (down != null && (event.position - down).distance <= touchSlop) {
        onTap();
      }
    } else if (event is PointerCancelEvent && event.pointer == _activePointer) {
      _activePointer = null;
      _downPosition = null;
    }
  }
}

/// The history page's own Hero scope (TRANS-07): a work seen lately is
/// often on a feed still mounted in another branch.
const _heroScope = 'history';

class _IllustHistoryEntry extends StatelessWidget {
  const _IllustHistoryEntry({
    required this.record,
    required this.entity,
    required this.onLongPress,
  });

  final HistoryRecord record;
  final IllustEntity? entity;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final entity = this.entity;
    if (entity != null) {
      // Shared object contract: the card consumes FeedItemExtent for its
      // preview height and carries the visit date in the meta slot.
      return IllustCard(
        entity: entity,
        heroScope: _heroScope,
        meta: EntityMetaText(AppFormat.relative(context, record.lastViewedAt)),
        onLongPress: onLongPress,
      );
    }
    return _HistorySnapshotTile(
      title: record.snapshot.title,
      author: record.snapshot.authorName,
      coverUrl: record.snapshot.coverUrl,
      lastViewedAt: record.lastViewedAt,
      placeholderIcon: AppIcons.illust,
      onTap: () => openIllust(context, record.contentId, heroScope: _heroScope),
    );
  }
}

class _NovelHistoryEntry extends StatelessWidget {
  const _NovelHistoryEntry({required this.record, required this.entity});

  final HistoryRecord record;
  final NovelEntity? entity;

  @override
  Widget build(BuildContext context) => _HistorySnapshotTile(
    title: entity?.title ?? record.snapshot.title,
    author: entity?.user.name ?? record.snapshot.authorName,
    coverUrl: entity?.coverImageUrl ?? record.snapshot.coverUrl,
    lastViewedAt: record.lastViewedAt,
    placeholderIcon: AppIcons.novel,
    badgeIcon: AppIcons.novel,
    onTap: () => openNovel(context, record.contentId),
  );
}

/// A history cell's title, under the cover.
const _titlePadding = EdgeInsets.fromLTRB(
  IllustCard.textIndent,
  ParfaitSpacing.sm,
  IllustCard.textIndent,
  0,
);

/// A history cell's author and date lines.
const _linePadding = EdgeInsets.symmetric(horizontal: IllustCard.textIndent);

/// Snapshot/novel cell laid out beside [IllustCard]: flat borderless cover,
/// single steady highlight (MOTION-06), and unified semantics (LAYOUT-13).
class _HistorySnapshotTile extends StatelessWidget {
  const _HistorySnapshotTile({
    required this.title,
    required this.author,
    required this.coverUrl,
    required this.lastViewedAt,
    required this.placeholderIcon,
    required this.onTap,
    this.badgeIcon,
  });

  final String title;
  final String author;
  final String? coverUrl;
  final DateTime lastViewedAt;
  final IconData placeholderIcon;
  final IconData? badgeIcon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final cover = AspectRatio(
      aspectRatio: 1,
      child: ClipRSuperellipse(
        borderRadius: ParfaitShape.artwork,
        child: coverUrl == null
            ? ColoredBox(
                color: theme.colors.surfaces.inset,
                child: Icon(placeholderIcon, size: 42),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth.isFinite
                      ? constraints.maxWidth
                      : HomeShellChrome.contentSizeOf(context).width / 2;
                  return PixivImage.feed(
                    coverUrl!,
                    layoutWidth: width,
                    decodeWidth: PixivImage.feedDecodeWidthOf(context, width),
                  );
                },
              ),
      ),
    );
    final Widget coverWithBadge;
    if (badgeIcon == null) {
      coverWithBadge = cover;
    } else {
      final occupied = FeedSelectionCornerScope.topStartOccupiedOf(context);
      final (d, c) = MotionTokens.springCurve(
        context,
        MotionSpring.spatialFast,
      );
      coverWithBadge = Stack(
        children: [
          cover,
          AnimatedPositionedDirectional(
            start: occupied ? 38 : 7,
            top: 7,
            duration: d,
            curve: c,
            child: EntityBadge(icon: badgeIcon),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          container: true,
          button: true,
          image: true,
          label: '$title, $author',
          onTap: onTap,
          child: ExcludeSemantics(
            child: ParfaitTappable(
              borderRadius: ParfaitShape.artwork,
              onTap: onTap,
              semanticButton: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  coverWithBadge,
                  Padding(
                    padding: _titlePadding,
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.labelLarge.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Padding(
                    padding: _linePadding,
                    child: Text(
                      author,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: _linePadding,
          child: EntityMetaText(AppFormat.relative(context, lastViewedAt)),
        ),
      ],
    );
  }
}
