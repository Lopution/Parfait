import 'dart:math' as math;
import '../../app/ui/chrome/parfait_scaffold.dart';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/haptics/app_haptics.dart';
import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/layout/input_modality.dart';
import '../../app/motion/removal.dart';
import '../../app/widgets/feed/desktop_inspectable_gallery.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../app/widgets/feed/desktop_gallery_controls.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/selectable_tile.dart';
import '../../app/widgets/selection_app_bar.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../app/widgets/undo_snack_bar.dart';
import '../../core/auth/account_store.dart';
import '../../core/watchlater/watch_later_repository.dart';
import '../../core/watchlater/watch_later_store.dart';
import '../../l10n/context.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';

/// Local watch-later list: stashed illusts render straight from the stored
/// payload — no network. Long-pressing a card offers "remove" through the
/// same action registry as the feeds; "manage" selects several to remove at
/// once, with Undo.
class WatchLaterPage extends ConsumerStatefulWidget {
  const WatchLaterPage({super.key});

  @override
  ConsumerState<WatchLaterPage> createState() => _WatchLaterPageState();
}

class _WatchLaterPageState extends ConsumerState<WatchLaterPage> {
  /// Selection mode is page-local, as on the history and download pages.
  bool _managing = false;
  final Set<int> _selected = {};
  int? _lastToggledId;
  ValueListenable<TickerModeData>? _tickerMode;
  ModalRoute<dynamic>? _route;
  final _removals = RemovalController();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerMode = TickerMode.getValuesNotifier(context);
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    _removals.dispose();
    super.dispose();
  }

  bool _onKeyEvent(KeyEvent event) {
    if (!mounted || !_managing || event is! KeyDownEvent) return false;
    if (!(_tickerMode?.value.enabled ?? true) || !(_route?.isCurrent ?? true)) {
      return false;
    }
    if (isTextEditingFocused() || !isPointerInput(context)) return false;
    final kbd = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.keyA &&
        (kbd.isControlPressed || kbd.isMetaPressed) &&
        !kbd.isAltPressed) {
      final list = ref.read(watchLaterStoreProvider).value ?? const [];
      if (list.isNotEmpty) {
        _selectAll(list);
        return true;
      }
    }
    return false;
  }

  void _enterManaging() {
    // Entering management mode is the explicit-vibration role (§5.6).
    AppHaptics.confirm();
    setState(() => _managing = true);
  }

  void _exitManaging() {
    setState(() {
      _managing = false;
      _selected.clear();
      _lastToggledId = null;
    });
  }

  void _toggleSelected(int illustId) {
    AppHaptics.select();
    setState(() {
      if (!_selected.remove(illustId)) _selected.add(illustId);
      _lastToggledId = illustId;
    });
  }

  void _handleItemToggle(int illustId, List<int> orderedIds) {
    if (isPointerInput(context) &&
        HardwareKeyboard.instance.isShiftPressed &&
        _lastToggledId != null) {
      final start = orderedIds.indexOf(_lastToggledId!);
      final end = orderedIds.indexOf(illustId);
      if (start >= 0 && end >= 0) {
        final lo = math.min(start, end);
        final hi = math.max(start, end);
        AppHaptics.select();
        setState(() {
          _selected.addAll(orderedIds.sublist(lo, hi + 1));
          _lastToggledId = illustId;
        });
        return;
      }
    }
    _toggleSelected(illustId);
  }

  void _selectAll(List<WatchLaterEntry> entries) {
    AppHaptics.select();
    setState(() => _selected.addAll(entries.map((e) => e.entity.id)));
  }

  /// The tiles leave first, then the rows go in one transaction; Undo puts
  /// them back in place (D5 — no confirmation). Account ownership, entry
  /// snapshots and the Undo prompt host are captured before the exit animation
  /// so a mid-exit account switch never deletes another account's rows and a
  /// quick back navigation still surfaces Undo (FB-08, FB-15).
  Future<void> _removeSelected() async {
    final ids = List<int>.of(_selected);
    final accountId = ref.read(accountStoreProvider).value?.usableCurrent?.id;
    if (accountId == null) {
      _exitManaging();
      return;
    }
    final container = ProviderScope.containerOf(context, listen: false);
    final idSet = ids.toSet();
    final snapshot = [
      for (final entry
          in ref.read(watchLaterStoreProvider).value ??
              const <WatchLaterEntry>[])
        if (idSet.contains(entry.entity.id)) entry,
    ];
    final store = ref.read(watchLaterStoreProvider.notifier);
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.watchLaterSaveFailed,
    );
    final showUndo = deferUndoSnackBar(context, context.l10n.watchLaterRemoved);
    _exitManaging();
    await _removals.playExit(ids);
    final WatchLaterRemoval removal;
    try {
      final removed = await store.removeAll(
        ids,
        accountId: accountId,
        entries: snapshot,
      );
      if (removed == null) {
        if (mounted) _removals.restore(ids);
        return;
      }
      removal = removed;
    } on Object catch (error, stack) {
      reportFailure(error, stack);
      if (mounted) _removals.restore(ids);
      return;
    }
    final currentAccountId = container
        .read(accountStoreProvider)
        .value
        ?.usableCurrent
        ?.id;
    if (currentAccountId != accountId) return;
    showUndo(
      onUndo: (undoContainer) => undoContainer
          .read(watchLaterStoreProvider.notifier)
          .restoreAll(removal),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final entries = ref.watch(watchLaterStoreProvider);
    final list = entries.value ?? const <WatchLaterEntry>[];
    // Entries removed elsewhere (a card's own action) leave the selection;
    // when the last item disappears, leave managing mode too.
    ref.listen(watchLaterStoreProvider, (_, next) {
      final ids = {
        for (final e in next.value ?? const <WatchLaterEntry>[]) e.entity.id,
      };
      if (ids.isEmpty && _managing) {
        _exitManaging();
        return;
      }
      if (_selected.any((id) => !ids.contains(id))) {
        setState(() => _selected.retainAll(ids));
      }
    });
    return PopScope(
      // System back exits selection mode instead of popping the page.
      canPop: !_managing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exitManaging();
      },
      child: ParfaitScaffold(
        appBar: _managing
            ? selectionAppBar(
                context,
                count: _selected.length,
                onClose: _exitManaging,
                actions: [
                  IconButton(
                    tooltip: l10n.selectAll,
                    onPressed: () => _selectAll(list),
                    icon: const Icon(UiIcons.selectAll),
                  ),
                  IconButton(
                    tooltip: l10n.cardActionRemoveWatchLater,
                    onPressed: _selected.isEmpty ? null : _removeSelected,
                    icon: const Icon(UiIcons.removeCircle),
                  ),
                ],
              )
            : AppTopBar(
                title: Text(l10n.watchLaterTitle),
                largeTitle: true,
                actions: [
                  DesktopGalleryControls(
                    visible: list.isNotEmpty && !_managing,
                  ),
                  // Spelled out like every list's manage entry.
                  if (list.isNotEmpty)
                    TextButton(
                      onPressed: _enterManaging,
                      child: Text(l10n.manage),
                    ),
                ],
              ),
        body: DesktopInspectableGallery(
          enabled: !_managing,
          child: PullToRefresh(
            onRefresh: () => ref.refresh(watchLaterStoreProvider.future),
            child: entries.when(
              loading: () => const Center(child: FeedLoading()),
              error: (error, _) => FeedError(
                title: l10n.watchLaterLoadFailed,
                error: error,
                retryLabel: l10n.retry,
                onRetry: () => ref.invalidate(watchLaterStoreProvider),
              ),
              data: (list) => list.isEmpty
                  ? FeedEmpty(
                      icon: AppIcons.watchLater,
                      title: l10n.watchLaterEmpty,
                    )
                  : RemovalScope(
                      controller: _removals,
                      child: SmoothWheelScroll(
                        builder: (context, controller, physics) =>
                            DeferredCacheScrollView(
                              controller: controller,
                              physics: physics,
                              scrollCacheExtent: kFeedCacheExtent,
                              restorationId: 'watchlater',
                              slivers: [
                                IllustFeedGrid(
                                  padding: EdgeInsets.fromLTRB(
                                    FuncSpacing.lg - FuncSpacing.xxs,
                                    FuncSpacing.sm,
                                    FuncSpacing.lg - FuncSpacing.xxs,
                                    FuncSpacing.sm +
                                        MediaQuery.paddingOf(context).bottom,
                                  ),
                                  mainAxisSpacing:
                                      IllustFeedGrid.defaultMainAxisSpacing,
                                  itemIds: [for (final e in list) e.entity.id],
                                  itemCount: list.length,
                                  warmTexts: (context, index) =>
                                      IllustCard.warmTexts(
                                        context,
                                        list[index].entity,
                                      ),
                                  itemBuilder: (context, index) {
                                    final id = list[index].entity.id;
                                    final orderedIds = [
                                      for (final e in list) e.entity.id,
                                    ];
                                    return Removable(
                                      id: id,
                                      style: RemovalStyle.tile,
                                      child: SelectableTile(
                                        managing: _managing,
                                        selected: _selected.contains(id),
                                        onToggle: () =>
                                            _handleItemToggle(id, orderedIds),
                                        child: IllustCard(
                                          entity: list[index].entity,
                                          heroScope: 'watchlater',
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
