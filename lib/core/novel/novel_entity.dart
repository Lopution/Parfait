import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../entity/json_read.dart';
import '../user/user_entity.dart';
import 'novel_markup.dart';
import 'novel_markup_parser.dart';

export 'novel_markup.dart';
export 'novel_markup_parser.dart';

class NovelTag {
  const NovelTag({required this.name, this.translatedName});

  final String name;
  final String? translatedName;
}

class NovelSeriesEntry {
  const NovelSeriesEntry({
    required this.id,
    required this.title,
    required this.viewable,
    this.contentOrder,
    this.viewableMessage,
    this.novel,
  });

  final int id;
  final String title;
  final bool viewable;

  /// The novel's place in the series, from one: its 「第 n 话」.
  final int? contentOrder;
  final String? viewableMessage;

  /// The whole novel, for a viewable entry; a restricted one carries only
  /// what the row needs to say why it cannot open.
  final NovelEntity? novel;
}

/// Domain representation of a Pixiv novel.
///
/// List endpoints normally contain metadata only.  [contentAvailable] keeps
/// that distinction explicit so a preview can be displayed and opened without
/// accidentally treating a missing body as an empty body.
class NovelEntity {
  const NovelEntity({
    required this.id,
    required this.title,
    required this.caption,
    required this.user,
    required this.tags,
    required this.textLength,
    required this.contentVersion,
    required this.paragraphs,
    this.seriesId,
    this.seriesTitle,
    this.coverImageUrl,
    this.markup,
    this.restrict = 0,
    this.xRestrict = 0,
    this.isOriginal = false,
    this.isBookmarked = false,
    this.totalBookmarks = 0,
    this.totalView = 0,
    this.totalComments = 0,
    this.visible = true,
    this.isMuted = false,
    this.isMyPixivOnly = false,
    this.isXRestricted = false,
    this.novelAiType = 0,
    this.createDate,
    this.contentAvailable = false,
    this.embeddedImages = const {},
    this.embeddedIllustThumbs = const {},
    this.seriesPrevId,
    this.seriesNextId,
    this.markerPage,
  });

  final int id;
  final String title;
  final String caption;
  final UserEntity user;
  final List<NovelTag> tags;
  final int textLength;
  final String contentVersion;
  final List<NovelParagraph> paragraphs;
  final int? seriesId;
  final String? seriesTitle;
  final String? coverImageUrl;
  final NovelMarkupDocument? markup;
  final int restrict;
  final int xRestrict;
  final bool isOriginal;
  final bool isBookmarked;
  final int totalBookmarks;
  final int totalView;
  final int totalComments;
  final bool visible;
  final bool isMuted;
  final bool isMyPixivOnly;
  final bool isXRestricted;
  final int novelAiType;
  final String? createDate;
  final bool contentAvailable;

  /// `uploadedimage` identifier → its URLs in the webview payload.
  final Map<String, NovelUploadedImage> embeddedImages;

  /// `pixivimage` identifier → preview URL resolved from the webview
  /// payload's `illusts` map.
  final Map<String, String> embeddedIllustThumbs;

  /// Adjacent series entries reported by the webview payload. Fallback
  /// navigation for novels whose `seriesId` is absent.
  final int? seriesPrevId;
  final int? seriesNextId;

  /// The Pixiv page (1-based) of the account's bookmark (Pixiv's marker)
  /// of this novel, from the webview payload; null when it has none or
  /// the body is not loaded.
  final int? markerPage;

  UserEntity get author => user;

  /// An uploaded image's URLs in the webview payload, or null.
  NovelUploadedImage? uploadedImage(NovelImageLoadRequest image) =>
      embeddedImages[image.identifier];

  /// The payload's preview of a Pixiv work's page, or null. A page is keyed
  /// `id-page`; a marker naming the work alone, or a payload keying it so,
  /// finds it by `id`.
  String? illustThumb(NovelImageLoadRequest image) =>
      embeddedIllustThumbs[image.identifier] ??
      embeddedIllustThumbs['${image.illustId}'];

  bool get isRestricted => !visible || isXRestricted;
  bool get isR18 => xRestrict == 1;
  bool get isR18G => xRestrict == 2;
  bool get isAi => novelAiType == 2;

  String get plainText =>
      markup?.plainText ??
      paragraphs.map((paragraph) => paragraph.text).join('\n');

