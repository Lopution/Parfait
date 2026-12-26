import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/motion/hero_transition.dart';
import '../../app/motion/motion_tokens.dart';
import '../../app/navigation/route_animation.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/pixiv_image.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/entity_row.dart' show EntityBadge;
import '../../app/widgets/feed/illust_pager_source.dart'
    show IllustPagerAnchor, IllustPagerScope, IllustPagerSource;
import '../../app/widgets/scroll_edge_fade.dart';
import '../../app/widgets/settings/settings_group.dart';
import '../../core/entity/illust_entity.dart';
import '../../core/entity/illust_store.dart';
import '../../core/history/history_models.dart';
import '../../core/history/history_repository.dart';
import '../../core/platform/app_root_pipeline_owner.dart';
import '../../l10n/context.dart';
import 'me_history_cover_row.dart';

/// The latest history records, newest first. [MeRecentHistory] invalidates it
/// on history writes while visible and defers reloads while offstage/covered.
final meRecentHistoryProvider = FutureProvider.autoDispose<List<HistoryRecord>>(
  (ref) async {
    final accountId = ref.watch(historyAccountIdProvider);
    if (accountId == null) return const [];
    final repository = ref.watch(historyRepositoryProvider);
    final result = await repository.page(
      accountId: accountId,
      limit: MeRecentHistory._count,
    );
    return result.records;
  },
);

/// The works seen last, as a row of covers; "view all" opens the history.
/// Renders a restrained empty-history entry card when empty and [showEmptyCard]
/// is true so users can still reach history.
class MeRecentHistory extends ConsumerStatefulWidget {
  const MeRecentHistory({super.key, this.showEmptyCard = false});

  static const _count = 8;
  static const _cover = 86.0;
  static const _gap = ParfaitSpacing.sm;

  /// The row's own Hero scope (TRANS-07): the same work may sit on a feed
  /// still mounted in another branch.
  static const _heroScope = 'me-history';

  final bool showEmptyCard;

  @override
  ConsumerState<MeRecentHistory> createState() => _MeRecentHistoryState();
}

