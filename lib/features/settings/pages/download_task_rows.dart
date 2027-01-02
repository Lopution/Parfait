part of 'download_tasks_page.dart';

/// The lazy list's entries (§3.1): a group header, one child of an
/// expanded group, or an ungrouped task.
sealed class _DownloadEntry {
  const _DownloadEntry();

  /// Stable `download-group-*`/`download-task-*` key — tests also count
  /// built rows through this prefix.
  String get key;
}

/// A row of a group: drawn on that group's surface.
sealed class _GroupedEntry extends _DownloadEntry {
  const _GroupedEntry();

  String get groupId;
}

final class _GroupHeaderEntry extends _GroupedEntry {
  const _GroupHeaderEntry(this.group, this.children, {required this.expanded});

  final DownloadGroupSnapshot group;
  final List<DownloadTaskSnapshot> children;
  final bool expanded;

  @override
  String get groupId => group.id;

  @override
  String get key => _groupRowKey(group.id);
}

final class _GroupChildEntry extends _GroupedEntry {
  const _GroupChildEntry(this.task, this.groupId);

  final DownloadTaskSnapshot task;

  @override
  final String groupId;

  @override
  String get key => _taskRowKey(task.id);
}

final class _TaskEntry extends _DownloadEntry {
  const _TaskEntry(this.task);

  final DownloadTaskSnapshot task;

  @override
  String get key => _taskRowKey(task.id);
}

/// One download row's chrome (§5.1): thumbnail, title, status line, and the
/// trailing actions. Below 420dp the actions fold into one button and a
/// menu; they move onto a second line only when the text beside them would
/// keep less than [_minInlineTextWidth], while [titleAction] (selection
/// circle / expand icon) stays on the title row.
class _DownloadRowLayout extends StatelessWidget {
  const _DownloadRowLayout({
    required this.thumbnailUrl,
    this.thumbnailSize = 56,
    required this.title,
    this.titleWraps = false,
    this.titleNote,
    this.subtitle,
    required this.status,
    this.progress,
    this.detail,
    this.titleAction,
    this.actions = const [],
    this.reserveActionSlot = true,
    this.reservedActionSlots = 2,
    this.horizontalPadding = ParfaitSpacing.lg,
  });

  final String? thumbnailUrl;
  final double thumbnailSize;
  final String title;

  /// Whether the title wraps in full. Work titles are user content and
  /// stop at two lines; group titles are mostly app copy, which must stay
  /// whole in every language.
  final bool titleWraps;

  /// Trailing note on the title line (the page label).
  final String? titleNote;

  /// Secondary line (the artist).
  final String? subtitle;

  /// Icon + text status line.
  final Widget status;

  /// Progress bar — present only while the state is unfinished (R2).
  final Widget? progress;

  /// Localized failure reason under the status line.
  final String? detail;

  /// Element pinned to the end of the title row in both layouts.
  final Widget? titleAction;

  /// Row actions; wrapped onto a second line when the row is too narrow.
  final List<_DownloadAction> actions;

  /// Reserves the stable action budget during transient empty lifecycle states.
  final bool reserveActionSlot;

  /// Minimum non-compact button slots reserved when [reserveActionSlot] is true.
  final int reservedActionSlots;

  /// Horizontal row inset (`ParfaitSpacing.lg` inside cards).
  final double horizontalPadding;

