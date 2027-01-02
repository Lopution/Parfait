import 'dart:async';

import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/haptics/app_haptics.dart';
import '../../app/navigation/route_search_facade.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_snack_bar.dart';
import '../../app/widgets/confirm_dialog.dart';
import '../../app/widgets/display_actions.dart';
import '../../app/widgets/edge_icon_buttons.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/search_field_button.dart';
import '../../app/widgets/search_keyword_pills.dart';
import '../../app/widgets/tag_chips.dart';
import '../../app/widgets/undo_snack_bar.dart';
import '../../core/search/search_autocomplete_controller.dart';
import '../../core/search/search_history.dart';
import '../../core/search/search_keywords.dart';
import '../../core/search/search_models.dart';
import '../../core/search/search_repository.dart';
import '../../core/search/search_shortcut.dart';
import '../../core/search/search_trending_controller.dart';
import '../../core/settings/settings_controller.dart';
import '../../l10n/context.dart';
import 'search_filter_labels.dart';
import 'search_filter_sheet.dart';
import 'search_input_chips.dart';
import 'search_section_header.dart';
import 'search_text.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';

/// Search input with the three beta56 result tabs and cancellable
/// suggestions, shared by the full input page and the docked panel (R10).
///
/// The engine owns the text, the kind tabs, the filter drafts and the
/// autocomplete subscription; [builder] places the four pieces it produces —
/// the field, the tabs, the filter button and the history/suggestion body —
/// in the host's own chrome.
class SearchInputEngine extends ConsumerStatefulWidget {
  const SearchInputEngine({
    super.key,
    required this.onSubmit,
    required this.builder,
    this.initialKeyword = '',
    this.initialType = SearchResultType.illust,
    this.initialIllustFilters,
    this.initialNovelFilters,
    this.onTypeChanged,
    this.onShortcut,
    this.workspaceField = false,
    this.shrinkWrapBody = false,
  });

  final String initialKeyword;
  final SearchResultType initialType;

  /// Drafts handed over from another input surface (R10); defaults otherwise.
  final IllustSearchFilters? initialIllustFilters;
  final NovelSearchFilters? initialNovelFilters;

  /// Host rewrites its route on kind change (docked panel ignores it).
  final void Function(String keyword, SearchResultType type)? onTypeChanged;

  /// Called on search submit after cancelling autocomplete and saving history.
  final ValueChanged<SearchQuery> onSubmit;

  /// Handles id/link shortcuts (docked panel closes before opening, R10).
  final ValueChanged<SearchShortcut>? onShortcut;

  /// Inline desktop workspace field vs mobile/docked stadium bar.
  final bool workspaceField;

  /// Shrink-wraps [parts.body] inside bounded panels (`DockedSearchPanel`).
  final bool shrinkWrapBody;

  final SearchInputEngineBuilder builder;

  @override
  ConsumerState<SearchInputEngine> createState() => SearchInputEngineState();
}

/// The controls the engine wires up, for the host to place.
class SearchInputEngineParts {
  const SearchInputEngineParts({
    required this.field,
    required this.tabs,
    required this.filterButton,
    required this.body,
  });

  final Widget field;
  final PreferredSizeWidget tabs;
  final Widget filterButton;
  final Widget body;
}

typedef SearchInputEngineBuilder = Widget Function(
  BuildContext context,
  SearchInputEngineParts parts,
);

