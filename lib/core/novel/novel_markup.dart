import 'package:meta/meta.dart';

/// A piece of inline formatting understood by the novel reader.
///
/// The reader deliberately keeps the source span as plain text.  This means
/// ruby, jump links and future Pixiv marks can be rendered safely even when
/// the visual treatment is not available yet.
class NovelInlineMark {
  const NovelInlineMark({
    required this.kind,
    required this.start,
    required this.end,
    this.value,
    this.raw,
  });

  final String kind;
  final int start;
  final int end;
  final String? value;
  final String? raw;

  bool get isUnknown => kind == 'unknown';
}

/// A typed piece of Pixiv Novel markup.
///
/// The parser never turns these values into HTML or executes a URI. Every
/// token retains the exact source marker and its raw payload so unsupported
/// syntax remains diagnosable and can be rendered as visible fallback text.
@immutable
sealed class NovelMarkupToken {
  NovelMarkupToken({
    required this.rawName,
    required this.rawText,
    this.sourceOffset = 0,
    Map<String, String> attributes = const {},
  }) : attributes = attributes.isEmpty
           ? const {}
           : Map.unmodifiable(attributes);

  final String rawName;
  final String rawText;
  final int sourceOffset;
  final Map<String, String> attributes;

  String get raw => rawText;

  String get displayText => rawText;

  bool get isUnsupported => false;
}

class NovelTextToken extends NovelMarkupToken {
  NovelTextToken(this.text, {super.sourceOffset, super.attributes})
    : super(rawName: 'text', rawText: text);

  final String text;

  @override
  String get displayText => text;
}

class NovelNewPageToken extends NovelMarkupToken {
  NovelNewPageToken({
    required super.rawText,
    required super.sourceOffset,
    super.attributes,
  }) : super(rawName: 'newpage');

  @override
  String get displayText => '';
}

class NovelChapterToken extends NovelMarkupToken {
  NovelChapterToken({
    required this.title,
    required super.rawText,
    required super.sourceOffset,
    super.attributes,
  }) : super(rawName: 'chapter');

  final String title;

  @override
  String get displayText => '';
}

class NovelRubyToken extends NovelMarkupToken {
  NovelRubyToken({
    required this.baseText,
    required this.annotation,
    required super.rawText,
    required super.sourceOffset,
    this.error,
    super.attributes,
  }) : super(rawName: 'rb');

  final String baseText;
  final String annotation;
  final String? error;

  bool get isValid => error == null;

  @override
  String get displayText => isValid ? baseText : rawText;

  @override
  bool get isUnsupported => !isValid;
}

sealed class NovelJumpTarget {
  const NovelJumpTarget();
}

class NovelPageJumpTarget extends NovelJumpTarget {
  const NovelPageJumpTarget(this.page);

  final int page;
}

class NovelUriJumpTarget extends NovelJumpTarget {
  const NovelUriJumpTarget(this.uri);

  final Uri uri;
}

class NovelJumpToken extends NovelMarkupToken {
  NovelJumpToken({
    required this.label,
    required this.targetText,
    required this.target,
    required super.rawName,
    required super.rawText,
    required super.sourceOffset,
    this.error,
    super.attributes,
  });

  final String label;
  final String targetText;
  final NovelJumpTarget? target;
  final String? error;

  bool get isValid => target != null && error == null;

  /// A page jump without a label shows nothing of its own: the reader
  /// lays out a label in the reader's language at its place.
  @override
  String get displayText => switch (target) {
    _ when !isValid => rawText,
    _ when label.isNotEmpty => label,
    NovelPageJumpTarget() => '',
    _ => targetText,
  };

  /// This jump, now invalid with [error]: it reads as written.
  NovelJumpToken invalidated(String error) => NovelJumpToken(
    label: label,
    targetText: targetText,
    target: null,
    rawName: rawName,
    rawText: rawText,
    sourceOffset: sourceOffset,
    error: error,
    attributes: attributes,
  );

