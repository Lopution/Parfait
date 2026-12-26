import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/haptics/app_haptics.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/motion/removal.dart';
import '../../app/navigation/route_facade.dart' show openLogin;
import '../../app/ui/chrome/parfait_scaffold.dart';
import '../../app/ui/controls/parfait_button.dart';
import '../../app/widgets/app_menu_button.dart';
import '../../app/widgets/app_snack_bar.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/parfait_large_title_header.dart';
import '../../app/widgets/confirm_dialog.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../app/widgets/feed/desktop_gallery_controls.dart';
import '../../app/widgets/feed/desktop_inspectable_gallery.dart';
import '../../app/widgets/feed/feed_states.dart' show FeedEmpty;
import '../../app/widgets/local_selection_mixin.dart';
import '../../app/widgets/selection_app_bar.dart';
import '../../app/widgets/settings/persist_settings.dart';
import '../../core/history/history_feed_controller.dart';
import '../../core/history/history_models.dart';
import '../../core/history/history_repository.dart';
import '../../core/settings/settings_controller.dart';
import '../../l10n/context.dart';
import 'history_body.dart';
import 'history_filter_bar.dart';

/// The three rows of the history page's overflow menu.
enum _HistoryMenuAction { recordLocal, recordPixiv, deleteAll }

class HistoryPage extends ConsumerStatefulWidget {
  const HistoryPage({super.key});

  @override
  ConsumerState<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends ConsumerState<HistoryPage>
    with LocalSelectionMixin<HistoryPage, int> {
  /// Bumped by a clear and by an out-of-sight catch-up: the body is built
  /// afresh, its scroll back at the top.
  int _bodyGeneration = 0;

  StreamSubscription<void>? _changes;
  bool _catchingUp = false;
  bool _catchUpAgain = false;

  HistoryContentType? _contentType;
  bool _searching = false;
  String _appliedQuery = '';
  bool _hadAnyContent = false;
  String? _lastAccountId;
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _changes = ref
        .read(historyRepositoryProvider)
        .changes
        .listen((_) => _onHistoryChanged());
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  HistoryFeedQuery _feedQueryFor(String accountId) => HistoryFeedQuery(
    accountId: accountId,
    contentType: _contentType,
    query: _appliedQuery,
  );

  bool get _hasActiveSearch => _searching || _appliedQuery.isNotEmpty;

  /// The page keeps its order while it shows, and under a page it opened:
  /// the image flying back lands on the card it left. Hidden on another
  /// tab with nothing over it, it catches up out of sight, so the tab
  /// comes back current.
  void _onHistoryChanged() {
    final accountId = ref.read(historyAccountIdProvider);
    if (!mounted ||
        accountId == null ||
        managing ||
        (tickerMode?.value.enabled ?? true) ||
        !(currentRoute?.isCurrent ?? false)) {
      return;
    }
    unawaited(_catchUp(_feedQueryFor(accountId)));
  }

  Future<void> _catchUp(HistoryFeedQuery query) async {
    if (_catchingUp) {
      _catchUpAgain = true;
      return;
    }
    _catchingUp = true;
    try {
      final provider = historyFeedControllerProvider(query);
      do {
        _catchUpAgain = false;
        if (!ref.read(provider).hasValue) return;
        await ref.read(provider.notifier).refresh();
      } while (_catchUpAgain && mounted);
      if (mounted) setState(() => _bodyGeneration++);
    } finally {
      _catchingUp = false;
    }
  }

  @override
  bool onSelectAllShortcut() {
    final accountId = ref.read(historyAccountIdProvider);
    if (accountId == null) return false;
    _selectAll(_feedQueryFor(accountId));
    return true;
  }

  void _openNarrowSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _focusWideSearch() {
    _searchFocusNode.requestFocus();
  }

  void _onQueryChanged(String value) {
    _searchDebounce?.cancel();
    final next = normalizeHistoryQuery(value);
    if (next == _appliedQuery) return;
    _searchDebounce = Timer(historySearchDebounce, () {
      if (!mounted) return;
      setState(() => _appliedQuery = next);
    });
  }

  void _onQuerySubmitted(String value) {
    _searchDebounce?.cancel();
    final next = normalizeHistoryQuery(value);
    if (next == _appliedQuery) return;
    setState(() => _appliedQuery = next);
  }

  void _clearQuery() {
    _searchDebounce?.cancel();
    _searchController.clear();
    if (_appliedQuery.isNotEmpty) {
      setState(() => _appliedQuery = '');
    } else {
      setState(() {});
    }
  }

  void _exitSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    _searchFocusNode.unfocus();
    setState(() {
      _searching = false;
      _appliedQuery = '';
    });
  }

