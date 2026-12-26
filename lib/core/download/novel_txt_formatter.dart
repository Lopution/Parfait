import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import '../network/api_error.dart';
import '../network/pixiv_http_client.dart';
import '../novel/novel_entity.dart';
import '../novel/novel_repository.dart';
import 'download_custom_executor.dart';
import 'download_recovery.dart';
import 'download_request.dart';
import 'download_sink.dart';
import 'download_transport.dart';
import 'pixiv_download_transport.dart' show DownloadCancelledException;

final _brPattern = RegExp(r'<br\s*/?>', caseSensitive: false);

void _writeCaption(StringBuffer buffer, String? raw) {
  final caption = (raw ?? '').replaceAll(_brPattern, '\n');
  if (caption.trim().isNotEmpty) buffer.write('简介：\n$caption\n\n');
}

/// Formats a single Pixiv [NovelEntity] as UTF-8 plain text with a metadata
/// header matching `CaptionExporter` and body text preserving `[chapter:...]`
/// headings and `[newpage]` separators.
String formatPixivNovelTxt(NovelEntity novel) {
  final buffer = StringBuffer()
    ..write('标题：${novel.title}\n\n')
    ..write('作者：${novel.user.name}\n\n')
    ..write('作者ID：${novel.user.id}\n\n')
    ..write('作品ID：${novel.id}\n\n')
    ..write('作品链接：https://www.pixiv.net/novel/show.php?id=${novel.id}\n\n');
  if (novel.seriesTitle != null && novel.seriesTitle!.isNotEmpty) {
    buffer.write('系列：${novel.seriesTitle}\n\n');
  }
  final tags = [
    for (final tag in novel.tags)
      if (tag.name.isNotEmpty) tag.name,
  ];
  if (tags.isNotEmpty) {
    buffer.write('标签：${tags.join(', ')}\n\n');
  }
  _writeCaption(buffer, novel.caption);
  buffer
    ..write('---\n\n')
    ..write(_bodyOf(novel))
    ..write('\n');
  return buffer.toString();
}

/// Formats a merged Pixiv novel series as one UTF-8 text document with
/// `[chapter:...]` markers per episode so offline chapter navigation works
/// seamlessly when saved into the local novel library or exported as `.txt`.
String formatPixivNovelSeriesTxt({
  required String seriesTitle,
  required String authorName,
  required int authorId,
  required int seriesId,
  required List<NovelEntity> chapters,
  String? caption,
}) {
  final buffer = StringBuffer()
    ..write('系列：$seriesTitle\n\n')
    ..write('作者：$authorName\n\n')
    ..write('作者ID：$authorId\n\n')
    ..write('系列ID：$seriesId\n\n')
    ..write('系列链接：https://www.pixiv.net/novel/series/$seriesId\n\n');
  _writeCaption(buffer, caption);
  buffer.write('---\n\n');
  for (var i = 0; i < chapters.length; i++) {
    final chapter = chapters[i];
    if (i > 0) buffer.write('\n[newpage]\n');
    buffer
      ..write('[chapter:${chapter.title}]\n')
      ..write(_bodyOf(chapter))
      ..write('\n');
  }
  return buffer.toString();
}

/// Builds raw body text suitable for offline `LocalNovelReaderPage` parsing,
/// preserving Pixiv `[chapter:...]` and `[newpage]` markers.
String formatPixivNovelOfflineBody(NovelEntity novel) => _bodyOf(novel);

String _bodyOf(NovelEntity novel) {
  final markup = novel.markup;
  if (markup != null && markup.tokens.isNotEmpty) {
    final buffer = StringBuffer();
    for (final token in markup.tokens) {
      buffer.write(token.rawText);
    }
    return buffer.toString();
  }
  return [for (final p in novel.paragraphs) p.text].join('\n');
}

/// Bounded in-memory LRU payload registry for queued `DownloadTarget.novelTxt`
/// exports (keyed by synthetic request URL string so retries within the
/// process reuse pre-assembled merged series or local TXT bytes without
/// retaining unbounded text for the process lifetime).
class NovelTxtPayloadStore {
  static const int _maxEntries = 8;
  static const int _maxTotalChars = 16 * 1024 * 1024;

  final LinkedHashMap<String, String> _payloads = LinkedHashMap();
  int _totalChars = 0;