  NovelEntity copyWith({
    Object? title = _unset,
    Object? caption = _unset,
    Object? tags = _unset,
    Object? textLength = _unset,
    Object? contentVersion = _unset,
    Object? paragraphs = _unset,
    Object? seriesId = _unset,
    Object? seriesTitle = _unset,
    Object? coverImageUrl = _unset,
    Object? markup = _unset,
    Object? isBookmarked = _unset,
    Object? visible = _unset,
    Object? contentAvailable = _unset,
    Object? embeddedImages = _unset,
    Object? embeddedIllustThumbs = _unset,
    Object? seriesPrevId = _unset,
    Object? seriesNextId = _unset,
    Object? markerPage = _unset,
  }) {
    return NovelEntity(
      id: id,
      title: identical(title, _unset) ? this.title : title as String,
      caption: identical(caption, _unset) ? this.caption : caption as String,
      user: user,
      tags: identical(tags, _unset) ? this.tags : tags as List<NovelTag>,
      textLength: identical(textLength, _unset)
          ? this.textLength
          : textLength as int,
      contentVersion: identical(contentVersion, _unset)
          ? this.contentVersion
          : contentVersion as String,
      paragraphs: identical(paragraphs, _unset)
          ? this.paragraphs
          : paragraphs as List<NovelParagraph>,
      seriesId: identical(seriesId, _unset) ? this.seriesId : seriesId as int?,
      seriesTitle: identical(seriesTitle, _unset)
          ? this.seriesTitle
          : seriesTitle as String?,
      coverImageUrl: identical(coverImageUrl, _unset)
          ? this.coverImageUrl
          : coverImageUrl as String?,
      markup: identical(markup, _unset)
          ? this.markup
          : markup as NovelMarkupDocument?,
      restrict: restrict,
      xRestrict: xRestrict,
      isOriginal: isOriginal,
      isBookmarked: identical(isBookmarked, _unset)
          ? this.isBookmarked
          : isBookmarked as bool,
      totalBookmarks: totalBookmarks,
      totalView: totalView,
      totalComments: totalComments,
      visible: identical(visible, _unset) ? this.visible : visible as bool,
      isMuted: isMuted,
      isMyPixivOnly: isMyPixivOnly,
      isXRestricted: isXRestricted,
      novelAiType: novelAiType,
      createDate: createDate,
      contentAvailable: identical(contentAvailable, _unset)
          ? this.contentAvailable
          : contentAvailable as bool,
      embeddedImages: identical(embeddedImages, _unset)
          ? this.embeddedImages
          : embeddedImages as Map<String, NovelUploadedImage>,
      embeddedIllustThumbs: identical(embeddedIllustThumbs, _unset)
          ? this.embeddedIllustThumbs
          : embeddedIllustThumbs as Map<String, String>,
      seriesPrevId: identical(seriesPrevId, _unset)
          ? this.seriesPrevId
          : seriesPrevId as int?,
      seriesNextId: identical(seriesNextId, _unset)
          ? this.seriesNextId
          : seriesNextId as int?,
      markerPage: identical(markerPage, _unset)
          ? this.markerPage
          : markerPage as int?,
    );
  }

  static const _unset = Object();

  /// Merges the body resolved from `/webview/v2/novel` into a metadata entity.
  ///
  /// `/v2/novel/detail` never carries `novel_text`; the webview page's
  /// embedded pixiv object is the only source. A null [text] keeps the
  /// entity metadata-only while still recording navigation/image fields.
  /// Deterministic version hash for webview novel text.
  static String computeWebContentVersion(String text) =>
      sha256.convert(utf8.encode(jsonEncode(text))).toString();

  NovelEntity withWebContent(
    String? text, {
    Map<String, NovelUploadedImage> embeddedImages = const {},
    Map<String, String> embeddedIllustThumbs = const {},
    int? seriesPrevId,
    int? seriesNextId,
    int? markerPage,
    NovelMarkupDocument? parsedMarkup,
    String? parsedContentVersion,
  }) {
    if (text == null) {
      return copyWith(
        embeddedImages: Map<String, NovelUploadedImage>.unmodifiable(
          embeddedImages,
        ),
        embeddedIllustThumbs: Map<String, String>.unmodifiable(
          embeddedIllustThumbs,
        ),
        seriesPrevId: seriesPrevId,
        seriesNextId: seriesNextId,
        markerPage: markerPage,
      );
    }
    final markup = parsedMarkup ?? NovelContentMapper.parse(text, images: true);
    final paragraphs = markup.paragraphs;
    final version = parsedContentVersion ?? computeWebContentVersion(text);
    return copyWith(
      // Keep the API `text_length` when present — it is pixiv's official
      // count (and what list rows already show). The parsed-paragraph sum
      // excludes markup and would silently change the number on reopen.
      textLength: textLength == 0
          ? paragraphs.fold<int>(0, (total, item) => total + item.text.length)
          : textLength,
      contentVersion: version,
      paragraphs: List<NovelParagraph>.unmodifiable(paragraphs),
      markup: markup,
      contentAvailable: true,
      embeddedImages: Map<String, NovelUploadedImage>.unmodifiable(
        embeddedImages,
      ),
      embeddedIllustThumbs: Map<String, String>.unmodifiable(
        embeddedIllustThumbs,
      ),
      seriesPrevId: seriesPrevId,
      seriesNextId: seriesNextId,
      markerPage: markerPage,
    );
  }

