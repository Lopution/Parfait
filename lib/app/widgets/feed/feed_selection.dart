import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/bookmark/bookmark_actions.dart';
import '../../../core/bookmark/bookmark_models.dart';
import '../../../core/entity/illust_entity.dart';
import '../../../core/illust/illust_download_controller.dart';
import '../../../l10n/context.dart';
import '../../haptics/app_haptics.dart';
import '../../layout/app_breakpoints.dart';
import '../../layout/input_modality.dart';
import '../../motion/app_overlays.dart';
import '../../motion/motion_tokens.dart';
import '../../motion/spring_size.dart';
import '../../navigation/home_shell_metrics.dart';
import '../../navigation/route_facade.dart';
import '../../pull_to_refresh.dart';
import '../../window/desktop_command_bar_scope.dart';
import '../../ui/controls/parfait_button.dart';
import '../../ui/primitives/parfait_surface.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/tokens/parfait_elevation.dart';
import '../../ui/tokens/parfait_shape.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../app_snack_bar.dart';
import '../errors/error_details.dart';
import '../smooth_wheel_scroll.dart';
import '../../icons/app_icons.dart';
import '../../icons/ui_icons.dart';
import 'desktop_inspector_scope.dart';

bool _anyKeyPressed(LogicalKeyboardKey left, LogicalKeyboardKey right) {
  final keys = HardwareKeyboard.instance.logicalKeysPressed;
  return keys.contains(left) || keys.contains(right);
}

bool _hasShiftPressed() =>
    _anyKeyPressed(LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftRight);

bool _hasPrimaryModifierPressed(TargetPlatform platform) =>
    platform == TargetPlatform.macOS || platform == TargetPlatform.iOS
    ? _anyKeyPressed(LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaRight)
    : _anyKeyPressed(
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.controlRight,
      );

/// Manages artwork multi-selection state for one `>= 600dp` feed grid.
class FeedSelectionController extends ChangeNotifier {
  List<IllustEntity> _items = const [];
  final Set<int> _selectedIds = <int>{};
  int? _anchorId;
  bool _enabled = false;
  bool _disposed = false;
  bool _pruneScheduled = false;

  bool get enabled => _enabled;

  bool get hasSelection => _enabled && _selectedIds.isNotEmpty;

  int get selectedCount => _enabled ? _selectedIds.length : 0;

  bool isSelected(int id) => _enabled && _selectedIds.contains(id);

  List<IllustEntity> get selectedEntities {
    if (!_enabled || _selectedIds.isEmpty) return const [];
    return [
      for (final item in _items)
        if (_selectedIds.contains(item.id)) item,
    ];
  }

  /// Updates viewport-width gating (`>= AppBreakpoints.medium`) without
  /// triggering synchronous build-phase notifications unless clearing active
  /// selections.
  void syncEnabledFromLayout(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (!value && _selectedIds.isNotEmpty) {
      _selectedIds.clear();
      _anchorId = null;
      _scheduleNotify();
    }
  }

  /// Updates the current grid's item list and prunes IDs no longer present.
  void syncItems(List<IllustEntity> items) {
    _items = List.unmodifiable(items);
    if (_selectedIds.isEmpty) return;
    if (items.isEmpty) {
      _selectedIds.clear();
      _anchorId = null;
      _scheduleNotify();
      return;
    }
    final validIds = <int>{for (final item in items) item.id};
    final before = _selectedIds.length;
    _selectedIds.removeWhere((id) => !validIds.contains(id));
    if (_anchorId != null && !validIds.contains(_anchorId)) {
      _anchorId = _selectedIds.isEmpty ? null : _selectedIds.last;
    }
    if (_selectedIds.length != before) {
      _scheduleNotify();
    }
  }

  void _commit() {
    AppHaptics.select();
    notifyListeners();
  }

