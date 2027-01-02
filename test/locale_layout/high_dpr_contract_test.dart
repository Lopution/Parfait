import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/navigation/viewer_session.dart';
import 'package:parfait/app/ui/theme/parfait_theme_data.dart';
import 'package:parfait/app/widgets/feed/feed_grid.dart';
import 'package:parfait/app/widgets/feed/illust_card.dart';
import 'package:parfait/app/widgets/feed/illust_card_layout.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/features/illust/viewer/image_viewer_page.dart';

import '../helpers/card_world.dart';
import '../helpers/illust_fixtures.dart';
import '../helpers/locale_layout.dart';

void _applyHighDprView(
  WidgetTester tester, {
  required Size logicalSize,
  required double dpr,
  required double textScale,
}) {
  tester.view
    ..physicalSize = logicalSize * dpr
    ..devicePixelRatio = dpr;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
}

void main() {
  testWidgets(
    'zh-CN @ 4.0x DPR keeps IllustCard extent within 1 physical px and caps viewer preview decode',
    (tester) async {
      const logicalSize = Size(360, 800);
      const dpr = 4.0;
      const textScale = 1.15;
      const locale = Locale('zh', 'CN');
      const cardWidth = 172.0;
      final decodeWidth = (cardWidth * dpr).round();
      const physicalPxTol = 1.0 / dpr;

      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      _applyHighDprView(
        tester,
        logicalSize: logicalSize,
        dpr: dpr,
        textScale: textScale,
      );

      final (container, _, _) = await makeCardWorld();
      final entity = parseIllust(
        illustJson(
          404,
          title: '测试标题 Mixed 🎉 こんにちは',
          authorName: '绘师 Author ✍️',
          width: 800,
          height: 800,
        ),
      );

      late IllustCardExtentMetrics measured;
      late int previewDecode;
      late int viewerDecode;
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          container: container,
          home: Scaffold(
            body: Center(
              child: Builder(
                builder: (context) {
                  final type = ParfaitTheme.of(context).typography;
                  final titleStyle = type.labelLarge.copyWith(
                    fontWeight: FontWeight.bold,
                  );
                  final authorStyle = type.bodySmall;
                  measured = IllustCardExtentMetrics.measure(
                    context,
                    titleStyle: titleStyle,
                    authorStyle: authorStyle,
                    rankStyle: authorStyle,
                    rankPodiumStyle: titleStyle,
                  );
                  previewDecode = viewerPreviewDecodeWidth(context);
                  viewerDecode = ImageViewerPage.previewDecodeWidth(context);
                  return FeedItemExtent(
                    width: cardWidth,
                    decodeWidth: decodeWidth,
                    extentMetrics: measured,
                    child: SizedBox(
                      width: cardWidth,
                      child: IllustCard(entity: entity),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);

      final predicted = measured.extentFor(
        entity,
        width: cardWidth,
        decodeWidth: decodeWidth,
        quality: PreviewQuality.medium,
      );
      final actual = tester.getSize(find.byType(IllustCard)).height;
      expect(
        (actual - predicted).abs(),
        lessThanOrEqualTo(physicalPxTol),
        reason:
            'IllustCard height drift at 4.0x DPR exceeded 1 physical px '
            '(actual=$actual, predicted=$predicted)',
      );

      final cardParagraphs = find.descendant(
        of: find.byType(IllustCard),
        matching: find.byType(RichText),
      );
      var matchedTitle = false;
      var matchedAuthor = false;
      for (final element in cardParagraphs.evaluate()) {
        final paragraph = element.renderObject! as RenderParagraph;
        final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
        if (text == entity.title) {
          matchedTitle = true;
          expect(
            paragraph.getMaxIntrinsicHeight(paragraph.size.width),
            lessThanOrEqualTo(measured.titleHeight + physicalPxTol),
          );
        } else if (text == entity.user.name) {
          matchedAuthor = true;
          expect(
            paragraph.getMaxIntrinsicHeight(paragraph.size.width),
            lessThanOrEqualTo(measured.authorHeight + physicalPxTol),
          );
        }
      }
      expect(
        matchedTitle,
        isTrue,
        reason: 'IllustCard title paragraph missing',
      );
      expect(
        matchedAuthor,
        isTrue,
        reason: 'IllustCard author paragraph missing',
      );

      final viewportCap = (logicalSize.width * dpr * viewerPreviewScale).ceil();
      expect(viewerDecode, previewDecode);
      expect(previewDecode, lessThanOrEqualTo(kMaxViewerPreviewDecodeWidth));
      expect(previewDecode, lessThanOrEqualTo(viewportCap));
    },
  );

  testWidgets(
    'viewer preview decode target stays <= 2048px and <= 1.5x viewport width across 3.5x-4.0x DPR viewports',
    (tester) async {
      const cases = [
        (Size(320, 720), 4.0),
        (Size(360, 800), 3.5),
        (Size(540, 960), 4.0),
      ];
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (logicalSize, dpr) in cases) {
        _applyHighDprView(
          tester,
          logicalSize: logicalSize,
          dpr: dpr,
          textScale: 1.15,
        );
        late int previewDecode;
        await tester.pumpWidget(
          localeLayoutApp(
            locale: const Locale('zh', 'CN'),
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  previewDecode = viewerPreviewDecodeWidth(context);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        final physicalCap = (logicalSize.width * dpr * viewerPreviewScale)
            .ceil();
        expect(previewDecode, lessThanOrEqualTo(kMaxViewerPreviewDecodeWidth));
        expect(previewDecode, lessThanOrEqualTo(physicalCap));
      }
    },
    tags: const ['matrix'],
  );
}
