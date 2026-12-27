import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/motion/app_overlays.dart';
import '../../app/ui/ui.dart';
import '../../core/log.dart';
import '../../core/network/data_worker.dart';
import '../../core/novel/novel_entity.dart';
import '../../l10n/context.dart';

/// Maximum matches returned per scan so huge local TXT files stay responsive.
const int kMaxNovelSearchMatches = 500;

/// One match inside a local novel paragraph with its surrounding snippet.
class NovelSearchMatch {
  const NovelSearchMatch({
    required this.paragraphId,
    required this.offset,
    required this.length,
    required this.snippet,
    required this.highlightStart,
  });

  final String paragraphId;
  final int offset;
  final int length;
  final String snippet;
  final int highlightStart;
}

/// Case-insensitive substring scan across [paragraphs], capped at [maxMatches].
List<NovelSearchMatch> findNovelTextMatches(
  List<NovelParagraph> paragraphs,
  String query, {
  int maxMatches = kMaxNovelSearchMatches,
}) {
  final trimmed = query.trim();
  if (trimmed.isEmpty || maxMatches <= 0) return const [];
  final needle = trimmed.toLowerCase();
  const contextChars = 24;
  final matches = <NovelSearchMatch>[];
  for (final paragraph in paragraphs) {
    if (matches.length >= maxMatches) break;
    final raw = paragraph.text;
    if (raw.isEmpty) continue;
    final lower = raw.toLowerCase();
    var from = 0;
    while (matches.length < maxMatches &&
        from <= lower.length - needle.length) {
      final hit = lower.indexOf(needle, from);
      if (hit < 0) break;
      final matchStart = lower.length == raw.length
          ? hit
          : hit.clamp(0, raw.length);
      final matchEnd = (matchStart + needle.length).clamp(
        matchStart,
        raw.length,
      );
      final snippetStart = math.max(0, matchStart - contextChars);
      final snippetEnd = math.min(raw.length, matchEnd + contextChars);
      final hasPrefix = snippetStart > 0;
      final hasSuffix = snippetEnd < raw.length;
      final snippet =
          '${hasPrefix ? '…' : ''}'
          '${raw.substring(snippetStart, snippetEnd)}'
          '${hasSuffix ? '…' : ''}';
      final highlightStart = (matchStart - snippetStart) + (hasPrefix ? 1 : 0);
      matches.add(
        NovelSearchMatch(
          paragraphId: paragraph.id,
          offset: matchStart,
          length: matchEnd - matchStart,
          snippet: snippet,
          highlightStart: highlightStart,
        ),
      );
      from = hit + math.max(1, needle.length);
    }
  }
  return matches;
}

List<NovelSearchMatch> _findNovelTextMatchesTask(
  (List<NovelParagraph>, String, int) input,
) => findNovelTextMatches(input.$1, input.$2, maxMatches: input.$3);

/// Full-text search sheet over a novel's paragraphs.
class NovelSearchSheet extends ConsumerStatefulWidget {
  const NovelSearchSheet({
    super.key,
    required this.paragraphs,
    required this.onMatchSelected,
  });

  final List<NovelParagraph> paragraphs;
  final ValueChanged<NovelSearchMatch> onMatchSelected;

  @override
  ConsumerState<NovelSearchSheet> createState() => _NovelSearchSheetState();
}

class _NovelSearchSheetState extends ConsumerState<NovelSearchSheet> {
  static const _searchDebounce = Duration(milliseconds: 150);
  static const _inlineParagraphLimit = 256;
  static const _inlineCharLimit = 16384;

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  Timer? _debounce;
  bool _hasInput = false;
  bool _useWorker = false;
  String _query = '';
  int _searchGen = 0;
  List<NovelSearchMatch> _matches = const [];

  @override
  void initState() {
    super.initState();
    _useWorker = _shouldUseWorker(widget.paragraphs);
  }