  /// Toggles [id] in the active selection.
  void toggle(int id) {
    if (!_enabled) return;
    if (_selectedIds.contains(id)) {
      _selectedIds.remove(id);
      if (_anchorId == id) {
        _anchorId = _selectedIds.isEmpty ? null : _selectedIds.last;
      }
    } else {
      _selectedIds.add(id);
      _anchorId = id;
    }
    _commit();
  }

  /// Selects an inclusive range between the previous anchor and [id].
  void selectRangeTo(int id) {
    if (!_enabled) return;
    final targetIndex = _items.indexWhere((item) => item.id == id);
    final anchorIndex = _anchorId == null
        ? -1
        : _items.indexWhere((item) => item.id == _anchorId);
    if (targetIndex < 0 || anchorIndex < 0) {
      _selectedIds.add(id);
      _anchorId = id;
    } else {
      final start = math.min(anchorIndex, targetIndex);
      final end = math.max(anchorIndex, targetIndex);
      for (var i = start; i <= end; i++) {
        _selectedIds.add(_items[i].id);
      }
    }
    _commit();
  }

  /// Selects every loaded artwork currently synced into the grid.
  void selectAll() {
    if (!_enabled || _items.isEmpty) return;
    var changed = false;
    for (final item in _items) {
      if (_selectedIds.add(item.id)) {
        changed = true;
      }
    }
    _anchorId ??= _items.first.id;
    if (changed) _commit();
  }

  /// Clears all selected items.
  void clearSelection() {
    if (_selectedIds.isEmpty && _anchorId == null) return;
    _selectedIds.clear();
    _anchorId = null;
    _commit();
  }

  /// Handles a primary card tap/activation inside [IllustCard]; returns `true`
  /// when consumed by multi-selection (Ctrl/Cmd+Click, Shift+Click, or active
  /// selection mode) so detail navigation is skipped.
  bool handleCardPrimaryTap(int id, TargetPlatform platform) {
    if (!_enabled) return false;
    if (_hasShiftPressed()) {
      selectRangeTo(id);
      return true;
    }
    if (_hasPrimaryModifierPressed(platform) || hasSelection) {
      toggle(id);
      return true;
    }
    return false;
  }

