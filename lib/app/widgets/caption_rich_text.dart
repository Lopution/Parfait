import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../ui/theme/parfait_theme_data.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../navigation/route_facade.dart';
import 'errors/error_details.dart';
import 'expandable_text.dart';
import '../../core/entity/illust_caption.dart';
import '../../core/platform/android_intent_channel.dart';
import '../../core/platform/intent_router.dart';
import '../../l10n/context.dart';

/// Renders a parsed HTML caption with clickable links (U6), which open
/// through [openPixivLink].
class CaptionRichText extends ConsumerStatefulWidget {
  const CaptionRichText({super.key, required this.caption, this.maxLines});

  final String caption;

  /// Collapses a longer caption to this many lines behind a Show more
  /// toggle ([ExpandableText]); null shows it in full.
  final int? maxLines;

  @override
  ConsumerState<CaptionRichText> createState() => _CaptionRichTextState();
}

class _CaptionRichTextState extends ConsumerState<CaptionRichText> {
  /// One recognizer per distinct href, reused across rebuilds. TextSpan
  /// recognizers are not pooled — each must be disposed with the state.
  final Map<String, TapGestureRecognizer> _recognizers = {};
  late String _parsedSource = widget.caption;
  late var _parsed = parseIllustCaption(widget.caption);

  @override
  void didUpdateWidget(CaptionRichText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.caption != _parsedSource) {
      _parsedSource = widget.caption;
      _parsed = parseIllustCaption(widget.caption);
      final activeHrefs = <String>{
        for (final span in _parsed.spans)
          if (span is CaptionLink) span.href,
      };
      _recognizers.removeWhere((href, recognizer) {
        if (activeHrefs.contains(href)) return false;
        recognizer.dispose();
        return true;
      });
    }
  }

  @override
  void dispose() {
    for (final recognizer in _recognizers.values) {
      recognizer.dispose();
    }
    super.dispose();
  }

  void _openLink(String href) => openPixivLink(context, ref, href);

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final bodyStyle = theme.typography.bodyMedium;
    final linkStyle = bodyStyle.copyWith(
      color: theme.colors.accentText,
      decoration: TextDecoration.underline,
      decorationColor: theme.colors.accentText,
    );

    final spans = <InlineSpan>[];
    for (final span in _parsed.spans) {
      switch (span) {
        case CaptionText(:final text):
          spans.add(TextSpan(text: text));
        case CaptionBreak():
          spans.add(const TextSpan(text: '\n'));
        case CaptionLink(:final href, :final text):
          final recognizer = _recognizers.putIfAbsent(
            href,
            () => TapGestureRecognizer()..onTap = () => _openLink(href),
          );
          spans.add(
            TextSpan(
              text: text.isEmpty ? href : text,
              style: linkStyle,
              recognizer: recognizer,
            ),
          );
      }
    }

    final text = TextSpan(children: spans);
    final maxLines = widget.maxLines;
    if (maxLines == null) return Text.rich(text, style: bodyStyle);
    return ExpandableText(text, maxLines: maxLines, style: bodyStyle);
  }
}

/// Opens [href] as a caption link does, and as deep links resolve
/// ([IntentRouter.route]): a user or work, on www.pixiv.net or as
/// `pixiv://`, inside the app; any other app link (`pixiv://account`
/// included) nowhere; anything else through the outbound Android intent,
/// a failure saying so.
void openPixivLink(BuildContext context, WidgetRef ref, String href) {
  final uri = Uri.tryParse(href);
  switch (uri == null ? null : _linkRoute(uri)) {
    case UserRoute(:final userId):
      // The facade pushes its own route with the right-in rhythm.
      unawaited(openUser(context, userId));
    case IllustRoute(:final illustId):
      unawaited(openIllust(context, illustId));
    case _ when uri?.scheme == 'pixiv' || uri?.scheme == 'parfait':
      // No page here for it; Android would only hand it back.
      break;
    case _:
      final opener = ref.read(outboundUrlOpenerProvider);
      unawaited(
        opener.openExternal(href).catchError((Object error) {
          if (context.mounted) {
            showErrorSnackBar(
              context,
              action: context.l10n.illustDetailOpenLinkFailed,
              error: error,
            );
          }
        }),
      );
  }
}

/// The deep-link allowlist refuses anything after a work or user id
/// (`/artworks/1?p=2`, `/users/7/illustrations`). A caption link to such
/// a page opened in the app before, so its kind and id alone are routed
/// too, after an optional language segment.
DeepLinkRoute _linkRoute(Uri uri) {
  final route = IntentRouter.route(uri);
  if (route is! UnknownRoute || !const {'http', 'https'}.contains(uri.scheme)) {
    return route;
  }
  // A user name or a port is no page's address: the router refuses them,
  // and the rebuilt address below must not drop them. A fragment
  // (`#manga`) is part of the page, as the query is.
  if (uri.userInfo.isNotEmpty || uri.hasPort) return route;
  // Raw segments: the router decodes them and refuses what is not UTF-8.
  final segments = uri.path.split('/').where((s) => s.isNotEmpty);
  final kept = segments.firstOrNull?.length == 2 ? 3 : 2;
  return IntentRouter.route(
    Uri(
      scheme: uri.scheme,
      host: uri.host,
      path: '/${segments.take(kept).join('/')}',
    ),
  );
}