class SearchInputEngineState extends ConsumerState<SearchInputEngine>
    with SingleTickerProviderStateMixin {
  late final ParfaitTabController _tabController;
  late final SearchKeywordController _textController;
  late final ValueNotifier<Object> _bodyKey;
  late final FocusNode _focusNode;
  late int _selectedIndex;

  static const _types = SearchResultType.values;

  /// The draft exactly as typed, trailing spaces included: handing it to
  /// another input surface must not rewrite it. Submitting trims instead.
  String get draft => _textController.text;

  /// The kind the field is on.
  SearchResultType get type => _types[_selectedIndex];

  @override
  void initState() {
    super.initState();
    _selectedIndex = _types.indexOf(widget.initialType);
    _tabController = ParfaitTabController(
      length: _types.length,
      vsync: this,
      initialIndex: _selectedIndex,
    )..addListener(_onTabChanged);
    final initial = widget.initialKeyword;
    _textController = SearchKeywordController()
      ..value = TextEditingValue(
        text: initial,
        selection: TextSelection.collapsed(offset: initial.length),
      )
      ..addListener(_complete);
    _bodyKey = ValueNotifier(_computeBodyKey(_textController.value));
    _focusNode = FocusNode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _complete();
      // Request focus immediately on route arrival (`LAYOUT-10` prevents
      // page resize so the IME rises cleanly without post-transition stall).
      _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _tabController
      ..removeListener(_onTabChanged)
      ..dispose();
    _textController.dispose();
    _bodyKey.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_tabController.index == _selectedIndex ||
        _tabController.indexIsChanging) {
      return;
    }
    setState(() => _selectedIndex = _tabController.index);
    _complete();
    widget.onTypeChanged?.call(_textController.text, _types[_selectedIndex]);
  }

  void _submit() {
    final keyword = _textController.text.trim();
    if (keyword.isEmpty) {
      showAppSnackBar(context, context.l10n.searchInputEmpty);
      return;
    }
    _search(keyword);
  }

  /// Searches [keyword] with this session's filter drafts. An id or a pixiv
  /// link stays out of the history; the host's navigation opens what it
  /// names (see [openSearchResults]).
  void _search(String keyword) {
    ref.read(searchAutocompleteProvider.notifier).cancel();
    if (searchShortcutFor(keyword, type) == null) {
      unawaited(ref.read(searchHistoryProvider.notifier).record(keyword));
    }
    widget.onSubmit(_query(keyword));
  }

  SearchQuery _query(String keyword) {
    return searchQueryForType(
      type,
      keyword: keyword,
      illustFilters: _illustFilters,
      novelFilters: _novelFilters,
    );
  }

  /// Per-type filter drafts for this input session. Seeded from the
  /// persisted defaults — or from the surface that handed the session over
  /// (R10) — and edited in place: the submitted query carries this draft,
  /// nothing else writes it.
  late IllustSearchFilters _illustFilters =
      widget.initialIllustFilters ?? ref.read(searchIllustFiltersProvider);
  late NovelSearchFilters _novelFilters =
      widget.initialNovelFilters ?? ref.read(searchNovelFiltersProvider);

  /// The two drafts, for a host handing the session to another input
  /// surface (R10 narrowing).
  IllustSearchFilters get illustFilters => _illustFilters;
  NovelSearchFilters get novelFilters => _novelFilters;

  SearchFilters get _filters =>
      type == SearchResultType.novel ? _novelFilters : _illustFilters;

  Future<void> _editFilters() async {
    final result = await showSearchFilterSheet(context, initial: _filters);
    if (!mounted || result == null) return;
    // The draft belongs to this input session only — persisting it is the
    // result page's "设为默认" job, not the apply button's.
    setState(() {
      switch (result.filters) {
        case final IllustSearchFilters f:
          _illustFilters = f;
        case final NovelSearchFilters f:
          _novelFilters = f;
      }
    });
  }

  Object _computeBodyKey(TextEditingValue value) {
    final text = value.text;
    if (text.trim().isEmpty) return true;
    if (searchShortcutFor(text, type) case final shortcut?) return shortcut;
    if (type == SearchResultType.user) return false;
    final range = keywordAtCaret(value);
    final blank =
        range == null || completionQueryOf(range.textInside(text)).isEmpty;
    return (blank, blank ? '' : otherKeywords(text, range).join('\x00'));
  }

  /// Asks autocomplete for the keyword at the caret whenever the text or
  /// the caret moves to another one. An id or a link opens directly; tag
  /// suggestions for it would only fill the list with noise.
  void _complete() {
    final value = _textController.value;
    _bodyKey.value = _computeBodyKey(value);
    if (type == SearchResultType.user) {
      if (ref.read(searchAutocompleteProvider).keyword.isNotEmpty) {
        ref.read(searchAutocompleteProvider.notifier).update('');
      }
      return;
    }
    final range = keywordAtCaret(value);
    final query = range == null || searchShortcutFor(value.text, type) != null
        ? ''
        : completionQueryOf(range.textInside(value.text));
    // A caret moving within the keyword asks nothing new.
    if (query == ref.read(searchAutocompleteProvider).keyword) return;
    ref.read(searchAutocompleteProvider.notifier).update(query);
  }

  /// Puts [keyword] in the field to edit it further.
  void _fill(String keyword) => _edit(
    TextEditingValue(
      text: keyword,
      selection: TextSelection.collapsed(offset: keyword.length),
    ),
  );

  void _excludeTag(String tag) =>
      _edit(appendExcludedTag(_textController.value, tag));

  void _insertOr() => _edit(insertOrOperator(_textController.value));

  void _edit(TextEditingValue value) {
    _textController.value = value;
    _focusNode.requestFocus();
  }

  void _clear() {
    _textController.clear();
    _focusNode.requestFocus();
  }

  Widget _clearSearchAction() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _textController,
      builder: (context, value, _) {
        final empty = value.text.isEmpty;
        final iconColor = ParfaitTheme.of(context).colors.textSecondary;
        return DirectOpacity(
          opacity: empty ? 0 : 1,
          child: IgnorePointer(
            ignoring: empty,
            child: ExcludeSemantics(
              excluding: empty,
              child: ParfaitButton.iconCircle(
                tooltip: context.l10n.searchClear,
                foregroundColor: iconColor,
                onPressed: empty ? null : _clear,
                icon: UiIcons.close,
              ),
            ),
          ),
        );
      },
    );
  }

  /// M3 SearchBar look, inline behaviour: no SearchAnchor view. The type
  /// tabs and the filter button must stay visible while typing, and the
  /// suggestions render in the host's body exactly like the pre-M3 page did.
  ///
  /// Keywords a space has closed sit on pills ([SearchKeywordPills]); the
  /// pills lie between the field's fill and its text, so the bar paints
  /// no fill of its own.
  Widget _buildSearchBar(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final iconColor = colors.textSecondary;
    final surfaceColor = widget.workspaceField
        ? SurfaceScope.resolveSurface(context, level: SurfaceLevel.group)
        : SurfaceScope.resolveSurface(context, level: SurfaceLevel.inset);
    final bar = ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: SearchFieldButton.height,
        maxWidth: SearchFieldButton.maxWidth,
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          start: ParfaitSpacing.md,
          end: ParfaitSpacing.xs,
        ),
        child: Row(
          children: [
            Icon(AppIcons.search, color: iconColor, size: 20),
            const SizedBox(width: ParfaitSpacing.sm),
            Expanded(
              child: ParfaitTextField(
                controller: _textController,
                focusNode: _focusNode,
                hintText: context.l10n.searchBarHint,
                borderless: true,
                onSubmitted: (_) => _submit(),
                textInputAction: TextInputAction.search,
              ),
            ),
            _clearSearchAction(),
          ],
        ),
      ),
    );
    final decoration = widget.workspaceField
        ? ShapeDecoration(
            color: surfaceColor,
            shape: ParfaitShape.superellipse(
              ParfaitShape.control,
              side: BorderSide(color: colors.divider),
            ),
          )
        : ShapeDecoration(color: surfaceColor, shape: const StadiumBorder());
    return DecoratedBox(
      decoration: decoration,
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: _textController,
        builder: (context, value, bar) => SearchKeywordPills(
          text: value.text,
          finishedOnly: true,
          child: bar!,
        ),
        child: bar,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final supportsFilters = type != SearchResultType.user;
    return widget.builder(
      context,
      SearchInputEngineParts(
        field: _buildSearchBar(context),
        tabs: ParfaitTabBar(
          controller: _tabController,
          labels: [
            for (final type in _types) searchText(context, type.labelKey),
          ],
        ),
        filterButton: SearchFilterButton(
          filters: supportsFilters ? _filters : IllustSearchFilters.defaults,
          muted: !supportsFilters,
          onPressed: supportsFilters
              ? _editFilters
              : () => showAppSnackBar(
                  context,
                  context.l10n.searchUserFiltersUnavailable,
                ),
        ),
        body: ValueListenableBuilder<Object>(
          valueListenable: _bodyKey,
          builder: (context, _, _) => _SearchInputBody(
            controller: _textController,
            type: type,
            onSearch: _search,
            onFill: _fill,
            onExcludeTag: _excludeTag,
            onInsertOr: _insertOr,
            onComplete: _edit,
            onShortcut: widget.onShortcut,
            shrinkWrap: widget.shrinkWrapBody,
          ),
        ),
      ),
    );
  }
}