  /// Narrowest text column allowed beside inline actions.
  static const _minInlineTextWidth = 160.0;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final typography = theme.typography;
    final secondary = theme.colors.textSecondary;
    final captionStyle = typography.bodySmall.copyWith(color: secondary);
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 420;
        final actionSlots = reserveActionSlot
            ? (compact ? 2 : math.max(reservedActionSlots, actions.length))
            : actions.length;
        final buttons = actionSlots + (titleAction == null ? 0 : 1);
        final textWidth =
            constraints.maxWidth -
            2 * horizontalPadding -
            thumbnailSize -
            ParfaitSpacing.md -
            buttons * ParfaitSpacing.touchMin;
        final wraps =
            (reserveActionSlot || actions.isNotEmpty) &&
            textWidth < _minInlineTextWidth;
        final textColumn = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: ParfaitSpacing.sm,
              runSpacing: ParfaitSpacing.xxs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  title,
                  maxLines: titleWraps ? null : (compact ? 2 : 1),
                  overflow: titleWraps ? null : TextOverflow.ellipsis,
                  style: typography.titleMedium,
                ),
                if (titleNote != null) Text(titleNote!, style: captionStyle),
              ],
            ),
            if (subtitle != null)
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: captionStyle,
              ),
            const SizedBox(height: ParfaitSpacing.xxs),
            status,
            if (progress != null) ...[
              const SizedBox(height: ParfaitSpacing.xs),
              progress!,
            ],
            if (detail != null) ...[
              const SizedBox(height: ParfaitSpacing.xxs),
              Text(detail!, style: captionStyle),
            ],
          ],
        );
        final rowContent = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DownloadRowThumbnail(url: thumbnailUrl, size: thumbnailSize),
            const SizedBox(width: ParfaitSpacing.md),
            Expanded(child: textColumn),
            if (wraps && titleAction != null) titleAction!,
          ],
        );
        final strip = _DownloadActionStrip(
          actions: actions,
          compact: compact,
          reserveWidth: reserveActionSlot && !wraps,
          reserveHeight: reserveActionSlot,
          reservedSlots: actionSlots,
        );
        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: horizontalPadding,
            vertical: ParfaitSpacing.sm,
          ),
          child: wraps
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    rowContent,
                    if (actions.isNotEmpty || reserveActionSlot)
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: strip,
                      ),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: rowContent),
                    ?titleAction,
                    strip,
                  ],
                ),
        );
      },
    );
  }
}

/// One flat or group-child task row (replaces the old card tile). With no
/// card boundary left, the ink paints on a transparent `Material` so taps
/// and long-presses still ripple on the row itself.
class _DownloadTaskRow extends ConsumerWidget {
  const _DownloadTaskRow({
    required this.task,
    required this.manager,
    required this.managing,
    required this.selected,
    required this.onToggle,
    required this.onEnterManaging,
    required this.onRemove,
    this.dense = false,
  });

  final DownloadTaskSnapshot task;
  final DownloadManager manager;

  /// In selection mode the row becomes a single selection unit: tap
  /// toggles membership and the action strip disappears (M3/T5).
  final bool managing;
  final bool selected;
  final VoidCallback onToggle;
  final VoidCallback onEnterManaging;
  final VoidCallback onRemove;

  /// Group children render smaller thumbnails aligned under the header's
  /// text column.
  final bool dense;