  void put(Uri url, String text) {
    final key = url.toString();
    final existing = _payloads.remove(key);
    if (existing != null) _totalChars -= existing.length;
    _payloads[key] = text;
    _totalChars += text.length;
    while (_payloads.length > 1 &&
        (_payloads.length > _maxEntries || _totalChars > _maxTotalChars)) {
      final oldestKey = _payloads.keys.first;
      final oldest = _payloads.remove(oldestKey)!;
      _totalChars -= oldest.length;
    }
  }

  String? get(Uri url) {
    final key = url.toString();
    final value = _payloads.remove(key);
    if (value == null) return null;
    _payloads[key] = value;
    return value;
  }

  void remove(Uri url) {
    final removed = _payloads.remove(url.toString());
    if (removed != null) _totalChars -= removed.length;
  }

  void clear() {
    _payloads.clear();
    _totalChars = 0;
  }
}

/// Result of paginating a Pixiv novel series' viewable chapters.
typedef FetchedNovelSeries = ({
  String? seriesTitle,
  NovelSeriesDetail? detail,
  List<NovelEntity> chapters,
  int skipped,
});

/// Resolves the display title of a non-empty [fetched] novel series.
String resolveNovelSeriesTitle(FetchedNovelSeries fetched) {
  final first = fetched.chapters.first;
  return (fetched.seriesTitle?.isNotEmpty ?? false)
      ? fetched.seriesTitle!
      : (first.seriesTitle ?? first.title);
}

/// Resolves display metadata and formats a non-empty [fetched] novel series
/// as one merged UTF-8 `.txt` document.
({String title, String author, int authorId, String text})
formatFetchedNovelSeriesTxt(int seriesId, FetchedNovelSeries fetched) {
  final detail = fetched.detail;
  final first = fetched.chapters.first;
  final title = resolveNovelSeriesTitle(fetched);
  final detailUser = detail?.user;
  final author = (detailUser != null && detailUser.name.isNotEmpty)
      ? detailUser.name
      : first.user.name;
  final authorId = detailUser?.id ?? first.user.id;
  return (
    title: title,
    author: author,
    authorId: authorId,
    text: formatPixivNovelSeriesTxt(
      seriesTitle: title,
      authorName: author,
      authorId: authorId,
      seriesId: seriesId,
      chapters: fetched.chapters,
      caption: detail?.caption,
    ),
  );
}

/// Paginates all chapters of [seriesId], skipping restricted or unavailable
/// episodes while propagating cancellation, network, auth, and rate-limit errors.
Future<FetchedNovelSeries> fetchPixivNovelSeriesChapters({
  required int seriesId,
  required Future<NovelSeriesPage> Function(
    int seriesId, {
    String? cursor,
    CancelToken? cancelToken,
  })
  fetchSeries,
  required Future<NovelEntity> Function(int novelId, {CancelToken? cancelToken})
  fetchDetail,
  CancelToken? cancelToken,
}) async {
  String? seriesTitle;
  NovelSeriesDetail? detail;
  final entries = <NovelSeriesEntry>[];
  String? cursor;
  var pages = 0;
  const maxPages = 50;
  do {
    final page = await fetchSeries(
      seriesId,
      cursor: cursor,
      cancelToken: cancelToken,
    );
    if (seriesTitle == null && (page.title?.isNotEmpty ?? false)) {
      seriesTitle = page.title;
    }
    detail ??= page.detail;
    entries.addAll(page.entries);
    cursor = page.nextUrl;
    pages++;
  } while (cursor != null && pages < maxPages);

  final chapters = <NovelEntity>[];
  var skipped = 0;
  for (final entry in entries) {
    if (cancelToken?.isCancelled ?? false) {
      throw const ApiCancelled();
    }
    if (!entry.viewable) {
      skipped++;
      continue;
    }
    try {
      final full = await fetchDetail(entry.id, cancelToken: cancelToken);
      if (full.isRestricted || !full.contentAvailable) {
        skipped++;
      } else {
        chapters.add(full);
      }
    } on ApiHttpError catch (error) {
      // Only genuinely unavailable chapters (forbidden/deleted) count as
      // skipped; cancellation, network, auth, rate-limit, and parse failures
      // propagate so the user never receives a silently truncated export.
      if (error.statusCode == 403 || error.statusCode == 404) {
        skipped++;
      } else {
        rethrow;
      }
    }
  }
  return (
    seriesTitle: seriesTitle,
    detail: detail,
    chapters: chapters,
    skipped: skipped,
  );
}