  @override
  void didUpdateWidget(NovelSearchSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.paragraphs, widget.paragraphs)) {
      _searchGen++;
      _useWorker = _shouldUseWorker(widget.paragraphs);
      final pending = _controller.text.trim();
      if (pending.isNotEmpty) {
        _debounce?.cancel();
        _debounce = null;
        _query = '';
        _applyQuery(pending);
      }
    }
  }

  static bool _shouldUseWorker(List<NovelParagraph> paragraphs) {
    if (paragraphs.length >= _inlineParagraphLimit) return true;
    var chars = 0;
    for (final p in paragraphs) {
      chars += p.text.length;
      if (chars >= _inlineCharLimit) return true;
    }
    return false;
  }

  @override
  void dispose() {
    _searchGen++;
    _debounce?.cancel();
    _debounce = null;
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _applyQuery(String trimmed) {
    if (!mounted) return;
    if (trimmed.isEmpty) {
      _searchGen++;
      if (_query.isEmpty && _matches.isEmpty) return;
      setState(() {
        _query = '';
        _matches = const [];
      });
      return;
    }
    if (trimmed == _query) return;
    final gen = ++_searchGen;
    if (!_useWorker) {
      setState(() {
        _query = trimmed;
        _matches = findNovelTextMatches(widget.paragraphs, trimmed);
      });
      return;
    }
    final worker = ref.read(dataWorkerProvider);
    final paragraphs = widget.paragraphs;
    unawaited(
      worker
          .run(_findNovelTextMatchesTask, (
            paragraphs,
            trimmed,
            kMaxNovelSearchMatches,
          ), label: 'novel.search')
          .then(
            (matches) {
              if (!mounted || gen != _searchGen) return;
              setState(() {
                _query = trimmed;
                _matches = matches;
              });
            },
            onError: (Object error, StackTrace _) {
              if (!mounted || gen != _searchGen) return;
              log('novel search worker failed: $error');
              setState(() {
                _query = trimmed;
                _matches = findNovelTextMatches(paragraphs, trimmed);
              });
            },
          ),
    );
  }

  void _onQueryChanged(String value) {
    final trimmed = value.trim();
    final hasInput = trimmed.isNotEmpty;
    if (hasInput != _hasInput) setState(() => _hasInput = hasInput);
    _debounce?.cancel();
    if (!hasInput) {
      _debounce = null;
      _applyQuery('');
      return;
    }
    _debounce = Timer(_searchDebounce, () {
      _debounce = null;
      _applyQuery(trimmed);
    });
  }

  void _clearQuery() {
    _debounce?.cancel();
    _debounce = null;
    _controller.clear();
    if (_hasInput) setState(() => _hasInput = false);
    _applyQuery('');
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final parfait = ParfaitTheme.of(context);
    final colors = parfait.colors;
    final wide = useWideOverlay(context);
    final hasQuery = _query.isNotEmpty;
    final hasMatches = _matches.isNotEmpty;
    final expandResults = wide || hasMatches;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;

    final body = Column(
      mainAxisSize: expandResults ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            ParfaitSpacing.xl,
            wide ? ParfaitSpacing.lg : 0,
            wide ? ParfaitSpacing.md : ParfaitSpacing.xl,
            ParfaitSpacing.sm,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l10n.novelSearchTooltip,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: parfait.typography.titleMedium.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
              ),
              if (wide)
                ParfaitButton.iconCircle(
                  tooltip: l10n.closeButtonTooltip,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: UiIcons.close,
                  diameter: 36,
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.xl),
          child: ParfaitTextField(
            controller: _controller,
            focusNode: _focusNode,
            autofocus: true,
            hintText: l10n.novelSearchHint,
            textInputAction: TextInputAction.search,
            prefix: Icon(
              AppIcons.search,
              size: 18,
              color: colors.textSecondary,
            ),
            suffix: _hasInput
                ? ParfaitButton.iconCircle(
                    tooltip: l10n.clearSearchTooltip,
                    onPressed: _clearQuery,
                    icon: UiIcons.close,
                    diameter: 32,
                  )
                : null,
            onChanged: _onQueryChanged,
          ),
        ),
        if (hasQuery && _matches.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              ParfaitSpacing.xl,
              ParfaitSpacing.sm,
              ParfaitSpacing.xl,
              ParfaitSpacing.xs,
            ),
            child: Text(
              l10n.novelSearchMatches(_matches.length),
              style: parfait.typography.bodySmall
                  .copyWith(color: colors.textSecondary)
                  .tabular,
            ),
          ),
        if (hasQuery && _matches.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: ParfaitSpacing.xl,
              vertical: ParfaitSpacing.xxl,
            ),
            child: Center(
              child: Text(
                l10n.searchNoResults,
                style: parfait.typography.bodyMedium.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
          )
        else if (hasMatches)
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(
                ParfaitSpacing.md,
                ParfaitSpacing.xs,
                ParfaitSpacing.md,
                ParfaitSpacing.xl,
              ),
              itemCount: _matches.length,
              separatorBuilder: (_, _) => const ParfaitDivider(
                indent: ParfaitSpacing.md,
                endIndent: ParfaitSpacing.md,
              ),
              itemBuilder: (context, index) {
                final match = _matches[index];
                return _SearchMatchRow(
                  match: match,
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onMatchSelected(match);
                  },
                );
              },
            ),
          )
        else
          const SizedBox(height: ParfaitSpacing.xl),
      ],
    );

    return SafeArea(
      top: wide,
      bottom: true,
      child: wide
          ? body
          : hasMatches
          ? SizedBox(height: maxHeight, child: body)
          : ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: body,
            ),
    );
  }
}

class _SearchMatchRow extends StatelessWidget {
  const _SearchMatchRow({required this.match, required this.onTap});

  final NovelSearchMatch match;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final parfait = ParfaitTheme.of(context);
    final colors = parfait.colors;
    final baseStyle = parfait.typography.bodyMedium.copyWith(
      color: colors.textPrimary,
    );
    final snippet = match.snippet;
    final start = match.highlightStart.clamp(0, snippet.length);
    final end = (start + match.length).clamp(start, snippet.length);
    return ParfaitRow(
      onTap: onTap,
      title: Text.rich(
        TextSpan(
          style: baseStyle,
          children: [
            if (start > 0) TextSpan(text: snippet.substring(0, start)),
            if (end > start)
              TextSpan(
                text: snippet.substring(start, end),
                style: TextStyle(
                  color: colors.accentText,
                  fontWeight: FontWeight.w700,
                ),
              ),
            if (end < snippet.length) TextSpan(text: snippet.substring(end)),
          ],
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