  void _clearAllFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    _searchFocusNode.unfocus();
    setState(() {
      _contentType = null;
      _searching = false;
      _appliedQuery = '';
    });
  }

  void _setContentType(HistoryContentType? value) {
    if (value == _contentType) return;
    setState(() => _contentType = value);
  }

  void _enterManaging([int? recordKey]) {
    _searchFocusNode.unfocus();
    enterManaging(recordKey);
  }

  void _selectAll(HistoryFeedQuery query) {
    final ids = ref.read(historyFeedControllerProvider(query)).value?.ids;
    if (ids == null || ids.isEmpty) {
      AppHaptics.select();
      return;
    }
    selectAllKeys(ids);
  }

  @override
  Widget build(BuildContext context) {
    final accountId = ref.watch(historyAccountIdProvider);
    if (accountId != _lastAccountId) {
      _lastAccountId = accountId;
      _hadAnyContent = false;
    }
    final repository = ref.watch(historyRepositoryProvider);
    final historySettings = ref.watch(
      settingsProvider.select((async) {
        final s = async.value;
        if (s == null) return null;
        return (
          enableHistory: s.enableHistory,
          enablePixivHistory: s.enablePixivHistory,
        );
      }),
    );
    final activeQuery = accountId == null ? null : _feedQueryFor(accountId);
    final feedAsync = activeQuery == null
        ? null
        : ref.watch(historyFeedControllerProvider(activeQuery));
    final feedValue = feedAsync?.value;
    final hasVisibleRecords =
        feedValue != null &&
        !feedValue.showInitialError &&
        feedValue.ids.isNotEmpty;
    if (hasVisibleRecords) {
      _hadAnyContent = true;
    } else if (accountId == null) {
      _hadAnyContent = false;
    }
    final canDeleteAll =
        activeQuery != null &&
        (hasVisibleRecords || (activeQuery.hasFilter && _hadAnyContent));
    final isError =
        (feedAsync?.hasError ?? false) ||
        (feedValue?.showInitialError ?? false);
    final isInitialEmptyUnfiltered =
        activeQuery != null &&
        !activeQuery.hasFilter &&
        !_searching &&
        feedValue != null &&
        !feedValue.showInitialError &&
        feedValue.ids.isEmpty;
    final isInitialErrorUnfiltered =
        activeQuery != null && !activeQuery.hasFilter && !_searching && isError;
    final showFilterBar =
        accountId != null &&
        !managing &&
        !isInitialEmptyUnfiltered &&
        !isInitialErrorUnfiltered &&
        (hasVisibleRecords ||
            _contentType != null ||
            _hasActiveSearch ||
            ((feedAsync?.isLoading ?? false) && _hadAnyContent));
    final useScrollableHeader =
        activeQuery != null && !isError && (hasVisibleRecords || showFilterBar);

    return PopScope(
      // System back exits selection mode, then search mode, before popping.
      canPop: !managing && !_hasActiveSearch,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (managing) {
          exitManaging();
        } else if (_hasActiveSearch) {
          _exitSearch();
        }
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= kHistoryWideFilterWidth;
          final narrowSearching =
              !isWide &&
              (_hasActiveSearch || _searchController.text.isNotEmpty);
          return ParfaitScaffold(
            // Keep history grid geometry stable when the IME opens (LAYOUT-10).
            resizeToAvoidBottomInset: false,
            appBar: managing
                ? selectionAppBar(
                    context,
                    count: selectedKeys.length,
                    onClose: exitManaging,
                    actions: [
                      ParfaitButton.iconCircle(
                        tooltip: context.l10n.selectAll,
                        onPressed: activeQuery == null
                            ? null
                            : () => _selectAll(activeQuery),
                        icon: UiIcons.selectAll,
                      ),
                      ParfaitButton.iconCircle(
                        tooltip: context.l10n.historyDelete,
                        onPressed: selectedKeys.isEmpty || activeQuery == null
                            ? null
                            : () => _deleteSelected(activeQuery),
                        icon: AppIcons.trash,
                      ),
                    ],
                  )
                : narrowSearching && accountId != null
                ? historySearchTopBar(
                    context,
                    controller: _searchController,
                    focusNode: _searchFocusNode,
                    onChanged: _onQueryChanged,
                    onSubmitted: _onQuerySubmitted,
                    onClear: _clearQuery,
                    onExit: _exitSearch,
                  )
                : AppTopBar(
                    title: Text(context.l10n.historySettings),
                    largeTitle: useScrollableHeader,
                    scrollableLargeTitle: true,
                    actions: [
                      DesktopGalleryControls(
                        visible: accountId != null && !managing,
                      ),
                      // Spelled out like every list's manage entry: an icon
                      // alone did not read as "manage".
                      if (accountId != null)
                        ParfaitButton.quiet(
                          // Nothing to manage in an empty list (L1).
                          onPressed: hasVisibleRecords ? _enterManaging : null,
                          child: Text(context.l10n.manage),
                        ),
                      // The overflow stays visible signed out: the record
                      // switches are global settings; only delete-all needs
                      // an account with records.
                      AppMenuButton<_HistoryMenuAction>(
                        onSelected: (menuContext, action) => _onMenuAction(
                          menuContext,
                          action,
                          repository,
                          accountId,
                        ),
                        entries: [
                          AppMenuEntry(
                            value: _HistoryMenuAction.recordLocal,
                            label: context.l10n.historyRecordLocal,
                            checked: historySettings?.enableHistory ?? false,
                            enabled: historySettings != null,
                          ),
                          AppMenuEntry(
                            value: _HistoryMenuAction.recordPixiv,
                            label: context.l10n.historyRecordPixiv,
                            checked:
                                historySettings?.enablePixivHistory ?? false,
                            enabled: historySettings != null,
                          ),
                          AppMenuEntry(
                            value: _HistoryMenuAction.deleteAll,
                            label: context.l10n.historyDeleteAll,
                            enabled: canDeleteAll,
                          ),
                        ],
                      ),
                    ],
                  ),
            body: DesktopInspectableGallery(
              enabled: !managing,
              active: accountId != null,
              child: activeQuery == null
                  ? FeedEmpty(
                      icon: AppIcons.history,
                      title: context.l10n.signedOut,
                      actionLabel: context.l10n.login,
                      onAction: () => unawaited(openLogin(context)),
                    )
                  : () {
                      final filterBar = showFilterBar
                          ? HistoryFilterBar(
                              isWide: isWide,
                              contentType: _contentType,
                              onContentTypeChanged: _setContentType,
                              searchController: _searchController,
                              searchFocusNode: _searchFocusNode,
                              narrowSearching: narrowSearching,
                              onOpenNarrowSearch: _openNarrowSearch,
                              onFocusWideSearch: _focusWideSearch,
                              onQueryChanged: _onQueryChanged,
                              onQuerySubmitted: _onQuerySubmitted,
                              onClearQuery: _clearQuery,
                            )
                          : null;
                      final body = RemovalScope(
                        controller: removals,
                        child: HistoryBody(
                          key: ValueKey(
                            '${activeQuery.accountId}-'
                            '${activeQuery.contentType?.storageValue ?? 'all'}-'
                            '${activeQuery.query}-$_bodyGeneration',
                          ),
                          generation: _bodyGeneration,
                          feedQuery: activeQuery,
                          managing: managing,
                          selectedKeys: selectedKeys,
                          headerSliver: useScrollableHeader
                              ? SliverParfaitLargeTitleHeader(
                                  title: Text(context.l10n.historySettings),
                                  preserveSpaceOnly:
                                      managing || narrowSearching,
                                )
                              : null,
                          filterSliver: useScrollableHeader && filterBar != null
                              ? SliverToBoxAdapter(child: filterBar)
                              : null,
                          onToggle: handleItemToggle,
                          onEnterManaging: _enterManaging,
                          onClearFilter: _clearAllFilters,
                        ),
                      );
                      // Keep the filter strip above non-scrollable error views
                      // while AppTopBar shows the compact title (largeTitle: false).
                      if (!useScrollableHeader && filterBar != null) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            filterBar,
                            Expanded(child: body),
                          ],
                        );
                      }
                      return body;
                    }(),
            ),
          );
        },
      ),
    );
  }

  Future<void> _deleteSelected(HistoryFeedQuery activeQuery) async {
    // Opening the destructive confirm surface is the explicit-vibration
    // role; the row-level toggles stay on the light tick.
    AppHaptics.confirm();
    final confirmed = await showAppConfirmDialog(
      context,
      title: context.l10n.historyDelete,
      content: context.l10n.historyDeleteHint,
      confirmLabel: context.l10n.historyDelete,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final keys = List<int>.of(selectedKeys);
    final controller = ref.read(
      historyFeedControllerProvider(activeQuery).notifier,
    );
    // The tiles leave first; the delete then drops them from the feed.
    await removals.playExit(keys);
    try {
      final records = [for (final key in keys) ?controller.recordFor(key)];
      await controller.removeRecords(records);
      if (mounted) exitManaging();
    } on Object catch (error) {
      removals.restore(keys);
      if (mounted) {
        showErrorSnackBar(
          context,
          action: context.l10n.historyDelete,
          error: error,
        );
      }
    }
  }

  void _onMenuAction(
    BuildContext menuContext,
    _HistoryMenuAction action,
    HistoryRepository repository,
    String? accountId,
  ) {
    final notifier = ref.read(settingsProvider.notifier);
    final settings = ref.read(settingsProvider).value;
    switch (action) {
      case _HistoryMenuAction.recordLocal:
        if (settings == null) return;
        unawaited(
          persistSettings(
            menuContext,
            () => notifier.patch(
              (s) => s.copyWith(enableHistory: !settings.enableHistory),
            ),
          ),
        );
      case _HistoryMenuAction.recordPixiv:
        if (settings == null) return;
        unawaited(
          persistSettings(
            menuContext,
            () => notifier.patch(
              (s) =>
                  s.copyWith(enablePixivHistory: !settings.enablePixivHistory),
            ),
          ),
        );
      case _HistoryMenuAction.deleteAll:
        if (accountId != null) {
          unawaited(_deleteAll(menuContext, repository, accountId));
        }
    }
  }

  Future<void> _deleteAll(
    BuildContext context,
    HistoryRepository repository,
    String accountId,
  ) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final activeQuery = _feedQueryFor(accountId);
    final confirmed = await showAppConfirmDialog(
      context,
      title: context.l10n.historyDeleteAll,
      content: context.l10n.historyDeleteHint,
      confirmLabel: context.l10n.historyDeleteAll,
      destructive: true,
    );
    if (!confirmed || !context.mounted) return;
    try {
      await repository.clear(accountId);
      container.invalidate(historyFeedControllerProvider(activeQuery));
      if (activeQuery.hasFilter) {
        container.invalidate(
          historyFeedControllerProvider(HistoryFeedQuery(accountId: accountId)),
        );
      }
      if (context.mounted) {
        _searchDebounce?.cancel();
        _searchController.clear();
        _searchFocusNode.unfocus();
        setState(() {
          clearSelectionState();
          _contentType = null;
          _searching = false;
          _appliedQuery = '';
          _hadAnyContent = false;
          _bodyGeneration++;
        });
        showAppSnackBar(context, context.l10n.historyDeleteAll);
      }
    } on Object catch (error) {
      if (context.mounted) {
        showErrorSnackBar(
          context,
          action: context.l10n.historyDeleteAll,
          error: error,
        );
      }
    }
  }
}