  @override
  bool get isUnsupported => !isValid;
}

enum NovelImageSource { pixiv, uploaded }

/// An uploaded image's URLs: the reader's size (`1200x1200`) and the file
/// as uploaded. Either is the other when the payload has only one.
typedef NovelUploadedImage = ({String large, String original});

/// A validated image identifier, not a URL. Resolving it into a request stays
/// with the shared Pixiv image/network policy and is deliberately separate
/// from markup parsing.
@immutable
class NovelImageLoadRequest {
  const NovelImageLoadRequest({
    required this.source,
    required this.identifier,
    this.illustId,
    this.page,
  });

  final NovelImageSource source;

  /// The payload's key: an uploaded image's id; a Pixiv work's `id`, or
  /// `id-page` for one page of a set.
  final String identifier;

  /// A Pixiv work's id, and the page the marker names (1 for the first),
  /// null when it names none.
  final int? illustId;
  final int? page;

  @override
  bool operator ==(Object other) =>
      other is NovelImageLoadRequest &&
      other.source == source &&
      other.identifier == identifier;

  @override
  int get hashCode => Object.hash(source, identifier);

  @override
  String toString() => 'NovelImageLoadRequest(${source.name}, $identifier)';
}

class NovelPixivImageToken extends NovelMarkupToken {
  NovelPixivImageToken({
    required this.identifier,
    required this.illustId,
    this.page,
    required super.rawText,
    required super.sourceOffset,
    this.error,
    super.attributes,
  }) : super(rawName: 'pixivimage');

  final String identifier;
  final int? illustId;

  /// The page of a set the marker names (`[pixivimage:id-page]`, 1 for the
  /// first), or null.
  final int? page;
  final String? error;

  bool get isValid => illustId != null && error == null;

  NovelImageLoadRequest? get loadRequest => isValid
      ? NovelImageLoadRequest(
          source: NovelImageSource.pixiv,
          identifier: identifier,
          illustId: illustId,
          page: page,
        )
      : null;

  @override
  String get displayText => isValid ? '' : rawText;

  @override
  bool get isUnsupported => !isValid;
}

class NovelUploadedImageToken extends NovelMarkupToken {
  NovelUploadedImageToken({
    required this.identifier,
    required super.rawText,
    required super.sourceOffset,
    this.error,
    super.attributes,
  }) : super(rawName: 'uploadedimage');

  final String identifier;
  final String? error;

  bool get isValid => error == null;

  NovelImageLoadRequest? get loadRequest => isValid
      ? NovelImageLoadRequest(
          source: NovelImageSource.uploaded,
          identifier: identifier,
        )
      : null;

  @override
  String get displayText => isValid ? '' : rawText;

  @override
  bool get isUnsupported => !isValid;
}

class NovelUnknownToken extends NovelMarkupToken {
  NovelUnknownToken({
    required super.rawName,
    required this.payload,
    required super.rawText,
    required super.sourceOffset,
    this.isMalformed = false,
    super.attributes,
  });

  final String payload;
  final bool isMalformed;

  @override
  bool get isUnsupported => true;
}

class NovelBudgetExceededToken extends NovelMarkupToken {
  NovelBudgetExceededToken({
    required this.reason,
    required super.rawText,
    required super.sourceOffset,
    super.attributes,
  }) : super(rawName: 'budget_exceeded');

  final String reason;

  @override
  bool get isUnsupported => true;
}

enum NovelMarkupIssueKind {
  unknown,
  malformed,
  invalidRuby,
  invalidJump,
  invalidImage,
  budgetExceeded,
}

@immutable
class NovelMarkupDiagnostic {
  const NovelMarkupDiagnostic({
    required this.kind,
    required this.message,
    required this.sourceOffset,
    required this.rawName,
  });

  final NovelMarkupIssueKind kind;
  final String message;
  final int sourceOffset;
  final String rawName;
}