/// Below the input: where to start while the field is empty, the
/// suggestions for the keyword at the caret, or the work or user an id or
/// a link opens.
///
/// A suggestion, a recent search or a trending tag searches on tap; a
/// long press (or a suggestion's trailing button) puts it in the field to
/// edit instead. A suggestion stands in for the keyword at the caret: a
/// tap searches the whole query with it, and putting it in the field adds
/// a space for the next keyword.
class _SearchInputBody extends ConsumerWidget {
  const _SearchInputBody({
    required this.controller,
    required this.type,
    required this.onSearch,
    required this.onFill,
    required this.onExcludeTag,
    required this.onInsertOr,
    required this.onComplete,
    this.onShortcut,
    this.shrinkWrap = false,
  });

  final TextEditingController controller;
  final SearchResultType type;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onFill;
  final ValueChanged<String> onExcludeTag;
  final VoidCallback onInsertOr;
  final ValueChanged<TextEditingValue> onComplete;

  /// The host's own handling of an id or a link; the full page swaps itself
  /// for what it names, the docked panel closes first (R10).
  final ValueChanged<SearchShortcut>? onShortcut;
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Watched before any return: the autocomplete state lives only while
    // the page listens.
    final state = ref.watch(searchAutocompleteProvider);
    final value = controller.value;
    final text = value.text;
    if (text.trim().isEmpty) {
      return _SearchStart(
        type: type,
        onSearch: onSearch,
        onFill: onFill,
        onExcludeTag: onExcludeTag,
        shrinkWrap: shrinkWrap,
      );
    }
    final shortcut = searchShortcutFor(text, type);
    if (shortcut != null) {
      return ListView(
        shrinkWrap: shrinkWrap,
        padding: EdgeInsets.only(
          top: ParfaitSpacing.sm,
          bottom: ParfaitSpacing.sm + MediaQuery.viewInsetsOf(context).bottom,
        ),
        children: [
          ParfaitRow(
            leading: const Icon(AppIcons.externalLink),
            title: Text(_shortcutLabel(context, shortcut)),
            onTap: () {
              if (onShortcut case final open?) {
                open(shortcut);
              } else {
                unawaited(swapToSearchShortcut(context, shortcut));
              }
            },
          ),
        ],
      );
    }
    if (type == SearchResultType.user) {
      return const SizedBox.shrink();
    }
    final operatorBar = SearchOperatorBar(
      onInsertOr: onInsertOr,
      onInsertExclude: () {
        final current = controller.value.text;
        final trimmed = current.trimRight();
        final next = trimmed.isEmpty
            ? '-'
            : trimmed.endsWith('-')
            ? current
            : '$trimmed -';
        onComplete(
          TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          ),
        );
      },
    );
    final keyword = keywordAtCaret(value);
    // Right after a space, `OR`, or a bare exclusion '-': no tag query started yet.
    if (keyword == null ||
        completionQueryOf(keyword.textInside(text)).isEmpty) {
      return Align(
        alignment: AlignmentDirectional.topStart,
        heightFactor: shrinkWrap ? 1 : null,
        child: operatorBar,
      );
    }
    Widget wrapWithOperators(Widget child) => Column(
      mainAxisSize: shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        operatorBar,
        Flexible(fit: shrinkWrap ? FlexFit.loose : FlexFit.tight, child: child),
      ],
    );
    Widget centered(Widget child) => Builder(
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          top: shrinkWrap ? ParfaitSpacing.xl : 0,
          bottom:
              (shrinkWrap ? ParfaitSpacing.xl : 0) +
              MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Center(heightFactor: shrinkWrap ? 1 : null, child: child),
      ),
    );
    if (state.loading) {
      return wrapWithOperators(
        shrinkWrap
            ? centered(const ParfaitSpinner())
            : Builder(
                builder: (context) => Padding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.viewInsetsOf(context).bottom,
                  ),
                  child: const FeedLoading(),
                ),
              ),
      );
    }
    if (state.error != null) {
      void retry() =>
          ref.read(searchAutocompleteProvider.notifier).update(state.keyword);
      return wrapWithOperators(
        shrinkWrap
            ? RetryOnNetworkRestore(
                error: state.error!,
                onRetry: retry,
                child: Builder(
                  builder: (context) => Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      ParfaitSpacing.lg,
                      ParfaitSpacing.sm,
                      ParfaitSpacing.sm,
                      ParfaitSpacing.sm +
                          MediaQuery.viewInsetsOf(context).bottom,
                    ),
                    child: Row(
                      children: [
                        Expanded(child: Text(context.l10n.searchLoadFailed)),
                        ParfaitButton.quiet(
                          onPressed: retry,
                          child: Text(context.l10n.searchRetry),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : Builder(
                builder: (context) => Padding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.viewInsetsOf(context).bottom,
                  ),
                  child: FeedError(
                    title: context.l10n.searchLoadFailed,
                    error: state.error!,
                    retryLabel: context.l10n.searchRetry,
                    onRetry: retry,
                    scrollable: false,
                  ),
                ),
              ),
      );
    }
    final present = otherKeywords(text, keyword);
    final suggestions = [
      for (final suggestion in state.suggestions)
        if (!present.contains(suggestion.keyword)) suggestion,
    ];
    if (suggestions.isEmpty) {
      return wrapWithOperators(
        centered(Text(context.l10n.searchNoSuggestions)),
      );
    }
    void complete(String s, {bool exclude = false, bool submit = false}) {
      final live = controller.value;
      if (keywordAtCaret(live) case final range?) {
        final next = replaceKeyword(
          live,
          range,
          s,
          thenSeparate: !submit,
          exclude: exclude,
        );
        submit ? onSearch(next.text.trim()) : onComplete(next);
      }
    }

    // No dividers: rows of one list, like M3's search view.
    return wrapWithOperators(
      ListView.builder(
        shrinkWrap: shrinkWrap,
        padding: const EdgeInsets.only(top: ParfaitSpacing.sm),
        itemCount: suggestions.length + 1,
        semanticChildCount: suggestions.length,
        itemBuilder: (context, index) {
          if (index == suggestions.length) {
            return ExcludeSemantics(
              child: Builder(
                builder: (context) => SizedBox(
                  height:
                      ParfaitSpacing.sm +
                      MediaQuery.viewInsetsOf(context).bottom,
                ),
              ),
            );
          }
          final suggestion = suggestions[index];
          return Semantics(
            onLongPressHint: context.l10n.searchSuggestionFill,
            child: ParfaitRow(
              leading: const Icon(AppIcons.search),
              title: Text(suggestion.displayName),
              subtitle: suggestion.translatedName == null
                  ? null
                  : Text(suggestion.keyword),
              onTap: () => complete(suggestion.keyword, submit: true),
              onLongPress: () {
                AppHaptics.longPress();
                complete(suggestion.keyword);
              },
              trailing: EdgeIconButtons(
                children: [
                  ParfaitButton.iconCircle(
                    tooltip: context.l10n.searchExcludeTag,
                    onPressed: () =>
                        complete(suggestion.keyword, exclude: true),
                    icon: UiIcons.removeCircle,
                  ),
                  ParfaitButton.iconCircle(
                    tooltip: context.l10n.searchSuggestionFill,
                    onPressed: () => complete(suggestion.keyword),
                    icon: UiIcons.fillSuggestion,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  static String _shortcutLabel(BuildContext context, SearchShortcut shortcut) {
    final id = shortcut.id;
    return switch (shortcut.kind) {
      SearchShortcutKind.illust => context.l10n.searchOpenIllust(id),
      SearchShortcutKind.novel => context.l10n.searchOpenNovel(id),
      SearchShortcutKind.user => context.l10n.searchOpenUser(id),
    };
  }
}

/// The empty input's start points: recent searches, then the selected
/// kind's trending tags (users have none).
class _SearchStart extends ConsumerWidget {
  const _SearchStart({
    required this.type,
    required this.onSearch,
    required this.onFill,
    required this.onExcludeTag,
    this.shrinkWrap = false,
  });

  final SearchResultType type;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onFill;
  final ValueChanged<String> onExcludeTag;
  final bool shrinkWrap;

  /// Two or three rows of tags on a phone; the full grid is on the search
  /// tab.
  static const _trendingShown = 12;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final history = ref.watch(searchHistoryProvider);
    final pinned = ref.watch(searchHistoryPinnedProvider);
    final trending = type == SearchResultType.user
        ? const <TrendingTag>[]
        : ref.watch(trendingTagsProvider(type)).value ?? const <TrendingTag>[];
    if (history.isEmpty && trending.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Center(
          heightFactor: shrinkWrap ? 1 : null,
          child: Padding(
            padding: const EdgeInsets.all(ParfaitSpacing.xl),
            child: Text(
              l10n.searchHint,
              textAlign: TextAlign.center,
              style: ParfaitTheme.of(context).typography.bodyLarge,
            ),
          ),
        ),
      );
    }
    void fillWithHaptic(String keyword) {
      AppHaptics.longPress();
      onFill(keyword);
    }

    return ListView(
      shrinkWrap: shrinkWrap,
      padding: EdgeInsets.zero,
      children: [
        if (history.isNotEmpty) ...[
          SearchSectionHeader(
            title: l10n.searchHistoryTitle,
            trailing: ParfaitButton.quiet(
              onPressed: () => unawaited(_confirmClear(context, ref)),
              child: Text(l10n.searchHistoryClear),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.lg),
            child: Wrap(
              spacing: ParfaitSpacing.sm,
              runSpacing: ParfaitSpacing.sm,
              children: [
                for (final keyword in history)
                  SearchHistoryChip(
                    keyword: keyword,
                    pinned: pinned.contains(keyword),
                    onTap: () => onSearch(keyword),
                    onLongPress: () => fillWithHaptic(keyword),
                    onExclude: () => onExcludeTag(keyword),
                    onTogglePin: () => unawaited(
                      ref
                          .read(searchHistoryProvider.notifier)
                          .togglePin(keyword),
                    ),
                    onDeleted: () => unawaited(_remove(context, ref, keyword)),
                  ),
              ],
            ),
          ),
        ],
        if (trending.isNotEmpty) ...[
          SearchSectionHeader(title: l10n.searchTrending),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.md),
            child: TagChips(
              children: [
                for (final tag in trending.take(_trendingShown))
                  TagChip(
                    label: tag.name,
                    translated: tag.translatedName,
                    onTap: () => onSearch(tag.name),
                    onLongPress: () => fillWithHaptic(tag.name),
                    onSecondaryTapAt: (position) => unawaited(
                      showDisplayActions(
                        context,
                        position: position,
                        onLongPress: () => fillWithHaptic(tag.name),
                        actions: [
                          DisplayAction(
                            icon: UiIcons.fillSuggestion,
                            label: l10n.searchSuggestionFill,
                            onSelected: () => fillWithHaptic(tag.name),
                          ),
                          DisplayAction(
                            icon: UiIcons.removeCircle,
                            label: l10n.searchExcludeTag,
                            onSelected: () => onExcludeTag(tag.name),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
        Builder(
          builder: (context) => SizedBox(
            height: ParfaitSpacing.xl + MediaQuery.viewInsetsOf(context).bottom,
          ),
        ),
      ],
    );
  }

  static Future<void> _remove(
    BuildContext context,
    WidgetRef ref,
    String keyword,
  ) async {
    final removed = await ref
        .read(searchHistoryProvider.notifier)
        .remove(keyword);
    if (removed == null || !context.mounted) return;
    showUndoSnackBar(
      context,
      context.l10n.searchHistoryRemoved,
      onUndo: (container) => container
          .read(searchHistoryProvider.notifier)
          .restore(keyword, removed.index, pinIndex: removed.pinIndex),
    );
  }

  /// Clearing every entry has no undo, so it asks first.
  static Future<void> _confirmClear(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n;
    final confirmed = await showAppConfirmDialog(
      context,
      content: l10n.searchHistoryClearConfirm,
      confirmLabel: l10n.searchHistoryClear,
      quietConfirm: true,
    );
    if (!confirmed) return;
    await ref.read(searchHistoryProvider.notifier).clear();
  }
}