class _MeRecentHistoryState extends ConsumerState<MeRecentHistory>
    with AutomaticKeepAliveClientMixin, TickerModeWatch {
  @override
  bool get wantKeepAlive => true;

  /// The row's illustrations for the detail pager. Never disposed here: a
  /// pushed detail route still holds it — its lifetime is the route's.
  final _pager = IllustPagerSource();

  /// The covers as shown. Each work viewed moves to the front of the
  /// history, but the row keeps its order while any page is over it (one
  /// opened from it, or from anywhere else), so the image flying back lands
  /// where its cover was when the pager aimed it. Once that page has left,
  /// the row takes the new order, each cover sliding to its place.
  List<HistoryRecord> _shown = const [];

  /// Bumped each time the row takes a new order; [_from] holds where each
  /// cover was then, in places relative to its new one, and [_joined] the
  /// covers that order brought onto the row. A first fill (an empty row
  /// before) slides nothing.
  int _order = 0;
  Map<(HistoryContentType, int), int> _from = const {};
  Set<(HistoryContentType, int)> _joined = const {};

  /// The transitions of the pages over the row: over its own route in the
  /// branch, and over the home shell on the root navigator (the profile,
  /// downloads). The row is covered while either is not dismissed.
  ///
  /// Not TickerMode: the Overlay turns tickers off under any opaque page,
  /// so it cannot tell a page over the row from another tab.
  List<Animation<double>> _covers = const [];
  bool _covered = false;
  bool _historyStale = false;
  bool _flushPostFrame = false;
  bool _waitingMotionForHistory = false;
  StreamSubscription<void>? _historySub;
  late final VoidCallback _onMotionSettledForHistory = _onHistoryMotionSettled;

  /// Whether the open work flew in. One opened without a flight (its work
  /// not in the store yet, no ratio to fly by) takes none back either.
  bool _flies = true;

  @override
  void initState() {
    super.initState();
    ref.listenManual(historyRepositoryProvider, (_, repo) {
      unawaited(_historySub?.cancel());
      _historySub = repo.changes.listen((_) {
        if (!mounted) return;
        _historyStale = true;
        _flushHistory();
      });
    }, fireImmediately: true);
  }

  void _setHistoryMotionWait(bool on) {
    if (_waitingMotionForHistory == on) return;
    (_waitingMotionForHistory = on)
        ? AppRootPipelineOwner.addMotionListener(_onMotionSettledForHistory)
        : AppRootPipelineOwner.removeMotionListener(_onMotionSettledForHistory);
  }

  void _onHistoryMotionSettled() {
    if (AppRootPipelineOwner.isMotionActive) return;
    _setHistoryMotionWait(false);
    _flushHistory(defer: true);
  }

  void _flushHistory({bool defer = false}) {
    if (!_historyStale || !tickersEnabled || _covered) return;
    if (AppRootPipelineOwner.isMotionActive) {
      _setHistoryMotionWait(true);
      return;
    }
    _setHistoryMotionWait(false);
    void run() {
      if (!mounted || !_historyStale) return;
      if (!tickersEnabled || _covered) return;
      if (AppRootPipelineOwner.isMotionActive) {
        _setHistoryMotionWait(true);
        return;
      }
      _historyStale = false;
      ref.invalidate(meRecentHistoryProvider);
    }

    if (!defer) {
      run();
      return;
    }
    if (_flushPostFrame) return;
    _flushPostFrame = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _flushPostFrame = false;
      run();
    });
    if (binding.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      binding.ensureVisualUpdate();
    }
  }

  @override
  void didChangeTickerMode(bool enabled) {
    if (!enabled) {
      _setHistoryMotionWait(false);
      return;
    }
    if (!_covered && _pendingOrderChanges()) {
      setState(() {});
    }
    _flushHistory(defer: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final covers = <Animation<double>>[];
    final seenRoutes = <ModalRoute<dynamic>>{};
    void collect(Route<dynamic>? candidate) {
      if (candidate is! ModalRoute<dynamic> || !seenRoutes.add(candidate)) {
        return;
      }
      final secondary = candidate.secondaryAnimation;
      if (secondary != null && !covers.contains(secondary)) {
        covers.add(secondary);
      }
    }

    collect(RouteAnimationScope.routeOf(context));
    final seenNavigators = <NavigatorState>{};
    var navigator = Navigator.maybeOf(context);
    while (navigator != null && seenNavigators.add(navigator)) {
      final navContext = navigator.context;
      collect(RouteAnimationScope.routeOf(navContext));
      // Navigator.maybeOf(navContext) returns `navigator` itself because
      // `navContext` is its own StatefulElement; use findAncestorStateOfType
      // to step strictly above it toward the root Navigator.
      navigator = navContext.findAncestorStateOfType<NavigatorState>();
    }
    if (!listEquals(covers, _covers)) {
      for (final cover in _covers) {
        cover.removeStatusListener(_onCover);
      }
      _covers = covers;
      for (final cover in covers) {
        cover.addStatusListener(_onCover);
      }
    }
    _covered = _covers.any((cover) => !cover.isDismissed);
    _flushHistory(defer: true);
  }

  @override
  void dispose() {
    _setHistoryMotionWait(false);
    unawaited(_historySub?.cancel());
    for (final cover in _covers) {
      cover.removeStatusListener(_onCover);
    }
    super.dispose();
  }

  bool _pendingOrderChanges() {
    final latest = ref.read(meRecentHistoryProvider).value;
    if (latest == null) return false;
    final account = ref.read(historyAccountIdProvider);
    var i = 0;
    for (final record in latest) {
      if (record.accountId != account) continue;
      if (i >= _shown.length || _keyOf(record) != _keyOf(_shown[i])) {
        return true;
      }
      i++;
    }
    return i != _shown.length;
  }

  /// A page starts covering the row, or the last one over it has left
  /// and its image has landed.
  void _onCover(AnimationStatus status) {
    final covered = _covers.any((cover) => !cover.isDismissed);
    if (covered == _covered) return;
    _covered = covered;
    if (covered) return;
    final resetFlies = !_flies;
    if (resetFlies || _pendingOrderChanges()) {
      setState(() {
        if (resetFlies) _flies = true;
      });
    }
    _flushHistory();
  }

  static (HistoryContentType, int) _keyOf(HistoryRecord record) =>
      (record.contentType, record.contentId);

  void _adopt(List<HistoryRecord> records) {
    final before = {for (final (i, r) in _shown.indexed) _keyOf(r): i};
    final moved =
        before.length != records.length ||
        records.indexed.any((e) => before[_keyOf(e.$2)] != e.$1);
    if (before.isEmpty) {
      _from = const {};
      _joined = const {};
    } else if (moved) {
      _order++;
      _from = {
        for (final (i, r) in records.indexed)
          if (before[_keyOf(r)] case final was?) _keyOf(r): was - i,
      };
      _joined = {
        for (final r in records)
          if (!before.containsKey(_keyOf(r))) _keyOf(r),
      };
    }
    _shown = records;
  }

  void _open(HistoryRecord record) {
    final id = record.contentId;
    switch (record.contentType) {
      case HistoryContentType.novel:
        unawaited(openNovel(context, id));
      case HistoryContentType.illust:
        _pager.update([
          for (final record in _shown)
            if (record.contentType == HistoryContentType.illust)
              record.contentId,
        ]);
        final entity = ref.read(illustStoreProvider).get(id);
        final url = record.snapshot.coverUrl;
        final flies = entity != null && url != null;
        setState(() => _flies = flies);
        unawaited(
          openIllust(
            context,
            id,
            initialEntity: entity,
            heroScope: MeRecentHistory._heroScope,
            heroImageUrl: flies ? url : null,
            heroImageDecodeWidth: flies
                ? PixivImage.decodeWidthOf(
                    context,
                    _RecentCover.layoutWidth(entity),
                    listen: false,
                  )
                : null,
            pagerSource: _pager,
          ),
        );
    }
  }

  Widget _rowCover(IllustStore store, HistoryRecord record) {
    final illust = record.contentType == HistoryContentType.illust;
    final cover = _RecentCover(
      record: record,
      entity: illust ? store.get(record.contentId) : null,
      flies: _flies,
      onTap: () => _open(record),
    );
    return illust
        ? IllustPagerAnchor(illustId: record.contentId, child: cover)
        : cover;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // Under another tab the row is left; it catches up once it shows
    // again. Under a page it holds until that page has left.
    final showing = tickersEnabled;
    // After a switch the provider keeps the previous account's records
    // while the next ones load, or for good if that read fails: covers of
    // another account leave at once, slide-free, whatever is over the row.
    final account = ref.watch(historyAccountIdProvider);
    if (_shown.isNotEmpty && _shown.first.accountId != account) {
      _shown = const [];
      _from = const {};
      _joined = const {};
    }
    final records = ref
        .watch(meRecentHistoryProvider)
        .value
        ?.where((record) => record.accountId == account)
        .toList();
    if (records != null && showing && !_covered) _adopt(records);
    final shown = _shown;
    final theme = ParfaitTheme.of(context);
    if (shown.isEmpty) {
      if (!widget.showEmptyCard) return const SizedBox.shrink();
      return SettingsGroup(
        title: Text(context.l10n.historySettings),
        children: [
          ParfaitTappable(
            onTap: () => unawaited(openHistory(context)),
            child: Padding(
              padding: const EdgeInsets.all(ParfaitSpacing.lg),
              child: Row(
                children: [
                  Icon(AppIcons.history, color: theme.colors.textSecondary),
                  const SizedBox(width: ParfaitSpacing.md),
                  Expanded(
                    child: Text(
                      context.l10n.historyEmpty,
                      style: theme.typography.bodyMedium.copyWith(
                        color: theme.colors.textSecondary,
                      ),
                    ),
                  ),
                  Icon(UiIcons.chevronRight, color: theme.colors.textSecondary),
                ],
              ),
            ),
          ),
        ],
      );
    }
    final store = ref.watch(illustStoreProvider);
    return Padding(
      padding: const EdgeInsets.only(
        bottom: ParfaitSpacing.xl - ParfaitSpacing.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            // A group heading's inset: the group's and the title's own.
            // End aligns the quiet button's label with the 16dp content edge
            // (LAYOUT-15). Bottom is 0 to offset the cover row's lift headroom.
            padding: const EdgeInsetsDirectional.fromSTEB(
              ParfaitSpacing.lg + ParfaitSpacing.lg,
              0,
              ParfaitSpacing.xs,
              0,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      context.l10n.historySettings,
                      style: theme.typography.titleSmall.copyWith(
                        color: theme.colors.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                ParfaitButton.quiet(
                  onPressed: () => unawaited(openHistory(context)),
                  child: Text(context.l10n.detailViewAll),
                ),
              ],
            ),
          ),
          SizedBox(
            height: MeRecentHistory._cover + 2 * ParfaitSpacing.xs,
            child: IllustPagerScope(
              source: _pager,
              // Eight covers at most: built all at once, keyed by work, so
              // each keeps its state as the order changes.
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final rowWidth =
                      shown.length * MeRecentHistory._cover +
                      math.max(0, shown.length - 1) * MeRecentHistory._gap +
                      2 * ParfaitSpacing.lg;
                  return ScrollEdgeFade(
                    axis: Axis.horizontal,
                    fadeExtent: ParfaitSpacing.lg,
                    initialAfter: rowWidth > constraints.maxWidth + 0.5,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: ParfaitSpacing.lg,
                        vertical: ParfaitSpacing.xs,
                      ),
                      child: MeHistoryCoverRow(
                        coverSize: MeRecentHistory._cover,
                        gap: MeRecentHistory._gap,
                        textDirection: Directionality.of(context),
                        children: [
                          for (final (index, record) in shown.indexed)
                            MeHistoryCoverSlot(
                              key: ValueKey(_keyOf(record)),
                              paintPriority: _paintPriority(
                                index: index,
                                total: shown.length,
                                from: _from[_keyOf(record)],
                                entering: _joined.contains(_keyOf(record)),
                              ),
                              child: _RowSlot(
                                order: _order,
                                from: _from[_keyOf(record)],
                                entering: _joined.contains(_keyOf(record)),
                                child: _rowCover(store, record),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  static int _paintPriority({
    required int index,
    required int total,
    required int? from,
    required bool entering,
  }) {
    if ((from != null && from > 0) || (index == 0 && entering)) {
      return 2 + (total - index);
    }
    if (from != null && from < 0) return 0;
    return 1;
  }
}

class _SlotLift extends InheritedWidget {
  const _SlotLift({required this.scale, required super.child});

  final ValueListenable<double> scale;

  static ValueListenable<double>? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SlotLift>()?.scale;

  @override
  bool updateShouldNotify(_SlotLift oldWidget) =>
      !identical(scale, oldWidget.scale);
}

/// A cover's place on the row. When the row takes a new order, a cover
/// that moved slides from where it was to its new place; one new to the row
/// slides in from the leading edge and fades in. A new order arriving
/// mid-slide carries on from where the cover is. Reduced motion moves it at
/// once.
class _RowSlot extends StatefulWidget {
  const _RowSlot({
    required this.order,
    required this.from,
    required this.entering,
    required this.child,
  });

  final int order;
  final int? from;
  final bool entering;
  final Widget child;

  @override
  State<_RowSlot> createState() => _RowSlotState();
}

class _RowSlotState extends State<_RowSlot>
    with SingleTickerProviderStateMixin {
  static const _stride = MeRecentHistory._cover + MeRecentHistory._gap;
  static const _fadeIn = Interval(0, 0.5);

  late final _controller = AnimationController(vsync: this, value: 1)
    ..addListener(_syncLift);
  late final ValueNotifier<double> _liftScale = ValueNotifier(1.0);

  double _start = 0;
  bool _fading = false;
  bool _lifting = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (widget.entering) {
      _slide(from: -1, fade: true, lift: false);
    }
  }

  @override
  void didUpdateWidget(_RowSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.order == oldWidget.order) return;
    final from = widget.from;
    if (from != null && from != 0) {
      _slide(from: from, fade: false, lift: from > 0);
    }
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_syncLift)
      ..dispose();
    _liftScale.dispose();
    super.dispose();
  }

  void _syncLift() {
    final next = !_lifting || _controller.isCompleted
        ? 1.0
        : 1.0 + 0.04 * math.sin(_controller.value * math.pi);
    if (_liftScale.value != next) _liftScale.value = next;
  }

  static const _slideCurve = Curves.easeInOutCubic;

  double get _offset => _start * (1 - _slideCurve.transform(_controller.value));

  void _slide({required int from, required bool fade, required bool lift}) {
    final duration = MotionTokens.resolve(context, MotionTokens.spatial);
    if (duration == Duration.zero) return;
    final leading = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
    _start = _offset + from * _stride * leading;
    _fading = fade;
    _lifting = lift;
    _controller
      ..duration = duration
      ..forward(from: 0);
    _syncLift();
  }

  @override
  Widget build(BuildContext context) => _SlotLift(
    scale: _liftScale,
    child: AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final moved = Transform.translate(
          offset: Offset(_offset, 0),
          child: child,
        );
        return _fading
            ? DirectOpacity(
                opacity: _fadeIn.transform(_controller.value),
                alwaysIncludeSemantics: true,
                child: moved,
              )
            : moved;
      },
    ),
  );
}

/// A work of the row: its cover, the top of a tall one and the middle of
/// a wide one, a novel marked as one. An illustration whose work is in the
/// store carries the Hero to its detail page. One object to a screen
/// reader, read by its title.
class _RecentCover extends StatelessWidget {
  const _RecentCover({
    required this.record,
    required this.entity,
    required this.flies,
    required this.onTap,
  });

  final HistoryRecord record;
  final IllustEntity? entity;
  final bool flies;
  final VoidCallback onTap;

  static const _size = MeRecentHistory._cover;

  static double layoutWidth(IllustEntity? entity) =>
      _size * math.max(1, entity?.pageAspectRatioAt(0) ?? 1);

  @override
  Widget build(BuildContext context) {
    final url = record.snapshot.coverUrl;
    final novel = record.contentType == HistoryContentType.novel;
    final entity = this.entity;
    Widget? image;
    if (url != null) {
      final tag = illustHeroTag(MeRecentHistory._heroScope, record.contentId);
      image = PixivImage.feed(
        url,
        layoutWidth: layoutWidth(entity),
        alignment: Alignment.topCenter,
        transitionKey: entity == null ? null : tag,
      );
      if (entity != null) {
        image = HeroMode(
          enabled: flies,
          child: Hero(
            tag: tag,
            curve: MotionTokens.spatialCurve,
            createRectTween: illustHeroRectTween,
            flightShuttleBuilder: illustHeroFlightShuttleBuilder,
            child: IllustHeroCardFrame(
              cropAspect: entity.pageAspectRatioAt(0),
              child: image,
            ),
          ),
        );
      }
    }
    final content = ParfaitTappable(
      onTap: onTap,
      semanticButton: false,
      child: Stack(
        fit: StackFit.expand,
        children: [
          image ?? Icon(novel ? AppIcons.novel : AppIcons.illust),
          if (novel)
            const PositionedDirectional(
              start: 7,
              top: 7,
              child: EntityBadge(icon: AppIcons.novel),
            ),
        ],
      ),
    );
    final theme = ParfaitTheme.of(context);
    final shadowBase = theme.isDark
        ? ParfaitElevation.floatingDark
        : ParfaitElevation.floatingLight;
    Widget buildCard(double liftFraction, Widget? child) => ParfaitSurface(
      color: theme.colors.surfaces.inset,
      borderRadius: ParfaitShape.artwork,
      clipContent: true,
      shadows: liftFraction <= 0.01
          ? const []
          : [
              for (final s in shadowBase)
                BoxShadow(
                  color: s.color.withValues(alpha: s.color.a * liftFraction),
                  blurRadius: s.blurRadius,
                  spreadRadius: s.spreadRadius,
                  offset: s.offset,
                ),
            ],
      child: child,
    );
    final lift = _SlotLift.of(context);
    return Semantics(
      container: true,
      button: true,
      label: record.snapshot.title,
      onTap: onTap,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: _size,
        child: lift == null
            ? buildCard(0, content)
            : ValueListenableBuilder<double>(
                valueListenable: lift,
                child: content,
                builder: (_, scale, child) {
                  final liftFraction = ((scale - 1.0) / 0.04).clamp(0.0, 1.0);
                  return Transform.scale(
                    scale: scale,
                    child: buildCard(liftFraction, child),
                  );
                },
              ),
      ),
    );
  }
}