@immutable
class NovelMarkupBudget {
  const NovelMarkupBudget({
    this.maxSourceUnits = 2 * 1024 * 1024,
    this.maxTokens = 100000,
    this.chunkSize = 256,
    this.maxDiagnostics = 64,
    this.maxMarkerUnits = 16384,
  }) : assert(maxSourceUnits > 0),
       assert(maxTokens > 1),
       assert(chunkSize > 0),
       assert(maxDiagnostics > 0),
       assert(maxMarkerUnits > 4);

  final int maxSourceUnits;
  final int maxTokens;
  final int chunkSize;
  final int maxDiagnostics;
  final int maxMarkerUnits;
}

@immutable
class NovelMarkupProgress {
  const NovelMarkupProgress({
    required this.processedUnits,
    required this.totalUnits,
    required this.tokenCount,
    required this.chunkIndex,
    required this.isComplete,
    this.budgetExceeded = false,
  });

  final int processedUnits;
  final int totalUnits;
  final int tokenCount;
  final int chunkIndex;
  final bool isComplete;
  final bool budgetExceeded;

  double get fraction {
    if (totalUnits <= 0) return isComplete ? 1 : 0;
    return (processedUnits / totalUnits).clamp(0.0, 1.0);
  }

  double get progress => fraction;
}

typedef NovelMarkupProgressCallback = void Function(NovelMarkupProgress);

@immutable
class NovelMarkupParseResult {
  const NovelMarkupParseResult({
    required this.document,
    required this.progress,
  });

  final NovelMarkupDocument document;
  final NovelMarkupProgress progress;
}

/// The content model intentionally has a block boundary even though the
/// current API returns paragraphs.  Future image or separator blocks can be
/// added without making the layout engine depend on raw API JSON.
sealed class NovelBlock {
  const NovelBlock();

  String get id;
  String get plainText;
}

class NovelParagraph extends NovelBlock {
  const NovelParagraph({
    required this.id,
    required this.text,
    this.inlineMarks = const [],
    this.tokens = const [],
    this.pageBreakBefore = false,
    this.isChapterHeading = false,
    this.image,
  });

  @override
  final String id;
  final String text;
  final List<NovelInlineMark> inlineMarks;
  final List<NovelMarkupToken> tokens;
  final bool pageBreakBefore;
  final bool isChapterHeading;

  /// The illustration this empty paragraph stands for in a layout
  /// ([NovelImageBlock]).
  final NovelImageLoadRequest? image;

  @override
  String get plainText => text;
}

class NovelPageBreakBlock extends NovelBlock {
  const NovelPageBreakBlock({required this.id, required this.token});

  @override
  final String id;
  final NovelNewPageToken token;

  @override
  String get plainText => '';
}

/// An illustration on a page of its own (`[uploadedimage:…]`,
/// `[pixivimage:…]`) whose URL the novel's payload resolves. Its id is the
/// paragraph id its marker line had as text, so the paragraphs after it
/// keep theirs.
class NovelImageBlock extends NovelBlock {
  const NovelImageBlock({required this.id, required this.image});

  @override
  final String id;
  final NovelImageLoadRequest image;

  @override
  String get plainText => '';
}

class NovelChapterBlock extends NovelBlock {
  const NovelChapterBlock({required this.id, required this.token});

  @override
  final String id;
  final NovelChapterToken token;

  String get title => token.title;

  @override
  String get plainText => title;
}

/// Immutable AST produced by `NovelMarkupParser`. The block list preserves
/// page/chapter boundaries while [paragraphs] remains available to existing
/// feeds and history code.
@immutable
class NovelMarkupDocument {
  NovelMarkupDocument({
    required List<NovelMarkupToken> tokens,
    required List<NovelBlock> blocks,
    required List<NovelMarkupDiagnostic> diagnostics,
    required this.sourceLength,
    required this.budgetExceeded,
  }) : tokens = List.unmodifiable(tokens),
       blocks = List.unmodifiable(blocks),
       diagnostics = List.unmodifiable(diagnostics),
       paragraphs = List.unmodifiable(blocks.whereType<NovelParagraph>());