  /// Parses either a list/detail novel object.  The parser never accepts an
  /// HTML body; only JSON `content` or a structured JSON content list is used.
  factory NovelEntity.fromJson(Map<String, dynamic> json) {
    final id = requireParsedPositiveInt(json['id'], 'novel.id');
    final title = requireString(json['title'], 'novel.title');
    final userJson = json['user'];
    if (userJson is! Map<String, dynamic>) {
      throw const FormatException('novel.user is missing or malformed');
    }
    final user = UserEntity.fromUserJson(userJson);
    final rawContent = json.containsKey('content')
        ? json['content']
        : json['novel_text'];
    final contentAvailable = rawContent is String || rawContent is List;
    final markup = contentAvailable
        ? NovelContentMapper.parse(rawContent)
        : null;
    final paragraphs = markup?.paragraphs ?? const <NovelParagraph>[];
    final series = readMap(json['series']);
    final imageUrls = readMap(json['image_urls']);
    final contentSeed = rawContent == null
        ? 'metadata:$id:${json['text_length'] ?? 0}'
        : jsonEncode(rawContent);
    final contentVersion = sha256.convert(utf8.encode(contentSeed)).toString();
    final apiTextLength = readNonNegativeIntOrZero(json['text_length']);

    return NovelEntity(
      id: id,
      title: title,
      caption: readOptionalString(json['caption']) ?? '',
      user: user,
      tags: _tags(json['tags']),
      textLength: apiTextLength == 0 && contentAvailable
          ? paragraphs.fold<int>(0, (total, item) => total + item.text.length)
          : apiTextLength,
      contentVersion: contentVersion,
      paragraphs: List.unmodifiable(paragraphs),
      seriesId: readPositiveInt(series['id']),
      seriesTitle: readOptionalString(series['title']),
      coverImageUrl: readFirstString(imageUrls, const [
        'medium',
        'large',
        'square_medium',
      ]),
      markup: markup,
      restrict: readNonNegativeIntOrZero(json['restrict']),
      xRestrict: readNonNegativeIntOrZero(json['x_restrict']),
      isOriginal: json['is_original'] == true,
      isBookmarked: json['is_bookmarked'] == true,
      totalBookmarks: readNonNegativeIntOrZero(json['total_bookmarks']),
      totalView: readNonNegativeIntOrZero(json['total_view']),
      totalComments: readNonNegativeIntOrZero(json['total_comments']),
      visible: json['visible'] is! bool || json['visible'] == true,
      isMuted: json['is_muted'] == true,
      isMyPixivOnly: json['is_mypixiv_only'] == true,
      isXRestricted: json['is_x_restricted'] == true,
      novelAiType: readNonNegativeIntOrZero(json['novel_ai_type']),
      createDate: readOptionalString(json['create_date']),
      contentAvailable: contentAvailable,
    );
  }

  factory NovelEntity.fromDetailJson(Map<String, dynamic> json) {
    final novel = json['novel'];
    if (novel is! Map<String, dynamic>) {
      throw const FormatException('novel detail envelope is missing novel');
    }
    return NovelEntity.fromJson(novel);
  }

  @override
  String toString() => 'NovelEntity($id, $title)';
}

/// Converts Pixiv's plain-text novel body into stable paragraph blocks.
abstract final class NovelContentMapper {
  static NovelMarkupDocument parse(
    Object? raw, {
    NovelMarkupBudget budget = const NovelMarkupBudget(),
    NovelMarkupProgressCallback? onProgress,
    bool images = false,
  }) {
    final parser = NovelMarkupParser(budget: budget, images: images);
    if (raw is String) {
      return parser.parse(raw, onProgress: onProgress);
    }
    if (raw is! List) {
      throw const FormatException('novel content is not JSON text or a list');
    }
    final source = StringBuffer();
    var hasMoreItems = false;
    for (var index = 0; index < raw.length; index++) {
      if (source.length >= budget.maxSourceUnits) {
        hasMoreItems = true;
        break;
      }
      final item = raw[index];
      String? part;
      if (item is String) {
        part = item;
      } else if (item is Map<String, dynamic>) {
        final text = item['text'] ?? item['content'];
        if (text is String) {
          part = text;
        }
      }
      if (part == null) {
        // Preserve an unknown JSON block visibly rather than dropping content
        // or pretending it was successfully rendered. The fallback is bounded
        // because the body parser owns a finite source budget.
        final encoded = jsonEncode(item);
        part = encoded.length <= budget.maxMarkerUnits
            ? encoded
            : '${encoded.substring(0, budget.maxMarkerUnits)}…';
      }
      if (index > 0) source.write('\n');
      final remaining = budget.maxSourceUnits - source.length;
      if (part.length > remaining) {
        source.write(part.substring(0, remaining));
        hasMoreItems = true;
        break;
      }
      source.write(part);
      hasMoreItems = index + 1 < raw.length;
    }
    if (hasMoreItems && source.length < budget.maxSourceUnits) {
      source.write('\n');
    }
    return parser.parse(source.toString(), onProgress: onProgress);
  }

  static List<NovelParagraph> fromText(String raw) => parse(raw).paragraphs;
}

List<NovelTag> _tags(Object? value) {
  if (value is! List) return const [];
  return [
    for (final item in value)
      if (item is Map<String, dynamic> && item['name'] is String)
        NovelTag(
          name: item['name'] as String,
          translatedName: readOptionalString(item['translated_name']),
        ),
  ];
}
