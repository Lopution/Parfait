import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/haptics/app_haptics.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/layout/content_widths.dart';
import '../../../app/layout/input_modality.dart';
import '../../../app/motion/removal.dart';
import '../../../app/motion/state_icon_switcher.dart';
import '../../../app/navigation/route_facade.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_menu_button.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/confirm_dialog.dart';
import '../../../app/widgets/display_actions.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/feed/feed_states.dart';
import '../../../app/widgets/local_selection_mixin.dart';
import '../../../app/widgets/selection_app_bar.dart';
import '../../../app/widgets/sliver_surface_list.dart';
import '../../../app/widgets/undo_snack_bar.dart';
import '../../../core/download/download_manager.dart';
import '../../../core/download/download_providers.dart';
import '../../../core/download/download_task.dart';
import '../../../core/errors/error_category.dart';
import '../../../core/platform/desktop_file_actions.dart';
import '../../../core/platform/platform_caps.dart';
import '../../../l10n/app_localizations.dart';
import '../../../l10n/context.dart';
import 'download_desktop_file_actions.dart';
import 'download_task_presentation.dart';
import 'download_tasks_filter.dart';

part 'download_task_rows.dart';

class DownloadTasksPage extends ConsumerStatefulWidget {
  const DownloadTasksPage({super.key});

  @override
  ConsumerState<DownloadTasksPage> createState() => _DownloadTasksPageState();
}