/// Fetches and formats a merged Pixiv novel series TXT payload for cold-restart
/// download retries.
Future<String> buildPixivNovelSeriesTxt({
  required int seriesId,
  required Future<NovelSeriesPage> Function(
    int seriesId, {
    String? cursor,
    CancelToken? cancelToken,
  })
  fetchSeries,
  required Future<NovelEntity> Function(int novelId, {CancelToken? cancelToken})
  fetchDetail,
  CancelToken? cancelToken,
}) async {
  final fetched = await fetchPixivNovelSeriesChapters(
    seriesId: seriesId,
    fetchSeries: fetchSeries,
    fetchDetail: fetchDetail,
    cancelToken: cancelToken,
  );
  if (fetched.chapters.isEmpty) {
    throw const FormatException('novel series content is unavailable');
  }
  return formatFetchedNovelSeriesTxt(seriesId, fetched).text;
}

/// Executes [DownloadTarget.novelTxt] jobs inside [DownloadManager], writing
/// UTF-8 `.txt` bytes in chunks to the owned [DownloadSink].
class NovelTxtDownloadExecutor {
  NovelTxtDownloadExecutor({
    required NovelTxtPayloadStore payloads,
    Future<NovelEntity> Function(int novelId)? fetchNovelDetail,
    Future<String> Function(int seriesId)? fetchSeriesTxt,
    Future<String?> Function(int localId)? readLocalNovelTxt,
  }) : _payloads = payloads,
       _fetchNovelDetail = fetchNovelDetail,
       _fetchSeriesTxt = fetchSeriesTxt,
       _readLocalNovelTxt = readLocalNovelTxt;

  static final _seriesUrlPattern = RegExp(r'^/novel/series_(\d+)\.txt$');
  static final _localUrlPattern = RegExp(r'^/novel/local_(\d+)\.txt$');
  static final _singleUrlPattern = RegExp(r'^/novel/(\d+)\.txt$');

  final NovelTxtPayloadStore _payloads;
  final Future<NovelEntity> Function(int novelId)? _fetchNovelDetail;
  final Future<String> Function(int seriesId)? _fetchSeriesTxt;
  final Future<String?> Function(int localId)? _readLocalNovelTxt;

  Future<String> _rebuildPayload(DownloadRequest request) async {
    final path = request.url.path;
    final seriesMatch = _seriesUrlPattern.firstMatch(path);
    if (seriesMatch != null) {
      final fetcher = _fetchSeriesTxt;
      if (fetcher == null) {
        throw const FormatException('novel series TXT payload unavailable');
      }
      return fetcher(int.parse(seriesMatch.group(1)!));
    }
    final localMatch = _localUrlPattern.firstMatch(path);
    if (localMatch != null) {
      final reader = _readLocalNovelTxt;
      if (reader == null) {
        throw const FormatException('local novel TXT payload unavailable');
      }
      final content = await reader(int.parse(localMatch.group(1)!));
      if (content == null) {
        throw const FormatException('local novel file is unavailable');
      }
      return content;
    }
    final singleMatch = _singleUrlPattern.firstMatch(path);
    if (singleMatch != null) {
      final fetcher = _fetchNovelDetail;
      if (fetcher == null) {
        throw const FormatException('novel TXT payload unavailable');
      }
      final novel = await fetcher(int.parse(singleMatch.group(1)!));
      if (!novel.contentAvailable) {
        throw const FormatException('novel content is unavailable');
      }
      return formatPixivNovelTxt(novel);
    }
    throw FormatException('unsupported novel TXT URL: $path');
  }

  Future<void> execute({
    required DownloadRequest request,
    required DownloadSubmissionSnapshot snapshot,
    required DownloadSink sink,
    required DownloadCancelToken cancelToken,
    required void Function() checkOwner,
    required DownloadTargetProgressCallback onProgress,
  }) async {
    checkOwner();
    if (cancelToken.isCancelled) throw const DownloadCancelledException();

    final text = _payloads.get(request.url) ?? await _rebuildPayload(request);

    checkOwner();
    if (cancelToken.isCancelled) throw const DownloadCancelledException();

    final bytes = Uint8List.fromList(utf8.encode(text));
    onProgress(receivedBytes: 0, totalBytes: bytes.length);
    for (var offset = 0; offset < bytes.length; offset += 64 * 1024) {
      if (cancelToken.isCancelled) throw const DownloadCancelledException();
      checkOwner();
      final end = (offset + 64 * 1024).clamp(0, bytes.length);
      await sink.write(Uint8List.sublistView(bytes, offset, end));
      onProgress(receivedBytes: end, totalBytes: bytes.length);
    }
    if (cancelToken.isCancelled) throw const DownloadCancelledException();
    checkOwner();
  }
}
