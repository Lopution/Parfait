import 'dart:math' as math;

import '../network/api_error.dart';
import '../network/compat/network_contracts.dart';
import 'novel_markup.dart';

class NovelMarkupParser {
  const NovelMarkupParser({
    this.budget = const NovelMarkupBudget(),
    this.images = false,
  });

  final NovelMarkupBudget budget;

  /// Whether valid image markers become image blocks: a pixiv body's do,
  /// whatever its payload holds (one that cannot be shown says so on its
  /// page). Off, they stay visible text, as in a local file.
  final bool images;

  /// The single-bracket markers that carry a payload, up to their `]`.
  static const _payloadMarkers = [
    '[chapter:',
    '[jump:',
    '[uploadedimage:',
    '[pixivimage:',
  ];

  static final _pixivImageIdentifier = RegExp(r'^(\d{1,18})(?:-(\d{1,4}))?$');
  static final _uploadedImageIdentifier = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$',
  );

  NovelMarkupDocument parse(
    String source, {
    NetworkCancelSignal? cancelToken,
    NovelMarkupProgressCallback? onProgress,
  }) {
    final scanned = _scanSync(
      source,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
    return _buildDocument(source.length, scanned);
  }

  Future<NovelMarkupParseResult> parseCancellable(
    String source, {
    NetworkCancelSignal? cancelToken,
    NovelMarkupProgressCallback? onProgress,
  }) async {
    final scanned = await _scanAsync(
      source,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
    final document = _buildDocument(source.length, scanned);
    final progress = NovelMarkupProgress(
      processedUnits: scanned.processedUnits,
      totalUnits: source.length,
      tokenCount: scanned.tokens.length,
      chunkIndex: scanned.chunkIndex,
      isComplete: true,
      budgetExceeded: scanned.budgetExceeded,
    );
    return NovelMarkupParseResult(document: document, progress: progress);
  }

  NovelMarkupDocument _buildDocument(
    int sourceLength,
    _NovelScanResult scanned,
  ) => NovelMarkupDocument.fromScan(
    sourceLength: sourceLength,
    scannedTokens: scanned.tokens,
    scannedDiagnostics: scanned.diagnostics,
    budgetExceeded: scanned.budgetExceeded,
    maxDiagnostics: budget.maxDiagnostics,
    images: images,
  );

  _NovelScanResult _scanSync(
    String source, {
    required NetworkCancelSignal? cancelToken,
    required NovelMarkupProgressCallback? onProgress,
  }) {
    final session = _NovelScanSession(
      parser: this,
      source: source,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
    while (session.advanceChunk()) {}
    return session.finish();
  }

  Future<_NovelScanResult> _scanAsync(
    String source, {
    required NetworkCancelSignal? cancelToken,
    required NovelMarkupProgressCallback? onProgress,
  }) async {
    final session = _NovelScanSession(
      parser: this,
      source: source,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
    while (session.advanceChunk()) {
      await Future<void>.delayed(Duration.zero);
    }
    _checkCancelled(cancelToken);
    return session.finish();
  }

  _ScannedNovelToken _scanOne(
    String source,
    int cursor,
    int sourceLimit,
    _NovelScanAccumulator accumulator,
  ) {
    final singleEnd = _singleMarkerEnd(
      source,
      cursor,
      sourceLimit,
      accumulator,
    );
    if (singleEnd != null) {
      return _ScannedNovelToken(
        token: _parseMarker(
          source.substring(cursor, singleEnd),
          source.substring(cursor + 1, singleEnd - 1),
          cursor,
          accumulator,
        ),
        end: singleEnd,
      );
    }
    if (!source.startsWith('[[', cursor)) {
      // A text token never passes the chunk, so a marker past it is moot.
      final window = math.min(sourceLimit, cursor + budget.chunkSize);
      final marker = _nextMarker(
        source,
        cursor,
        window,
        sourceLimit,
        accumulator,
      );
      final end = (marker ?? window).clamp(cursor + 1, window);
      return _ScannedNovelToken(
        token: NovelTextToken(
          source.substring(cursor, end),
          sourceOffset: cursor,
        ),
        end: end,
      );
    }

    final markerEnd = _findMarkerEnd(source, cursor, sourceLimit);
    if (markerEnd == null) {
      final raw = source.substring(cursor, sourceLimit);
      accumulator.add(
        kind: NovelMarkupIssueKind.malformed,
        message: 'unterminated novel marker',
        sourceOffset: cursor,
        rawName: 'malformed',
      );
      return _ScannedNovelToken(
        token: NovelUnknownToken(
          rawName: 'malformed',
          payload: raw,
          rawText: raw,
          sourceOffset: cursor,
          isMalformed: true,
          attributes: {'payload': raw, 'reason': 'unterminated'},
        ),
        end: sourceLimit,
      );
    }
    final raw = source.substring(cursor, markerEnd);
    if (raw.length > budget.maxMarkerUnits) {
      accumulator.add(
        kind: NovelMarkupIssueKind.budgetExceeded,
        message: 'novel marker exceeds maxMarkerUnits',
        sourceOffset: cursor,
        rawName: 'budget_exceeded',
      );
      return _ScannedNovelToken(
        token: NovelUnknownToken(
          rawName: 'oversized_marker',
          payload: raw.substring(0, budget.maxMarkerUnits),
          rawText: raw.substring(0, budget.maxMarkerUnits),
          sourceOffset: cursor,
          isMalformed: true,
          attributes: {
            'payload': raw.substring(0, budget.maxMarkerUnits),
            'truncated': 'true',
          },
        ),
        end: markerEnd,
      );
    }
    return _ScannedNovelToken(
      token: _parseMarker(
        raw,
        source.substring(cursor + 2, markerEnd - 2),
        cursor,
        accumulator,
      ),
      end: markerEnd,
    );
  }

  NovelMarkupToken _parseMarker(
    String raw,
    String content,
    int sourceOffset,
    _NovelScanAccumulator accumulator,
  ) {
    final colon = content.indexOf(':');
    if (colon < 0) {
      if (content.trim().toLowerCase() == 'newpage') {
        return NovelNewPageToken(
          rawText: raw,
          sourceOffset: sourceOffset,
          attributes: const {'payload': ''},
        );
      }
      return _unknown(
        rawName: content.trim().isEmpty ? 'malformed' : content.trim(),
        payload: '',
        rawText: raw,
        sourceOffset: sourceOffset,
        isMalformed: true,
        accumulator: accumulator,
        message: 'novel marker is missing a colon payload',
      );
    }
    final rawName = content.substring(0, colon).trim();
    final payload = content.substring(colon + 1);
    if (rawName.isEmpty) {
      return _unknown(
        rawName: 'malformed',
        payload: payload,
        rawText: raw,
        sourceOffset: sourceOffset,
        isMalformed: true,
        accumulator: accumulator,
        message: 'novel marker name is empty',
      );
    }
    final name = rawName.toLowerCase();
    final attributes = _attributes(payload);
    switch (name) {
      case 'newpage':
        if (payload.isNotEmpty) {
          return _unknown(
            rawName: rawName,
            payload: payload,
            rawText: raw,
            sourceOffset: sourceOffset,
            isMalformed: true,
            accumulator: accumulator,
            message: 'newpage does not accept a payload',
          );
        }
        return NovelNewPageToken(
          rawText: raw,
          sourceOffset: sourceOffset,
          attributes: attributes,
        );
      case 'chapter':
        if (payload.trim().isEmpty || payload.contains('[[')) {
          return _unknown(
            rawName: rawName,
            payload: payload,
            rawText: raw,
            sourceOffset: sourceOffset,
            isMalformed: true,
            accumulator: accumulator,
            message: 'chapter title is malformed',
          );
        }
        return NovelChapterToken(
          title: payload.trim(),
          rawText: raw,
          sourceOffset: sourceOffset,
          attributes: {...attributes, 'title': payload.trim()},
        );
      case 'rb':
        final pair = _splitLabelTarget(payload);
        if (pair == null || pair.$1.isEmpty || pair.$2.isEmpty) {
          accumulator.add(
            kind: NovelMarkupIssueKind.invalidRuby,
            message: 'ruby marker requires base > annotation',
            sourceOffset: sourceOffset,
            rawName: rawName,
          );
          return NovelRubyToken(
            baseText: payload,
            annotation: '',
            rawText: raw,
            sourceOffset: sourceOffset,
            error: 'ruby marker requires base > annotation',
            attributes: attributes,
          );
        }
        return NovelRubyToken(
          baseText: pair.$1,
          annotation: pair.$2,
          rawText: raw,
          sourceOffset: sourceOffset,
          attributes: {...attributes, 'base': pair.$1, 'annotation': pair.$2},
        );
      case 'jump':
        return _jumpToken(
          rawName: rawName,
          rawText: raw,
          payload: payload,
          sourceOffset: sourceOffset,
          accumulator: accumulator,
          attributes: attributes,
          allowPage: true,
        );
      case 'jumpuri':
      case 'jumpurl':
        return _jumpToken(
          rawName: rawName,
          rawText: raw,
          payload: payload,
          sourceOffset: sourceOffset,
          accumulator: accumulator,
          attributes: attributes,
          allowPage: false,
        );
      case 'pixivimage':
        // A work, or one page of a set: `id` or `id-page`.
        final identifier = payload.trim();
        final match = _pixivImageIdentifier.firstMatch(identifier);
        final id = match == null ? null : int.tryParse(match[1]!);
        final page = match?[2] == null ? null : int.tryParse(match![2]!);
        if (id == null || id <= 0 || (page != null && page <= 0)) {
          accumulator.add(
            kind: NovelMarkupIssueKind.invalidImage,
            message: 'pixivimage requires a work id and an optional page',
            sourceOffset: sourceOffset,
            rawName: rawName,
          );
          return NovelPixivImageToken(
            identifier: identifier,
            illustId: null,
            rawText: raw,
            sourceOffset: sourceOffset,
            error: 'invalid Pixiv image identifier',
            attributes: attributes,
          );
        }
        return NovelPixivImageToken(
          identifier: identifier,
          illustId: id,
          page: page,
          rawText: raw,
          sourceOffset: sourceOffset,
          attributes: attributes,
        );
      case 'uploadedimage':
        final identifier = payload.trim();
        final valid = _uploadedImageIdentifier.hasMatch(identifier);
        if (!valid) {
          accumulator.add(
            kind: NovelMarkupIssueKind.invalidImage,
            message: 'uploadedimage identifier is not allowlisted',
            sourceOffset: sourceOffset,
            rawName: rawName,
          );
        }
        return NovelUploadedImageToken(
          identifier: identifier,
          rawText: raw,
          sourceOffset: sourceOffset,
          error: valid ? null : 'invalid uploaded image identifier',
          attributes: attributes,
        );
      default:
        return _unknown(
          rawName: rawName,
          payload: payload,
          rawText: raw,
          sourceOffset: sourceOffset,
          isMalformed: content.contains('[['),
          accumulator: accumulator,
          message: content.contains('[[')
              ? 'nested novel marker is unsupported'
              : 'novel marker is not supported',
          attributes: attributes,
        );
    }
  }

  NovelJumpToken _jumpToken({
    required String rawName,
    required String rawText,
    required String payload,
    required int sourceOffset,
    required _NovelScanAccumulator accumulator,
    required Map<String, String> attributes,
    required bool allowPage,
  }) {
    final pair = _splitLabelTarget(payload);
    final label = pair?.$1 ?? '';
    final targetText = (pair?.$2 ?? payload).trim();
    NovelJumpTarget? target;
    String? error;
    final page = int.tryParse(targetText);
    if (allowPage && page != null && page > 0 && '$page' == targetText) {
      target = NovelPageJumpTarget(page);
    } else {
      final uri = Uri.tryParse(targetText);
      final destination = uri == null
          ? null
          : PixivDestinationRegistry().resolve(
              uri,
              PixivDestinationPurpose.pixivWeb,
            );
      if (destination != null) {
        target = NovelUriJumpTarget(destination.uri);
      } else {
        error = allowPage
            ? 'jump target must be a positive page or allowlisted Pixiv URI'
            : 'jump target must be an allowlisted Pixiv URI';
      }
    }
    if (target == null) {
      accumulator.add(
        kind: NovelMarkupIssueKind.invalidJump,
        message: error!,
        sourceOffset: sourceOffset,
        rawName: rawName,
      );
    }
    return NovelJumpToken(
      label: label,
      targetText: targetText,
      target: target,
      rawName: rawName,
      rawText: rawText,
      sourceOffset: sourceOffset,
      error: error,
      attributes: {...attributes, 'label': label, 'target': targetText},
    );
  }

  NovelUnknownToken _unknown({
    required String rawName,
    required String payload,
    required String rawText,
    required int sourceOffset,
    required bool isMalformed,
    required _NovelScanAccumulator accumulator,
    required String message,
    Map<String, String>? attributes,
  }) {
    accumulator.add(
      kind: isMalformed
          ? NovelMarkupIssueKind.malformed
          : NovelMarkupIssueKind.unknown,
      message: message,
      sourceOffset: sourceOffset,
      rawName: rawName,
    );
    return NovelUnknownToken(
      rawName: rawName,
      payload: payload,
      rawText: rawText,
      sourceOffset: sourceOffset,
      isMalformed: isMalformed,
      attributes: attributes ?? _attributes(payload),
    );
  }

  static Map<String, String> _attributes(String payload) =>
      Map.unmodifiable({'payload': payload});

  static (String, String)? _splitLabelTarget(String payload) {
    final separator = payload.indexOf(' > ');
    if (separator < 0) return null;
    return (
      payload.substring(0, separator).trim(),
      payload.substring(separator + 3).trim(),
    );
  }

  /// The first marker start in `[from, window)`: a `[[` or a single-bracket
  /// marker.
  int? _nextMarker(
    String source,
    int from,
    int window,
    int limit,
    _NovelScanAccumulator scan,
  ) {
    var index = source.indexOf('[', from);
    while (index >= 0 && index < window) {
      if (source.startsWith('[[', index) ||
          _singleMarkerEnd(source, index, limit, scan) != null) {
        return index;
      }
      index = source.indexOf('[', index + 1);
    }
    return null;
  }

  /// The end of a single-bracket marker at [start], or null. Pixiv writes
  /// page breaks, chapters, page jumps and images in single brackets
  /// (`[newpage]`, `[chapter:title]`, `[jump:page]`, `[uploadedimage:id]`,
  /// `[pixivimage:id-page]`, closed on the same line); only those exact
  /// names are markers, so bracketed prose (`[注]`, `[1]`) stays text.
  int? _singleMarkerEnd(
    String source,
    int start,
    int limit,
    _NovelScanAccumulator scan,
  ) {
    const newPage = '[newpage]';
    if (source.startsWith(newPage, start)) {
      final end = start + newPage.length;
      return end <= limit ? end : null;
    }
    final prefix = _payloadMarkers
        .where((prefix) => source.startsWith(prefix, start))
        .firstOrNull;
    if (prefix == null) return null;
    final from = start + prefix.length;
    final searchEnd = math.min(limit, start + budget.maxMarkerUnits);
    // A payload inside a stretch an earlier marker already read resumes at
    // its end, so a run of unclosed prefixes reads each unit once.
    final known = scan.payloadStretch;
    final resumes = known != null && from >= known.from && from < known.to;
    final stretchFrom = resumes ? known.from : from;
    var index = resumes ? known.to : from;
    for (; index < searchEnd; index++) {
      switch (source.codeUnitAt(index)) {
        case 0x5D: // ]
          scan.payloadStretch = (from: stretchFrom, to: index);
          return index + 1;
        case 0x0A || 0x0D:
          scan.payloadStretch = (from: stretchFrom, to: index);
          return null;
      }
    }
    scan.payloadStretch = (from: stretchFrom, to: index);
    return null;
  }

  static int? _findMarkerEnd(String source, int start, int limit) {
    var depth = 1;
    var cursor = start + 2;
    while (cursor + 1 < limit) {
      if (source.startsWith('[[', cursor)) {
        depth++;
        cursor += 2;
        continue;
      }
      if (source.startsWith(']]', cursor)) {
        depth--;
        cursor += 2;
        if (depth == 0) return cursor;
        continue;
      }
      cursor++;
    }
    return null;
  }

  static void _appendBudgetToken(
    List<NovelMarkupToken> tokens, {
    required int sourceOffset,
    required String reason,
    required int maxTokens,
    required _NovelScanAccumulator accumulator,
  }) {
    accumulator.add(
      kind: NovelMarkupIssueKind.budgetExceeded,
      message: reason,
      sourceOffset: sourceOffset,
      rawName: 'budget_exceeded',
    );
    final token = NovelBudgetExceededToken(
      reason: reason,
      rawText: '[[unsupported:content budget exceeded]]',
      sourceOffset: sourceOffset,
      attributes: {'reason': reason},
    );
    if (tokens.length < maxTokens) tokens.add(token);
  }

  static void _checkCancelled(NetworkCancelSignal? cancelToken) {
    if (cancelToken?.isCancelled ?? false) throw const ApiCancelled();
  }

  static void _report(
    NovelMarkupProgressCallback? callback,
    NovelMarkupProgress progress,
  ) {
    callback?.call(progress);
  }
}

class _NovelScanAccumulator {
  _NovelScanAccumulator(this.maxDiagnostics);

  final int maxDiagnostics;
  final List<NovelMarkupDiagnostic> diagnostics = [];

  /// The last stretch a single-bracket payload (a chapter title, an image
  /// id) was read across: it holds no `]` and no line break.
  ({int from, int to})? payloadStretch;

  void add({
    required NovelMarkupIssueKind kind,
    required String message,
    required int sourceOffset,
    required String rawName,
  }) {
    if (diagnostics.length >= maxDiagnostics) return;
    diagnostics.add(
      NovelMarkupDiagnostic(
        kind: kind,
        message: message,
        sourceOffset: sourceOffset,
        rawName: rawName,
      ),
    );
  }
}

class _ScannedNovelToken {
  const _ScannedNovelToken({required this.token, required this.end});

  final NovelMarkupToken token;
  final int end;
}

class _NovelScanSession {
  _NovelScanSession({
    required this.parser,
    required this.source,
    required this.cancelToken,
    required this.onProgress,
  }) : accumulator = _NovelScanAccumulator(parser.budget.maxDiagnostics),
       sourceLimit = source.length.clamp(0, parser.budget.maxSourceUnits),
       regularTokenLimit = parser.budget.maxTokens - 1 {
    budgetExceeded = source.length > sourceLimit;
  }

  final NovelMarkupParser parser;
  final String source;
  final NetworkCancelSignal? cancelToken;
  final NovelMarkupProgressCallback? onProgress;
  final _NovelScanAccumulator accumulator;
  final int sourceLimit;
  final int regularTokenLimit;
  final List<NovelMarkupToken> tokens = <NovelMarkupToken>[];

  var cursor = 0;
  var chunkIndex = 0;
  late bool budgetExceeded;

  /// Scans tokens until one chunk finishes (returning `true` so async callers
  /// can yield) or until the input/token limit is reached (returning `false`).
  bool advanceChunk() {
    var chunkUnits = 0;
    while (cursor < sourceLimit && tokens.length < regularTokenLimit) {
      NovelMarkupParser._checkCancelled(cancelToken);
      final scanned = parser._scanOne(source, cursor, sourceLimit, accumulator);
      tokens.add(scanned.token);
      final consumed = scanned.end - cursor;
      cursor = scanned.end;
      chunkUnits += consumed;
      if (chunkUnits >= parser.budget.chunkSize) {
        chunkIndex++;
        NovelMarkupParser._report(
          onProgress,
          NovelMarkupProgress(
            processedUnits: cursor,
            totalUnits: source.length,
            tokenCount: tokens.length,
            chunkIndex: chunkIndex,
            isComplete: false,
            budgetExceeded: budgetExceeded,
          ),
        );
        return true;
      }
    }
    return false;
  }

  _NovelScanResult finish() {
    if (cursor < sourceLimit) {
      budgetExceeded = true;
    }
    if (budgetExceeded) {
      NovelMarkupParser._appendBudgetToken(
        tokens,
        sourceOffset: cursor,
        reason: source.length > sourceLimit
            ? 'source exceeds maxSourceUnits'
            : 'token count exceeds maxTokens',
        maxTokens: parser.budget.maxTokens,
        accumulator: accumulator,
      );
    }
    chunkIndex++;
    NovelMarkupParser._report(
      onProgress,
      NovelMarkupProgress(
        processedUnits: cursor,
        totalUnits: source.length,
        tokenCount: tokens.length,
        chunkIndex: chunkIndex,
        isComplete: true,
        budgetExceeded: budgetExceeded,
      ),
    );
    return _NovelScanResult(
      tokens: tokens,
      diagnostics: accumulator.diagnostics,
      processedUnits: cursor,
      chunkIndex: chunkIndex,
      budgetExceeded: budgetExceeded,
    );
  }
}

class _NovelScanResult {
  const _NovelScanResult({
    required this.tokens,
    required this.diagnostics,
    required this.processedUnits,
    required this.chunkIndex,
    required this.budgetExceeded,
  });

  final List<NovelMarkupToken> tokens;
  final List<NovelMarkupDiagnostic> diagnostics;
  final int processedUnits;
  final int chunkIndex;
  final bool budgetExceeded;
}