class _DownloadTasksPageState extends ConsumerState<DownloadTasksPage>
    with LocalSelectionMixin<DownloadTasksPage, String> {
  static const _progressRefreshInterval = Duration(milliseconds: 120);

  late final DownloadManager _manager;
  StreamSubscription<void>? _changes;
  Timer? _progressRefreshTimer;
  List<(String, DownloadStatus)> _lastStatuses = const [];

  DownloadTaskFilter _filter = DownloadTaskFilter.all;

  /// Group expansion is page-local too (D1): groups start collapsed and
  /// the set is never persisted or restored.
  final Set<String> _expandedGroups = {};

  /// Rows an expand inserts this frame: only those grow in, not rows the
  /// lazy list builds on scroll.
  Set<String> _growingRows = const {};

  bool _statusesChanged(List<DownloadTaskSnapshot> tasks) {
    if (tasks.length != _lastStatuses.length) return true;
    for (var i = 0; i < tasks.length; i++) {
      final (id, status) = _lastStatuses[i];
      if (tasks[i].id != id || tasks[i].status != status) return true;
    }
    return false;
  }

  void _recordStatuses(List<DownloadTaskSnapshot> tasks) {
    _lastStatuses = [for (final t in tasks) (t.id, t.status)];
  }

  @override
  void initState() {
    super.initState();
    _manager = ref.read(downloadManagerProvider);
    _recordStatuses(_manager.tasks);
    _changes = _manager.changes.listen((_) {
      if (!mounted) return;
      final tasks = _manager.tasks;
      // Tasks leaving the list (dismiss/clear) drop out of the
      // selection; gone groups drop out of the expansion set.
      retainSelectedWhere((id) => _manager.taskById(id) != null);
      _expandedGroups.removeWhere(
        (id) => _manager.groups.every((group) => group.id != id),
      );
      if (managing && tasks.isEmpty) {
        clearSelectionState();
      }
      if (_statusesChanged(tasks)) {
        _recordStatuses(tasks);
        _progressRefreshTimer?.cancel();
        _progressRefreshTimer = null;
        setState(() {});
        return;
      }
      // Coalesce high-frequency byte-progress ticks across concurrent jobs.
      _progressRefreshTimer ??= Timer(_progressRefreshInterval, () {
        _progressRefreshTimer = null;
        if (mounted) setState(() {});
      });
    });
    unawaited(
      _manager.recover().whenComplete(() {
        if (!mounted) return;
        _recordStatuses(_manager.tasks);
        setState(() {});
      }),
    );
  }

  @override
  void dispose() {
    _progressRefreshTimer?.cancel();
    unawaited(_changes?.cancel());
    super.dispose();
  }

  @override
  bool onSelectAllShortcut() {
    _selectAll();
    return true;
  }

  void _selectAll() => selectAllKeys([
    for (final t in _manager.tasks)
      if (matchesDownloadTaskFilter(t.status, _filter)) t.id,
  ]);

  Future<void> _toggleGroupExpanded(String groupId) async {
    if (_expandedGroups.contains(groupId)) {
      // The children fold away first, then leave the list.
      final group = _manager.groups.where((group) => group.id == groupId);
      await removals.playExit([
        for (final id in group.expand((group) => group.jobIds)) _taskRowKey(id),
      ]);
      if (mounted) setState(() => _expandedGroups.remove(groupId));
      return;
    }
    final group = _manager.groups.where((group) => group.id == groupId);
    setState(() {
      _expandedGroups.add(groupId);
      _growingRows = {
        for (final id in group.expand(
          (group) => group.jobIds.take(_maxGrowingRows),
        ))
          _taskRowKey(id),
      };
    });
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _growingRows = const {},
    );
  }

  Future<void> _cancelSelected() async {
    final targets = [
      for (final task in _manager.tasks)
        if (selectedKeys.contains(task.id) && !isTerminal(task.status)) task.id,
    ];
    if (targets.isEmpty) return;
    // Batch-cancel confirm: canceling deletes partial output, which Undo
    // could not bring back.
    AppHaptics.confirm();
    final confirmed = await showAppConfirmDialog(
      context,
      title: context.l10n.cancelDownload,
      content: context.l10n.downloadBatchCancelConfirm(targets.length),
      confirmLabel: context.l10n.cancelDownload,
      destructive: true,
    );
    if (!confirmed) return;
    for (final id in targets) {
      await _manager.cancel(id);
    }
    if (!mounted) return;
    exitManaging();
  }

  Future<void> _dismissSelected() async {
    final targets = [
      for (final task in _manager.tasks)
        if (selectedKeys.contains(task.id) && isTerminal(task.status)) task.id,
    ];
    if (targets.isEmpty) return;
    exitManaging();
    await _removeTasks(targets);
  }

  /// Plays the exit of the rows of [taskIds] — plus the header of every
  /// group they empty, however they were picked — then drops the records
  /// and offers Undo (D5: a record is not the file, so removal is
  /// reversible). A task that left the terminal state meanwhile (a retry
  /// landed) is kept, and its rows and its group's header return.
  Future<void> _removeTasks(List<String> taskIds) async {
    final ids = taskIds.toSet();
    final emptied = [
      for (final group in _shownGroups)
        if (group.jobIds.every(ids.contains)) group,
    ];
    await removals.playExit([
      ...taskIds.map(_taskRowKey),
      for (final group in emptied) _groupRowKey(group.id),
    ]);
    final removal = _manager.dismissAll(taskIds);
    final gone = removal.taskIds.toSet();
    final kept = [
      for (final id in taskIds)
        if (!gone.contains(id)) _taskRowKey(id),
    ];
    if (kept.isNotEmpty) {
      removals.restore([
        ...kept,
        for (final group in emptied)
          if (!group.jobIds.every(gone.contains)) _groupRowKey(group.id),
      ]);
    }
    if (removal.isEmpty || !mounted) return;
    final manager = _manager;
    showUndoSnackBar(
      context,
      context.l10n.downloadTasksRemoved(removal.count),
      onUndo: (_) async => manager.restore(removal),
    );
  }

  /// Every successfully finished task — failed and canceled ones may still
  /// be retried, so "clear completed" leaves them.
  List<String> get _completedTaskIds => [
    for (final task in _manager.tasks)
      if (task.status == DownloadStatus.succeeded) task.id,
  ];

  /// Groups drawn with a header. A group of one (a one-page work's
  /// download, or a group down to its last task) is just that task: it
  /// takes a plain row, with no header to open first.
  List<DownloadGroupSnapshot> get _shownGroups => [
    for (final group in _manager.groups)
      if (group.jobIds.length > 1) group,
  ];

  /// The list's entries (§3.1), the newest submission first: a group by
  /// its own, its pages in order under its header; a task outside a shown
  /// group by its own. A group contributes its children only while
  /// expanded (D1), so expanding a several-hundred-item group still builds
  /// lazily.
  List<_DownloadEntry> _entries(List<DownloadTaskSnapshot> tasks) {
    final groups = _shownGroups;
    // Grouped children render inside their group; a child must not appear
    // at both levels.
    final grouped = {for (final group in groups) ...group.jobIds};
    final items = [
      for (final group in groups)
        if (_groupEntries(group) case final groupEntries
            when groupEntries.isNotEmpty)
          (group.submission.submittedAt, groupEntries),
      for (final task in tasks)
        if (!grouped.contains(task.id) &&
            matchesDownloadTaskFilter(task.status, _filter))
          (task.submission?.submittedAt, [_TaskEntry(task)]),
    ].reversed.indexed.toList();
    // Ties (and undated tasks) keep the manager's order, reversed: the
    // later submission first.
    items.sort((a, b) {
      final (aIndex, (aAt, _)) = a;
      final (bIndex, (bAt, _)) = b;
      final byTime = aAt == null || bAt == null || aAt == bAt
          ? 0
          : bAt.compareTo(aAt);
      return byTime != 0 ? byTime : aIndex.compareTo(bIndex);
    });
    return [for (final (_, (_, entries)) in items) ...entries];
  }

  List<_DownloadEntry> _groupEntries(DownloadGroupSnapshot group) {
    final children = [
      for (final id in group.jobIds)
        if (_manager.taskById(id) case final task?
            when matchesDownloadTaskFilter(task.status, _filter))
          task,
    ];
    if (children.isEmpty) return const [];
    final expanded = _expandedGroups.contains(group.id);
    return [
      _GroupHeaderEntry(group, children, expanded: expanded),
      if (expanded)
        for (final child in children) _GroupChildEntry(child, group.id),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tasks = _manager.tasks;
    final counts = <DownloadTaskFilter, int>{
      for (final option in DownloadTaskFilter.values) option: 0,
    };
    for (final task in tasks) {
      for (final option in DownloadTaskFilter.values) {
        if (matchesDownloadTaskFilter(task.status, option)) {
          counts[option] = counts[option]! + 1;
        }
      }
    }
    final entries = _entries(tasks);
    final orderedTaskIds = [
      for (final entry in entries)
        if (entry case _GroupChildEntry(:final task))
          task.id
        else if (entry case _TaskEntry(:final task))
          task.id,
    ];
    final selectedNonTerminal = [
      for (final task in tasks)
        if (selectedKeys.contains(task.id) && !isTerminal(task.status)) task,
    ];
    final selectedTerminal = [
      for (final task in tasks)
        if (selectedKeys.contains(task.id) && isTerminal(task.status)) task,
    ];
    final colors = ParfaitTheme.colorsOf(context);
    final cardSurface = colors.surfaces.group;
    final groupedPad = ParfaitSpacing.sm + ParfaitSpacing.xs;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final listPadding = entries.isEmpty
        ? EdgeInsets.zero
        : EdgeInsets.fromLTRB(
            ParfaitSpacing.lg,
            groupedPad - _groupGap,
            ParfaitSpacing.lg,
            groupedPad + bottomSafe,
          );
    Widget selBtn(String tip, IconData icon, VoidCallback? onPressed) =>
        ParfaitButton.iconCircle(
          tooltip: tip,
          foregroundColor: colors.accentText,
          onPressed: onPressed,
          icon: icon,
        );
    final scaffold = ParfaitScaffold(
      appBar: managing
          ? selectionAppBar(
              context,
              count: selectedKeys.length,
              onClose: exitManaging,
              contentWidth: ContentWidths.management,
              actions: [
                selBtn(context.l10n.selectAll, UiIcons.selectAll, _selectAll),
                selBtn(
                  context.l10n.cancelDownload,
                  UiIcons.cancelCircle,
                  selectedNonTerminal.isEmpty ? null : _cancelSelected,
                ),
                selBtn(
                  context.l10n.downloadRemoveRecord,
                  UiIcons.removeCircle,
                  selectedTerminal.isEmpty ? null : _dismissSelected,
                ),
              ],
            )
          : AppTopBar(
              contentWidth: ContentWidths.management,
              largeTitle: true,
              title: Text(context.l10n.downloaderSettings),
              actions: [
                if (tasks.isNotEmpty) ...[
                  ParfaitButton.quiet(
                    onPressed: enterManaging,
                    child: Text(context.l10n.manage),
                  ),
                  buildDownloadTasksOverflowMenu(
                    context,
                    hasCompleted: tasks.any(
                      (task) => task.status == DownloadStatus.succeeded,
                    ),
                    onClearCompleted: () =>
                        unawaited(_removeTasks(_completedTaskIds)),
                  ),
                ],
              ],
            ),
      body: ContentWidthCap(
        maxWidth: ContentWidths.management,
        alignStart: EmbeddedHeaderScope.isActiveOf(context),
        child: tasks.isEmpty
            ? FeedEmpty(title: context.l10n.downloadTasksEmpty)
            : DownloadTasksFilterFrame(
                filter: _filter,
                counts: counts,
                onFilterChanged: (value) => setState(() => _filter = value),
                onRetryAllFailed: () => retryAllFailedDownloads(_manager),
                isEmpty: entries.isEmpty,
                child: RemovalScope(
                  controller: removals,
                  child: CustomScrollView(
                    restorationId: 'download-tasks',
                    slivers: [
                      if (entries.isNotEmpty)
                        SliverPadding(
                          padding: listPadding,
                          sliver: SliverSurfaceList.builder(
                            groups: [
                              for (final e in entries)
                                e is _GroupedEntry ? e.groupId : e.key,
                            ],
                            color: cardSurface,
                            borderRadius: ParfaitShape.group,
                            leadingGap: _groupGap,
                            findChildIndexCallback: (key) =>
                                _indexOfKey(entries, key),
                            itemBuilder: (context, index) => _row(
                              entries[index],
                              orderedTaskIds: orderedTaskIds,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
      ),
    );
    return PopScope(
      canPop: !managing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) exitManaging();
      },
      child: SurfaceScope(canvas: SurfaceCanvas.grouped, child: scaffold),
    );
  }

  Widget _row(_DownloadEntry entry, {required List<String> orderedTaskIds}) =>
      Removable(
        key: ValueKey(entry.key),
        id: entry.key,
        animateIn: _growingRows.contains(entry.key),
        child: switch (entry) {
          _GroupHeaderEntry(:final group, :final children, :final expanded) =>
            Padding(
              // The gap leaves with the header when the group is removed.
              padding: const EdgeInsets.only(top: _groupGap),
              child: _DownloadGroupHeader(
                group: group,
                children: children,
                manager: _manager,
                expanded: expanded,
                onToggleExpanded: () => _toggleGroupExpanded(group.id),
                onRemove: _removeTasks,
              ),
            ),
          _GroupChildEntry(:final task) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ParfaitDivider(
                thickness: 1,
                indent: ParfaitSpacing.lg,
                endIndent: ParfaitSpacing.lg,
                color: ParfaitTheme.colorsOf(context).divider,
              ),
              _taskRow(task, orderedTaskIds: orderedTaskIds, dense: true),
            ],
          ),
          _TaskEntry(:final task) => Padding(
            padding: const EdgeInsets.only(top: _groupGap),
            child: _taskRow(task, orderedTaskIds: orderedTaskIds),
          ),
        },
      );

  Widget _taskRow(
    DownloadTaskSnapshot task, {
    required List<String> orderedTaskIds,
    bool dense = false,
  }) {
    return _DownloadTaskRow(
      task: task,
      manager: _manager,
      managing: managing,
      selected: selectedKeys.contains(task.id),
      onToggle: () => handleItemToggle(task.id, orderedTaskIds),
      onEnterManaging: () => enterManaging(task.id),
      onRemove: () => _removeTasks([task.id]),
      dense: dense,
    );
  }
}

String _taskRowKey(String taskId) => 'download-task-$taskId';

/// Space above each group's surface: two groups sit this far apart.
const _groupGap = ParfaitSpacing.sm;

int? _indexOfKey(List<_DownloadEntry> entries, Key key) {
  if (key is! ValueKey<String>) return null;
  final index = entries.indexWhere((entry) => entry.key == key.value);
  return index < 0 ? null : index;
}

/// Children of an expanding group that grow in: about one screen of rows.
/// Every growing row starts at zero height, so the lazy list would build
/// all of them at once; the rest appear at full size below the fold.
const _maxGrowingRows = 16;
String _groupRowKey(String groupId) => 'download-group-$groupId';

/// Removes task rows (and the headers of groups they empty) with Undo;
/// owned by the page so the Undo prompt outlives the removed rows.
typedef _RemoveTasks = Future<void> Function(List<String> taskIds);