  /// Localized failure reason under the status line (C8/D1): mapped from
  /// [DownloadTaskSnapshot.failureKind]; the raw error went to the crash
  /// log when the task failed. `paused`/`canceled` are not failures and
  /// show nothing.
  /// A retryable task without a kind was running or queued when the process
  /// died (recovery keeps the record's null kind), so it says so instead of
  /// "unknown error". Any other kindless record falls back to the generic
  /// category table.
  static String? _failureReason(
    BuildContext context,
    DownloadTaskSnapshot task,
  ) {
    final kind = task.failureKind;
    if (kind == DownloadFailureKind.canceled ||
        kind == DownloadFailureKind.paused) {
      return null;
    }
    if (kind == null && task.status == DownloadStatus.retryable) {
      return context.l10n.downloadFailureInterrupted;
    }
    final mapped = downloadFailureReasonText(context.l10n, kind);
    if (mapped != null) return mapped;
    final error = task.error;
    return error == null
        ? null
        : errorCategoryText(context, categorizeError(error));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = ParfaitTheme.of(context);
    final caps = ref.watch(platformCapsProvider);
    final localFilePath =
        caps.isDesktop && task.status == DownloadStatus.succeeded
        ? resolveLocalFilePathFromUri(task.finalUri)
        : null;
    final state = visualStateOfTask(task);
    final info = downloadTaskStatusDetail(state, task);
    final statusText = info == null
        ? downloadVisualText(l10n, state)
        : '${downloadVisualText(l10n, state)} · $info';
    // Outside management the row opens its work; the action strip keeps
    // its own targets.
    return Semantics(
      container: true,
      button: true,
      onTapHint: managing ? null : l10n.downloadOpenWork,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapUp: managing
            ? null
            : (details) => unawaited(
                showDisplayActions(
                  context,
                  position: details.globalPosition,
                  kind: details.kind,
                  onLongPress: onEnterManaging,
                  actions: [
                    ...buildDesktopDownloadDisplayActions(
                      context,
                      ref,
                      task: task,
                      localFilePath: localFilePath,
                    ),
                    DisplayAction(
                      icon: UiIcons.checklist,
                      label: l10n.manage,
                      onSelected: onEnterManaging,
                    ),
                  ],
                ),
              ),
        child: ParfaitTappable(
          semanticButton: false,
          onTap: managing
              ? onToggle
              : () {
                  final modality =
                      InputModalityScope.maybeOf(context) ??
                      defaultInputModalityFor(theme.platform);
                  final kbd = HardwareKeyboard.instance;
                  if (modality == InputModality.pointer &&
                      (kbd.isControlPressed || kbd.isMetaPressed)) {
                    onEnterManaging();
                    return;
                  }
                  unawaited(openIllust(context, task.illustId));
                },
          onLongPress: managing ? null : onEnterManaging,
          child: _DownloadRowLayout(
            thumbnailUrl: task.submission?.request.thumbnailUrl,
            thumbnailSize: dense ? 40 : 56,
            horizontalPadding: ParfaitSpacing.lg,
            title: downloadTaskTitle(task),
            titleNote: downloadTaskPageLabel(l10n, task),
            subtitle: downloadTaskSubtitle(task),
            status: DownloadRowStatusLine(state: state, text: statusText),
            progress: downloadVisualShowsProgress(state)
                ? ParfaitProgressBar(
                    value: downloadProgressValue(state, task.progress),
                  )
                : null,
            detail: _failureReason(context, task),
            titleAction: managing
                ? StateIconSwitcher(
                    value: selected,
                    child: Icon(
                      key: ValueKey('download-select-${task.id}'),
                      selected ? UiIcons.checkCircle : UiIcons.circleUnchecked,
                      color: selected ? theme.colors.accentGraphic : null,
                    ),
                  )
                : null,
            reserveActionSlot: !managing,
            reservedActionSlots: caps.isDesktop ? 3 : 2,
            actions: managing
                ? const []
                : _taskActions(context, ref, localFilePath: localFilePath),
          ),
        ),
      ),
    );
  }

  /// §5.7/§8.2 action mapping: 取消 only terminates in-flight work, 移除
  /// drops a terminal record, 继续 resumes a paused anchor (not the retry
  /// icon), 重试 re-attempts a real failure. The row itself opens the work,
  /// so a finished task has no 查看 of its own.
  List<_DownloadAction> _taskActions(
    BuildContext context,
    WidgetRef ref, {
    required String? localFilePath,
  }) {
    final l10n = context.l10n;
    return _lifecycleDownloadActions(
      l10n,
      status: task.status,
      paused:
          task.status == DownloadStatus.retryable &&
          task.failureKind == DownloadFailureKind.paused,
      pauseWhenQueued: false,
      onPause: () => unawaited(manager.pause(task.id)),
      onCancel: () => unawaited(manager.cancel(task.id)),
      onRetry: () => manager.retry(task.id),
      onRemove: onRemove,
      succeededLeading: [
        if (localFilePath != null) ...[
          (
            label: l10n.downloadOpenFile,
            icon: AppIcons.externalLink,
            onPressed: () => unawaited(
              runDesktopDownloadFileAction(
                context,
                ref,
                task: task,
                path: localFilePath,
                reveal: false,
              ),
            ),
          ),
          (
            label: l10n.downloadShowInFolder,
            icon: AppIcons.folderOpen,
            onPressed: () => unawaited(
              runDesktopDownloadFileAction(
                context,
                ref,
                task: task,
                path: localFilePath,
                reveal: true,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// A group's single collapsed/expanded header row (replaces the old card
/// section): thumbnail from its first child, a source-aware title, the
/// aggregate status, and the group actions. The whole row toggles the
/// group's expansion — children never enter selection mode through it.
class _DownloadGroupHeader extends StatelessWidget {
  const _DownloadGroupHeader({
    required this.group,
    required this.children,
    required this.manager,
    required this.expanded,
    required this.onToggleExpanded,
    required this.onRemove,
  });

  final DownloadGroupSnapshot group;
  final List<DownloadTaskSnapshot> children;
  final DownloadManager manager;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final _RemoveTasks onRemove;

  bool get _everyRetryablePaused {
    final retryable = [
      for (final id in group.jobIds)
        if (manager.taskById(id) case final task?
            when task.status == DownloadStatus.retryable)
          task,
    ];
    return retryable.isNotEmpty &&
        retryable.every(
          (task) => task.failureKind == DownloadFailureKind.paused,
        );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = ParfaitTheme.of(context).colors;
    final state = visualStateOfGroup(
      group,
      everyRetryablePaused: _everyRetryablePaused,
    );
    return Semantics(
      button: true,
      expanded: expanded,
      onTapHint: expanded
          ? l10n.expandedIconTapHint
          : l10n.collapsedIconTapHint,
      child: ParfaitTappable(
        semanticButton: false,
        onTap: onToggleExpanded,
        child: _DownloadRowLayout(
          thumbnailUrl: children.isEmpty
              ? null
              : children.first.submission?.request.thumbnailUrl,
          title: downloadGroupRowTitle(l10n, children, group.childCount),
          titleWraps: true,
          subtitle: downloadGroupSubtitle(children),
          status: DownloadRowStatusLine(
            state: state,
            text: downloadGroupStatusLine(l10n, state, group),
          ),
          progress: downloadVisualShowsProgress(state)
              ? ParfaitProgressBar(
                  value: downloadProgressValue(state, group.progress),
                )
              : null,
          titleAction: Icon(
            expanded ? UiIcons.expandLess : UiIcons.expandMore,
            color: colors.textSecondary,
          ),
          actions: _groupActions(context, children),
        ),
      ),
    );
  }

  /// Group-level mapping mirrors the per-task table: queued/running
  /// pause+cancel, retryable resume/retry+cancel, failed/canceled
  /// retry+remove record, succeeded remove, plus view when every child is a
  /// page of one work — the header then stands for that work. A group of
  /// several works has no single work to open; each row opens its own. A
  /// fully-terminal orphaned group can only be removed.
  List<_DownloadAction> _groupActions(
    BuildContext context,
    List<DownloadTaskSnapshot> children,
  ) {
    final l10n = context.l10n;
    final works = {for (final child in children) child.illustId};
    final status = switch (group.status) {
      DownloadGroupStatus.queued => DownloadStatus.queued,
      DownloadGroupStatus.running => DownloadStatus.running,
      DownloadGroupStatus.retryable => DownloadStatus.retryable,
      DownloadGroupStatus.failed => DownloadStatus.failed,
      DownloadGroupStatus.canceled => DownloadStatus.canceled,
      DownloadGroupStatus.succeeded => DownloadStatus.succeeded,
      DownloadGroupStatus.orphaned => DownloadStatus.orphaned,
      DownloadGroupStatus.finalizing => DownloadStatus.finalizing,
    };
    return _lifecycleDownloadActions(
      l10n,
      status: status,
      paused: _everyRetryablePaused,
      pauseWhenQueued: true,
      onPause: () => unawaited(manager.pauseGroup(group.id)),
      onCancel: () => unawaited(manager.cancelGroup(group.id)),
      onRetry: () => manager.resumeGroup(group.id),
      onRemove: () => unawaited(onRemove([for (final c in children) c.id])),
      succeededLeading: [
        if (works.length == 1)
          (
            label: l10n.downloadViewResult,
            icon: AppIcons.externalLink,
            onPressed: () => unawaited(openIllust(context, works.single)),
          ),
      ],
    );
  }
}

List<_DownloadAction> _lifecycleDownloadActions(
  AppLocalizations l10n, {
  required DownloadStatus status,
  required bool paused,
  required bool pauseWhenQueued,
  required VoidCallback onPause,
  required VoidCallback onCancel,
  required VoidCallback onRetry,
  required VoidCallback onRemove,
  List<_DownloadAction> succeededLeading = const [],
}) {
  final pause = (
    label: l10n.pauseDownload,
    icon: UiIcons.pause,
    onPressed: onPause,
  );
  final cancel = (
    label: l10n.cancelDownload,
    icon: UiIcons.close,
    onPressed: onCancel,
  );
  final remove = (
    label: l10n.downloadRemoveRecord,
    icon: UiIcons.removeCircle,
    onPressed: onRemove,
  );
  final retry = (
    label: l10n.retryDownload,
    icon: UiIcons.refresh,
    onPressed: onRetry,
  );
  return switch (status) {
    DownloadStatus.queued => [if (pauseWhenQueued) pause, cancel],
    DownloadStatus.running => [pause, cancel],
    DownloadStatus.finalizing || DownloadStatus.canceling => const [],
    DownloadStatus.retryable => [
      paused
          ? (label: l10n.resumeDownload, icon: UiIcons.play, onPressed: onRetry)
          : retry,
      cancel,
    ],
    DownloadStatus.failed || DownloadStatus.canceled => [retry, remove],
    DownloadStatus.succeeded => [...succeededLeading, remove],
    DownloadStatus.orphaned => [remove],
  };
}

typedef _DownloadAction = ({
  String label,
  IconData icon,
  VoidCallback onPressed,
});

class _DownloadActionStrip extends StatelessWidget {
  const _DownloadActionStrip({
    required this.actions,
    required this.compact,
    required this.reserveWidth,
    required this.reserveHeight,
    required this.reservedSlots,
  });

  final List<_DownloadAction> actions;
  final bool compact;
  final bool reserveWidth;
  final bool reserveHeight;
  final int reservedSlots;

  @override
  Widget build(BuildContext context) {
    final minWidth = reserveWidth
        ? ParfaitSpacing.touchMin * reservedSlots
        : 0.0;
    if (actions.isEmpty) {
      return reserveHeight
          ? SizedBox(
              width: reserveWidth ? minWidth : null,
              height: ParfaitSpacing.touchMin,
            )
          : const SizedBox.shrink();
    }
    final Widget row;
    if (!compact || actions.length == 1) {
      row = Row(
        mainAxisSize: MainAxisSize.min,
        children: [for (final action in actions) _button(action)],
      );
    } else {
      row = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _button(actions.first),
          AppMenuButton<_DownloadAction>(
            onSelected: (_, action) => action.onPressed(),
            entries: [
              for (final action in actions.skip(1))
                AppMenuEntry(
                  value: action,
                  icon: action.icon,
                  label: action.label,
                ),
            ],
          ),
        ],
      );
    }
    if (!reserveWidth) return row;
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth),
      child: Align(
        alignment: AlignmentDirectional.centerEnd,
        widthFactor: 1,
        child: row,
      ),
    );
  }

  Widget _button(_DownloadAction action) => ParfaitButton.iconCircle(
    tooltip: action.label,
    onPressed: action.onPressed,
    icon: action.icon,
  );
}