  void _scheduleNotify() {
    if (_pruneScheduled || _disposed) return;
    _pruneScheduled = true;
    scheduleMicrotask(() {
      _pruneScheduled = false;
      if (!_disposed) {
        notifyListeners();
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Non-subscribing scope exposing the nearest [FeedSelectionController].
class FeedSelectionScope extends InheritedWidget {
  const FeedSelectionScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final FeedSelectionController controller;

  static FeedSelectionController? maybeOf(BuildContext context) =>
      (context
                  .getElementForInheritedWidgetOfExactType<FeedSelectionScope>()
                  ?.widget
              as FeedSelectionScope?)
          ?.controller;

  @override
  bool updateShouldNotify(FeedSelectionScope oldWidget) =>
      controller != oldWidget.controller;
}

/// Whether the card's top-start corner currently hosts the multi-select
/// checkbox (`>= 600dp` hover or active selection mode), so badges at that
/// corner shift aside instead of stacking underneath it.
class FeedSelectionCornerScope extends InheritedWidget {
  const FeedSelectionCornerScope({
    super.key,
    required this.occupied,
    required super.child,
  });

  final bool occupied;

  static bool topStartOccupiedOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<FeedSelectionCornerScope>()
          ?.occupied ??
      false;

  @override
  bool updateShouldNotify(FeedSelectionCornerScope oldWidget) =>
      occupied != oldWidget.occupied;
}

/// Global anchor lookup so `KeyboardBack` can route `Escape` (clear selection)
/// and `Ctrl/Cmd+A` (select all) to the visible on-screen feed even when a
/// mouse click did not focus an element inside the feed subtree.
abstract final class FeedSelectionAnchor {
  static final List<_SelectableFeedHostState> _hosts = [];

  static void _attach(_SelectableFeedHostState state) => _hosts.add(state);

  static void _detach(_SelectableFeedHostState state) => _hosts.remove(state);

  static FeedSelectionController? _findActiveController(
    bool Function(FeedSelectionController) predicate,
  ) {
    for (var i = _hosts.length - 1; i >= 0; i--) {
      final host = _hosts[i];
      if (host.mounted &&
          isRenderBoxVisibleOnScreen(host.context) &&
          predicate(host._controller)) {
        return host._controller;
      }
    }
    return null;
  }

  static bool _isSelectable(FeedSelectionController c) =>
      c.enabled && c._items.isNotEmpty;

  /// Clears selection on the top-most visible feed with active selections.
  static bool clearActiveSelection() {
    final controller = _findActiveController((c) => c.hasSelection);
    if (controller == null) return false;
    controller.clearSelection();
    return true;
  }

  /// Whether any on-screen host is enabled (`>= 600dp`) and has synced items.
  static bool get hasSelectableHost =>
      _findActiveController(_isSelectable) != null;

  /// Selects all artworks in the top-most visible enabled feed.
  static bool selectAllActive() {
    final controller = _findActiveController(_isSelectable);
    if (controller == null) return false;
    controller.selectAll();
    return true;
  }
}

/// Hosts `>= 600dp` multi-selection state, `Ctrl/Cmd+A` + `Escape` fallback
/// shortcuts, and the contextual [FeedBatchActionBar] (inline top strip on
/// pointer desktop, thumb-reachable bottom pill on touch tablets).
class SelectableFeedHost extends StatefulWidget {
  const SelectableFeedHost({super.key, required this.child});

  final Widget child;

  @override
  State<SelectableFeedHost> createState() => _SelectableFeedHostState();
}

class _SelectableFeedHostState extends State<SelectableFeedHost> {
  final _controller = FeedSelectionController();
  final _childKey = GlobalKey();
  var _hadSelection = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onSelectionChanged);
    FeedSelectionAnchor._attach(this);
  }

  void _onSelectionChanged() {
    final hasSelection = _controller.hasSelection;
    if (hasSelection && !_hadSelection && mounted) {
      DesktopInspectorScope.maybeOf(context)?.close();
    }
    _hadSelection = hasSelection;
  }

  @override
  void dispose() {
    FeedSelectionAnchor._detach(this);
    _controller.removeListener(_onSelectionChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final platform = ParfaitTheme.of(context).platform;
    final isApple =
        platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;
    return LayoutBuilder(
      builder: (context, constraints) {
        _controller.syncEnabledFromLayout(
          constraints.maxWidth >= AppBreakpoints.medium,
        );
        final useTopInlineBar =
            (DesktopCommandBarScope.isActiveOf(context) ||
                usePointerOverlay(context)) &&
            constraints.hasBoundedHeight;
        final feedChild = KeyedSubtree(key: _childKey, child: widget.child);
        return FeedSelectionScope(
          controller: _controller,
          child: Shortcuts(
            shortcuts: <ShortcutActivator, Intent>{
              if (isApple)
                const SingleActivator(LogicalKeyboardKey.keyA, meta: true):
                    const _FeedSelectAllIntent()
              else
                const SingleActivator(LogicalKeyboardKey.keyA, control: true):
                    const _FeedSelectAllIntent(),
              const SingleActivator(LogicalKeyboardKey.escape):
                  const _FeedClearSelectionIntent(),
            },
            child: Actions(
              actions: <Type, Action<Intent>>{
                _FeedSelectAllIntent:
                    _FeedSelectionAction<_FeedSelectAllIntent>(
                      isEnabled: () =>
                          !isTextEditingFocused() &&
                          _controller.enabled &&
                          _controller._items.isNotEmpty,
                      onInvoke: _controller.selectAll,
                    ),
                _FeedClearSelectionIntent:
                    _FeedSelectionAction<_FeedClearSelectionIntent>(
                      isEnabled: () => _controller.hasSelection,
                      onInvoke: _controller.clearSelection,
                    ),
              },
              child: useTopInlineBar
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FeedBatchActionBar(
                          controller: _controller,
                          inlineTop: true,
                        ),
                        Expanded(child: feedChild),
                      ],
                    )
                  : Stack(
                      fit: StackFit.passthrough,
                      children: [
                        feedChild,
                        PositionedDirectional(
                          start: ParfaitSpacing.lg,
                          end: ParfaitSpacing.lg,
                          bottom:
                              math.max(
                                MediaQuery.paddingOf(context).bottom,
                                HomeShellChrome.maybeOf(
                                      context,
                                    )?.bottomBarExtent ??
                                    0,
                              ) +
                              ParfaitSpacing.lg,
                          child: Center(
                            child: FeedBatchActionBar(controller: _controller),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _FeedSelectAllIntent extends Intent {
  const _FeedSelectAllIntent();
}

class _FeedClearSelectionIntent extends Intent {
  const _FeedClearSelectionIntent();
}

class _FeedSelectionAction<T extends Intent> extends Action<T> {
  _FeedSelectionAction({
    required bool Function() isEnabled,
    required this.onInvoke,
  }) : _isEnabled = isEnabled;

  final bool Function() _isEnabled;
  final VoidCallback onInvoke;

  @override
  bool isEnabled(T intent) => _isEnabled();

  @override
  Object? invoke(T intent) {
    onInvoke();
    return null;
  }
}

/// Contextual batch action bar rendered by [SelectableFeedHost] while items
/// are selected (`Download Original`, `Public Bookmark`, `Private Bookmark`,
/// `Clear Selection`): an inline top toolbar on desktop pointer layouts and a
/// floating bottom pill on touch tablets.
class FeedBatchActionBar extends ConsumerWidget {
  const FeedBatchActionBar({
    super.key,
    required this.controller,
    this.inlineTop = false,
  });

  final FeedSelectionController controller;
  final bool inlineTop;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final bar = controller.hasSelection
          ? _buildBar(context, ref, controller.selectedCount)
          : null;
      if (inlineTop) {
        return SpringSize(
          alignment: Alignment.topCenter,
          child:
              bar ?? const SizedBox.shrink(key: ValueKey('feed-batch-empty')),
        );
      }
      return AnimatedSwitcher(
        duration: MotionTokens.resolve(context, MotionTokens.chrome),
        switchInCurve: MotionTokens.chromeCurve,
        switchOutCurve: MotionTokens.chromeCurve,
        transitionBuilder: (child, animation) => DirectFadeTransition(
          opacity: animation,
          alwaysIncludeSemantics: true,
          child: child,
        ),
        layoutBuilder: (currentChild, previousChildren) => Stack(
          alignment: Alignment.center,
          children: [
            for (final child in previousChildren) IgnorePointer(child: child),
            ?currentChild,
          ],
        ),
        child: bar ?? const SizedBox.shrink(key: ValueKey('feed-batch-hidden')),
      );
    },
  );

  Widget _buildBar(BuildContext context, WidgetRef ref, int count) {
    final l10n = context.l10n;
    final parfait = ParfaitTheme.of(context);
    final pColors = parfait.colors;
    Widget quietBtn(IconData icon, String label, VoidCallback onPressed) =>
        ParfaitButton.quiet(
          compact: true,
          onPressed: onPressed,
          icon: icon,
          child: Text(label),
        );
    void bookmark(BookmarkRestrict restrict) =>
        unawaited(_bookmarkSelected(context, ref, controller, restrict));
    final actions = <Widget>[
      quietBtn(UiIcons.selectAll, l10n.selectAll, controller.selectAll),
      quietBtn(
        AppIcons.download,
        l10n.batchDownloadOriginal,
        () => unawaited(_downloadSelected(context, ref, controller)),
      ),
      quietBtn(
        AppIcons.heart,
        l10n.batchBookmarkPublic,
        () => bookmark(BookmarkRestrict.public),
      ),
      quietBtn(
        AppIcons.lock,
        l10n.batchBookmarkPrivate,
        () => bookmark(BookmarkRestrict.private),
      ),
      ParfaitButton.iconCircle(
        onPressed: controller.clearSelection,
        icon: UiIcons.close,
        iconSize: 18,
        tooltip: l10n.batchClearSelection,
      ),
    ];

    final actionRow = Row(mainAxisSize: MainAxisSize.min, children: actions);
    final labelStyle = parfait.typography.labelLarge.copyWith(
      color: pColors.accentText,
      fontWeight: inlineTop ? null : FontWeight.w600,
    );
    final countText = Text(l10n.selectedCount(count), style: labelStyle);
    if (inlineTop) {
      return Container(
        key: const Key('feed-batch-action-bar'),
        padding: const EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.lg - ParfaitSpacing.xxs,
          vertical: ParfaitSpacing.xxs,
        ),
        decoration: BoxDecoration(
          color: pColors.surfaces.pageGrouped,
          border: Border(bottom: BorderSide(color: pColors.divider)),
        ),
        child: Row(
          children: [
            Icon(UiIcons.checkCircle, size: 18, color: pColors.accentGraphic),
            const SizedBox(width: ParfaitSpacing.sm),
            countText,
            const SizedBox(width: ParfaitSpacing.md),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: actionRow,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return ParfaitSurface(
      key: const Key('feed-batch-action-bar'),
      color: pColors.surfaces.floating,
      borderRadius: ParfaitShape.pill,
      borderSide: BorderSide(color: pColors.specularBorder),
      shadows: parfait.isDark
          ? ParfaitElevation.floatingDark
          : ParfaitElevation.floatingLight,
      clipContent: true,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.md,
          vertical: ParfaitSpacing.xs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            countText,
            const SizedBox(width: ParfaitSpacing.xs),
            ...actions,
          ],
        ),
      ),
    );
  }

  Future<void> _downloadSelected(
    BuildContext context,
    WidgetRef ref,
    FeedSelectionController controller,
  ) async {
    final entities = controller.selectedEntities;
    if (entities.isEmpty) return;
    final l10n = context.l10n;
    final showFailed = deferAppSnackBar(context, l10n.downloadSubmissionFailed);
    final downloader = ref.read(illustDownloadControllerProvider);
    controller.clearSelection();
    var anyNew = false;
    var submitted = 0;
    for (final entity in entities) {
      try {
        final submission = await downloader.downloadAll(entity);
        submitted += 1;
        if (submission.group != null) {
          anyNew = true;
        }
      } catch (_) {
        // Continue submitting remaining selected artworks.
      }
    }
    if (submitted == 0) {
      AppHaptics.error();
      showFailed();
      return;
    }
    if (context.mounted) {
      showDownloadSubmittedSnackBar(context, alreadyQueued: !anyNew);
    }
  }

  Future<void> _bookmarkSelected(
    BuildContext context,
    WidgetRef ref,
    FeedSelectionController controller,
    BookmarkRestrict restrict,
  ) async {
    final entities = controller.selectedEntities;
    if (entities.isEmpty) return;
    final l10n = context.l10n;
    final reportFailure = deferErrorSnackBar(
      context,
      action: l10n.bookmarkIllust,
    );
    final keys = [
      for (final entity in entities)
        BookmarkKey(BookmarkEntityType.illust, entity.id),
    ];
    controller.clearSelection();
    try {
      final count = await ref
          .read(bookmarkActionsProvider)
          .enqueueBatchAdd(keys, restrict);
      AppHaptics.success();
      if (context.mounted) {
        showAppSnackBar(context, l10n.batchBookmarkEnqueued(count));
      }
    } catch (error, stack) {
      AppHaptics.error();
      reportFailure(error, stack);
    }
  }
}

/// Wraps an [IllustCard] inside a [SelectableFeedHost] grid to draw the
/// selection highlight border and hover/active corner checkbox.
class FeedSelectableCardDecorator extends StatefulWidget {
  const FeedSelectableCardDecorator({
    super.key,
    required this.entityId,
    required this.child,
  });

  final int entityId;
  final Widget child;

  @override
  State<FeedSelectableCardDecorator> createState() =>
      _FeedSelectableCardDecoratorState();
}

class _FeedSelectableCardDecoratorState
    extends State<FeedSelectableCardDecorator> {
  FeedSelectionController? _controller;
  var _isPointer = false;
  var _hovered = false;
  var _enabled = false;
  var _selected = false;
  var _showBadge = false;

  void _syncFromController() {
    final controller = _controller;
    if (controller == null) {
      _enabled = false;
      _selected = false;
      _showBadge = false;
      return;
    }
    _enabled = controller.enabled;
    _selected = controller.isSelected(widget.entityId);
    _showBadge =
        _enabled &&
        (_selected || controller.hasSelection || (_hovered && _isPointer));
  }

  void _onSelectionChanged() {
    final controller = _controller;
    if (!mounted || controller == null) return;
    final enabled = controller.enabled;
    final selected = controller.isSelected(widget.entityId);
    final showBadge =
        enabled &&
        (selected || controller.hasSelection || (_hovered && _isPointer));
    if (enabled == _enabled &&
        selected == _selected &&
        showBadge == _showBadge) {
      return;
    }
    setState(() {
      _enabled = enabled;
      _selected = selected;
      _showBadge = showBadge;
    });
  }

  void _onHover(bool hovered) {
    if (_hovered == hovered) return;
    _hovered = hovered;
    _onSelectionChanged();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final parfait = ParfaitTheme.of(context);
    _isPointer =
        (InputModalityScope.maybeOf(context) ??
            defaultInputModalityFor(parfait.platform)) ==
        InputModality.pointer;
    final nextController = FeedSelectionScope.maybeOf(context);
    if (!identical(nextController, _controller)) {
      _controller?.removeListener(_onSelectionChanged);
      _controller = nextController;
      _controller?.addListener(_onSelectionChanged);
    }
    _syncFromController();
  }

  @override
  void didUpdateWidget(FeedSelectableCardDecorator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entityId != widget.entityId) {
      _syncFromController();
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onSelectionChanged);
    _controller = null;
    super.dispose();
  }

  void _onBadgeTap(FeedSelectionController controller) {
    if (_hasShiftPressed()) {
      controller.selectRangeTo(widget.entityId);
    } else {
      controller.toggle(widget.entityId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return widget.child;
    final colors = ParfaitTheme.of(context).colors;
    final selected = _selected;
    final showBadge = _showBadge;
    final content = Stack(
      clipBehavior: Clip.none,
      children: [
        FeedSelectionCornerScope(occupied: showBadge, child: widget.child),
        if (selected)
          Positioned(
            left: -ParfaitSpacing.xs,
            top: -ParfaitSpacing.xs,
            right: -ParfaitSpacing.xs,
            bottom: -(ParfaitSpacing.xs + ParfaitSpacing.xxs),
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.accentGraphic.withValues(alpha: 0.06),
                  borderRadius: ParfaitShape.card,
                  border: Border.all(color: colors.accentGraphic, width: 2),
                ),
              ),
            ),
          ),
        if (showBadge)
          PositionedDirectional(
            top: ParfaitSpacing.xs + ParfaitSpacing.xxs,
            start: ParfaitSpacing.xs + ParfaitSpacing.xxs,
            child: Semantics(
              button: true,
              selected: selected,
              label: selected
                  ? context.l10n.batchDeselectWork
                  : context.l10n.batchSelectWork,
              child: GestureDetector(
                key: Key('feed-select-badge-${widget.entityId}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _onBadgeTap(controller),
                child: Padding(
                  padding: const EdgeInsets.all(ParfaitSpacing.xxs),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: selected
                          ? colors.accentFill
                          : colors.surfaces.pageGallery.withValues(alpha: 0.85),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(ParfaitSpacing.xxs),
                      child: Icon(
                        selected
                            ? UiIcons.checkCircle
                            : UiIcons.circleUnchecked,
                        size: 20,
                        color: selected ? colors.onAccent : colors.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    if (!_isPointer && !_enabled) return content;
    return ScrollAwareHoverRegion(onHover: _onHover, child: content);
  }
}