  final List<NovelMarkupToken> tokens;
  final List<NovelBlock> blocks;
  final List<NovelParagraph> paragraphs;
  final List<NovelMarkupDiagnostic> diagnostics;
  final int sourceLength;
  final bool budgetExceeded;

  List<NovelMarkupToken> get unsupportedTokens =>
      List.unmodifiable(tokens.where((token) => token.isUnsupported));

  List<NovelImageLoadRequest> get imageRequests => [
    for (final token in tokens)
      if (token is NovelPixivImageToken && token.loadRequest != null)
        token.loadRequest!,
    for (final token in tokens)
      if (token is NovelUploadedImageToken && token.loadRequest != null)
        token.loadRequest!,
  ];

  String get plainText => blocks.map((block) => block.plainText).join('\n');

  /// The id of each Pixiv page's first block, page 1 first. The author's
  /// `[newpage]` markers split a body into Pixiv pages, which page jumps
  /// and the account's bookmark count in; a chapter does not start one.
  /// A page left empty between two markers starts where the next does.
  late final List<String> pixivPageStarts = pixivPageStartsOf(blocks);

  late final Map<String, int> _pixivPages = () {
    final pages = <String, int>{};
    var page = 1;
    for (final block in blocks) {
      if (block is NovelPageBreakBlock) {
        page++;
      } else {
        pages[block.id] = page;
      }
    }
    return pages;
  }();

  /// The Pixiv page (1-based) of the block with [blockId], or null.
  int? pixivPageOf(String blockId) => _pixivPages[blockId];

  static List<String> pixivPageStartsOf(List<NovelBlock> blocks) {
    final starts = <String>[];
    var open = 1;
    for (final block in blocks) {
      if (block is NovelPageBreakBlock) {
        open++;
        continue;
      }
      while (starts.length < open) {
        starts.add(block.id);
      }
    }
    return List.unmodifiable(starts);
  }

  factory NovelMarkupDocument.fromParagraphs(List<NovelParagraph> paragraphs) {
    return NovelMarkupDocument(
      tokens: [
        for (final paragraph in paragraphs)
          if (paragraph.tokens.isNotEmpty)
            ...paragraph.tokens
          else
            NovelTextToken(paragraph.text),
      ],
      blocks: paragraphs,
      diagnostics: const [],
      sourceLength: paragraphs.fold<int>(
        0,
        (total, paragraph) => total + paragraph.text.length + 1,
      ),
      budgetExceeded: false,
    );
  }

