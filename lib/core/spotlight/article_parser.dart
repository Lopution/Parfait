import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../network/api_error.dart';
import 'spotlight_models.dart';

/// Parses a www.pixivision.net article page into typed blocks for in-app
/// rendering (no webview).
///
/// Structure:
/// - `article .am__body` holds the content; the `_feature` layout nests the
///   real blocks one wrapper deeper.
/// - `.am__work` cards carry the author avatar inside a `/users/<id>`
///   link, an `h3` title, the author name inside `.am__work__user-name`
///   and the work image inside an `/artworks/<id>` link — the avatar comes
///   first, so the work image is never "the first img of the card".
/// - `article header` carries category, date, title and tags; a lead
///   paragraph, when present, is a `p` inside it.
SpotlightArticleBody parseSpotlightArticle(String html) {
  final document = html_parser.parse(html);
  final article = document.querySelector('article');
  if (article == null) {
    throw const ApiParseError('spotlight page has no article element');
  }
  final bodyElement = article.querySelector('.am__body');
  if (bodyElement == null) {
    throw const ApiParseError('spotlight article has no .am__body');
  }
  // `_feature` articles wrap the real blocks in a single inner container.
  final container = bodyElement.children.firstWhere(
    (c) => c.classes.contains('_feature'),
    orElse: () => bodyElement,
  );
  final blocks = <SpotlightBlock>[];
  for (final element in container.children) {
    _collectBlock(element, blocks);
  }
  if (blocks.isEmpty) {
    throw const ApiParseError('spotlight article body is empty');
  }
  final header = article.querySelector('header');
  final title =
      article.querySelector('h1')?.text.trim() ??
      document.querySelector('title')?.text.trim() ??
      '';
  return SpotlightArticleBody(
    title: title,
    description: _headerDescription(header),
    blocks: blocks,
  );
}

/// Only the header's paragraphs: its category, date, title and tag list
/// are not a description.
String? _headerDescription(dom.Element? header) {
  if (header == null) return null;
  final text = header
      .querySelectorAll('p')
      .map((p) => p.text.trim())
      .where((text) => text.isNotEmpty)
      .join('\n');
  return text.isEmpty ? null : text;
}

void _collectBlock(dom.Element element, List<SpotlightBlock> out) {
  if (element.classes.contains('am__work')) {
    final card = _parseIllustCard(element);
    if (card != null) out.add(card);
    return;
  }
  switch (element.localName) {
    case 'p':
      final segments = _paragraphSegments(element);
      if (segments.isNotEmpty) {
        out.add(SpotlightParagraph(segments));
      } else {
        // `<p><img></p>` — a standalone image wrapped in a paragraph.
        for (final img in element.querySelectorAll('img')) {
          final image = _imageBlock(img);
          if (image != null) out.add(image);
        }
      }
    case 'h1' || 'h2' || 'h3' || 'h4':
      final text = element.text.trim();
      if (text.isNotEmpty) {
        out.add(
          SpotlightHeading(text, level: int.parse(element.localName![1])),
        );
      }
    case 'img':
      final image = _imageBlock(element);
      if (image != null) out.add(image);
    default:
      // Wrappers (section/div/figure/ul/blockquote/…) recurse so nested
      // paragraphs and cards are still found; leaf elements with text that
      // are not handled above degrade to a paragraph.
      if (element.children.isNotEmpty) {
        for (final child in element.children) {
          _collectBlock(child, out);
        }
      } else {
        final text = element.text.trim();
        if (text.isNotEmpty) {
          out.add(SpotlightParagraph(_paragraphSegments(element)));
        }
      }
  }
}

final _articleWhitespaceRe = RegExp(r'\s+');

/// Flattens a paragraph into ordered (text, href) runs; nested inline
/// markup (em/strong inside or around links) keeps the link context.
List<({String text, String? href})> _paragraphSegments(dom.Element element) {
  final segments = <({String text, String? href})>[];
  void walk(dom.Node node, String? href) {
    if (node is dom.Text) {
      final text = node.text.replaceAll(_articleWhitespaceRe, ' ');
      if (text.trim().isNotEmpty) segments.add((text: text, href: href));
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName;
    if (tag == 'br') return;
    final next = tag == 'a' ? node.attributes['href'] ?? href : href;
    for (final child in node.nodes) {
      walk(child, next);
    }
  }

  for (final node in element.nodes) {
    walk(node, null);
  }
  return segments;
}

/// The eyecatch is the `aie__image` inside `._article-illust-eyecatch`.
SpotlightImage? _imageBlock(dom.Element img) => switch (_imageUrl(img)) {
  final url? => SpotlightImage(url, cover: img.classes.contains('aie__image')),
  null => null,
};

String? _imageUrl(dom.Element img) {
  for (final attr in const ['src', 'data-src', 'data-original']) {
    final value = img.attributes[attr];
    if (value != null && value.isNotEmpty) return value;
  }
  return null;
}

final _artworksPattern = RegExp(r'/artworks/(\d+)');
final _usersPattern = RegExp(r'/users/(\d+)');

int? _idFromHref(dom.Element? link, RegExp pattern) =>
    switch (link?.attributes['href']) {
      final href? => int.tryParse(pattern.firstMatch(href)?.group(1) ?? ''),
      null => null,
    };

SpotlightIllustCard? _parseIllustCard(dom.Element element) {
  final link = element.querySelector('a[href*="/artworks/"]');
  final illustId = _idFromHref(link, _artworksPattern);
  if (illustId == null) return null;
  final image = element.querySelector('a[href*="/artworks/"] img');
  final title =
      element.querySelector('h3')?.text.trim() ??
      element.querySelector('h2, h4')?.text.trim() ??
      link?.text.trim() ??
      '';
  final userLink = element.querySelector('a[href*="/users/"]');
  final avatar = element.querySelector('a[href*="/users/"] img');
  final userName = element.querySelector('.am__work__user-name a')?.text.trim();
  return SpotlightIllustCard(
    illustId: illustId,
    title: title,
    imageUrl: image == null ? null : _imageUrl(image),
    userName: userName == null || userName.isEmpty ? null : userName,
    userId: _idFromHref(userLink, _usersPattern),
    userAvatarUrl: avatar == null ? null : _imageUrl(avatar),
  );
}