  /// Assembles a [NovelMarkupDocument] from scanned tokens, validating
  /// page-jump bounds against the total Pixiv page count and partitioning
  /// tokens into paragraph, page-break, chapter, and image blocks.
  factory NovelMarkupDocument.fromScan({
    required int sourceLength,
    required List<NovelMarkupToken> scannedTokens,
    required List<NovelMarkupDiagnostic> scannedDiagnostics,
    required bool budgetExceeded,
    required int maxDiagnostics,
    required bool images,
  }) {
    final blocks = <NovelBlock>[];
    final currentTokens = <NovelMarkupToken>[];
    final currentMarks = <NovelInlineMark>[];
    final text = StringBuffer();
    var paragraphIndex = 0;
    var structuralIndex = 0;
    // An image block took its marker line's paragraph: the break ending
    // that line closes the image, not another (empty) paragraph.
    var imageLineOpen = false;

    void flushParagraph({bool force = false}) {
      if (!force && currentTokens.isEmpty && text.isEmpty) return;
      blocks.add(
        NovelParagraph(
          id: 'p$paragraphIndex',
          text: text.toString(),
          inlineMarks: List.unmodifiable(currentMarks),
          tokens: List.unmodifiable(currentTokens),
        ),
      );
      paragraphIndex++;
      currentTokens.clear();
      currentMarks.clear();
      text.clear();
    }

    void appendText(String value, NovelMarkupToken token) {
      final normalized = value.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
      final lines = normalized.split('\n');
      for (var index = 0; index < lines.length; index++) {
        if (lines[index].isNotEmpty) {
          imageLineOpen = false;
          final start = text.length;
          text.write(lines[index]);
          if (token is! NovelTextToken) {
            currentMarks.add(
              _inlineMark(token, start: start, end: text.length),
            );
          }
          currentTokens.add(token);
        }
        if (index + 1 < lines.length) {
          if (imageLineOpen) {
            imageLineOpen = false;
          } else {
            flushParagraph(force: true);
          }
        }
      }
      if (value.isEmpty && token is! NovelTextToken) {
        currentTokens.add(token);
        currentMarks.add(
          _inlineMark(token, start: text.length, end: text.length),
        );
      }
    }

    // A page jump past the body's last Pixiv page goes nowhere: it reads
    // as written, as an invalid marker does.
    final pixivPages = 1 + scannedTokens.whereType<NovelNewPageToken>().length;
    final diagnostics = [...scannedDiagnostics];
    final tokens = [
      for (final token in scannedTokens)
        switch (token) {
          NovelJumpToken(target: NovelPageJumpTarget(:final page))
              when page > pixivPages =>
            () {
              const error = 'jump target is past the last page';
              if (diagnostics.length < maxDiagnostics) {
                diagnostics.add(
                  NovelMarkupDiagnostic(
                    kind: NovelMarkupIssueKind.invalidJump,
                    message: error,
                    sourceOffset: token.sourceOffset,
                    rawName: token.rawName,
                  ),
                );
              }
              return token.invalidated(error);
            }(),
          _ => token,
        },
    ];

    for (final token in tokens) {
      switch (token) {
        case NovelTextToken():
          appendText(token.text, token);
        case NovelNewPageToken():
          flushParagraph();
          blocks.add(
            NovelPageBreakBlock(
              id: 'page-break-${structuralIndex++}',
              token: token,
            ),
          );
        case NovelChapterToken():
          flushParagraph();
          blocks.add(
            NovelChapterBlock(id: 'chapter-${structuralIndex++}', token: token),
          );
        case NovelPixivImageToken(:final loadRequest?) ||
                NovelUploadedImageToken(:final loadRequest?)
            when images:
          flushParagraph();
          // The id its marker line had as a paragraph.
          blocks.add(
            NovelImageBlock(id: 'p${paragraphIndex++}', image: loadRequest),
          );
          imageLineOpen = true;
        case NovelPixivImageToken() || NovelUploadedImageToken():
          // A malformed marker, or a body without images: as written.
          appendText(token.rawText, token);
        default:
          appendText(token.displayText, token);
      }
    }
    flushParagraph(
      force: blocks.isEmpty || currentTokens.isNotEmpty || text.isNotEmpty,
    );
    return NovelMarkupDocument(
      tokens: tokens,
      blocks: blocks,
      diagnostics: diagnostics,
      sourceLength: sourceLength,
      budgetExceeded: budgetExceeded,
    );
  }

  static NovelInlineMark _inlineMark(
    NovelMarkupToken token, {
    required int start,
    required int end,
  }) {
    final value = switch (token) {
      NovelRubyToken(:final annotation) => annotation,
      NovelJumpToken(target: NovelPageJumpTarget(:final page)) => '$page',
      NovelJumpToken(target: NovelUriJumpTarget(:final uri)) => '$uri',
      NovelJumpToken(:final targetText) => targetText,
      NovelPixivImageToken(:final identifier) => identifier,
      NovelUploadedImageToken(:final identifier) => identifier,
      _ => null,
    };
    return NovelInlineMark(
      kind: token.isUnsupported ? 'unknown' : token.rawName.toLowerCase(),
      start: start,
      end: end,
      value: value,
      raw: token.rawText,
    );
  }
}
