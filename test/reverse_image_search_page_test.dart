import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/core/platform/app_storage_paths.dart';
import 'package:parfait/core/platform/desktop_file_drop.dart';
import 'package:parfait/core/platform/image_clipboard.dart';
import 'package:parfait/core/platform/platform_caps.dart';
import 'package:parfait/core/reverse_image/image_input.dart';
import 'package:parfait/core/reverse_image/reverse_image_engine.dart';
import 'package:parfait/core/reverse_image/reverse_image_external.dart';
import 'package:parfait/core/reverse_image/reverse_image_platform.dart';
import 'package:parfait/core/reverse_image/reverse_image_provider.dart';
import 'package:parfait/features/search/reverse_image_html_results_view.dart';
import 'package:parfait/features/search/reverse_image_search_page.dart';
import 'package:parfait/l10n/app_localizations.dart';

import 'helpers/connectivity_channels.dart';
import 'helpers/image_headers.dart';
import 'helpers/localized_app.dart';
import 'helpers/platform_channels.dart';
import 'helpers/prompt_host.dart';
import 'helpers/reverse_image_world.dart';

Map<ReverseImageEngine, ReverseImageProvider> _sauceNao(
  ReverseImageProvider provider,
) => {ReverseImageEngine.sauceNao: provider};

Future<void> _pickAndSearch(WidgetTester tester) async {
  await tester.tap(find.text('选择图片'));
  await pumpUntilVisible(tester, find.text('开始反向搜图'));
  await tester.ensureVisible(find.text('开始反向搜图'));
  await tester.tap(find.text('开始反向搜图'));
}

Future<void> _pumpPage(
  WidgetTester tester, {
  ReverseImageInputPlatform? platform,
  required Map<ReverseImageEngine, ReverseImageProvider> providers,
  ReverseImageInputReference? initialReference,
  ReverseImageEngine? initialEngine,
  ReverseImageUploadArmer? uploadArmer,
  PlatformCaps caps = const PlatformCaps(isAndroid: true),
  List<Override> extraOverrides = const [],
  bool settle = true,
}) async {
  await tester.pumpWidget(
    localizedApp(
      overrides: [
        platformCapsProvider.overrideWithValue(caps),
        ...extraOverrides,
      ],
      builder: promptHostBuilder,
      home: ReverseImageSearchPage(
        initialReference: initialReference,
        platform: platform,
        providers: providers,
        initialEngine: initialEngine,
        uploadArmer: uploadArmer,
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

void main() {
  late Directory directory;
  late File image;
  late FakeReverseImagePlatform platform;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('reverse-image-page-');
    image = writeTinyPng(directory);
    platform = FakeReverseImagePlatform(image);
    InAppWebViewPlatform.instance = FakeInAppWebViewPlatform();
    answerConnectivityChannels();
  });

  tearDown(() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  testWidgets(
    'picker shows upload privacy disclosure, ready preview, and keeps image on provider failure',
    (tester) async {
      await _pumpPage(
        tester,
        platform: platform,
        providers: _sauceNao(
          UnavailableReverseImageProvider(
            reason: 'structured service is unavailable',
          ),
        ),
      );

      expect(
        find.text(lookupAppLocalizations(zhCN).searchReverseIntro),
        findsOneWidget,
      );
      expect(find.text('选择图片'), findsOneWidget);
      await tester.tap(find.text('选择图片'));
      await pumpUntilVisible(tester, find.text('图片已准备好'));
      expect(
        find.descendant(
          of: find.byType(ParfaitSurface),
          matching: find.byType(Image),
        ),
        findsWidgets,
      );
      expect(find.text('开始反向搜图'), findsOneWidget);

      await tester.tap(find.text('开始反向搜图'));
      await pumpUntilVisible(tester, find.text('SauceNAO 暂时无法使用'));
      expect(platform.deletedPaths, isEmpty);
    },
  );

  testWidgets('ACTION_SEND reference enters the same prepared flow', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      platform: platform,
      settle: false,
      providers: _sauceNao(
        UnavailableReverseImageProvider(
          reason: 'structured service is unavailable',
        ),
      ),
      initialReference: const ReverseImageInputReference(
        contentUri: 'content://share/42',
        mimeType: 'image/png',
        sizeBytes: 128,
        hasReadUriPermission: true,
        source: ReverseImageInputSource.androidSend,
      ),
    );
    await pumpUntilVisible(tester, find.text('图片已准备好'));
    expect(find.text('图片已准备好'), findsWidgets);
    expect(find.text('开始反向搜图'), findsOneWidget);
  });

  testWidgets('rate limited search shows the wait seconds', (tester) async {
    await _pumpPage(
      tester,
      platform: platform,
      providers: _sauceNao(
        OutcomeReverseImageProvider(
          ReverseImageSearchFailure(
            code: ReverseImageProviderFailureCode.rateLimited,
            message: 'provider is rate limited',
            retryable: true,
            retryAfter: const Duration(seconds: 27),
          ),
        ),
      ),
    );
    await _pickAndSearch(tester);
    await pumpUntilVisible(tester, find.textContaining('27'));
    expect(find.text('约 27 秒后可重试'), findsOneWidget);
    expect(find.byIcon(UiIcons.errorOutline), findsWidgets);
  });

  testWidgets('a challenge offers the engine web page with the image armed', (
    tester,
  ) async {
    final armer = _FakeArmer('content://armed/1');
    await _pumpPage(
      tester,
      platform: platform,
      uploadArmer: armer,
      providers: _sauceNao(
        OutcomeReverseImageProvider(
          ReverseImageSearchFailure(
            code: ReverseImageProviderFailureCode.challenge,
            message: 'SauceNAO returned a challenge page',
          ),
        ),
      ),
    );
    await _pickAndSearch(tester);
    await pumpUntilVisible(tester, find.text('SauceNAO 要求人机验证；可以在网页中完成验证后搜索'));

    await tester.tap(find.text('在网页中搜索'));
    await pumpUntilVisible(tester, find.text('点按页面中的上传按钮开始搜索，已选图片会自动填入。'));
    expect(armer.armedPaths, hasLength(1));
  });

  testWidgets('an input outside engine constraints disables the search', (
    tester,
  ) async {
    final webp = File('${directory.path}/image.webp')
      ..writeAsBytesSync(webpHeader(64, 64));
    await _pumpPage(
      tester,
      platform: FakeReverseImagePlatform(webp, mimeType: 'image/webp'),
      providers: _sauceNao(
        OutcomeReverseImageProvider(ReverseImageSearchSuccess()),
      ),
      initialEngine: ReverseImageEngine.iqdb,
    );
    await tester.tap(find.text('选择图片'));
    await pumpUntilVisible(tester, find.text('图片已准备好'));

    expect(find.text('当前图片不满足该引擎的输入限制'), findsOneWidget);
    expect(
      tester
          .widget<ParfaitButton>(find.widgetWithText(ParfaitButton, '开始反向搜图'))
          .onPressed,
      isNull,
    );
  });

  testWidgets('progress cancel stops the search but stays on the page', (
    tester,
  ) async {
    await tester.pumpWidget(
      localizedApp(
        overrides: const [],
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => ReverseImageSearchPage(
                      platform: platform,
                      providers: _sauceNao(
                        OutcomeReverseImageProvider.blocking(),
                      ),
                    ),
                  ),
                ),
                child: const Text('open reverse search'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('open reverse search'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    await _pickAndSearch(tester);
    await pumpUntilVisible(tester, find.text('正在搜索…'));

    await tester.tap(find.text('取消'));
    await pumpUntilVisible(tester, find.text('图片已准备好'));

    expect(find.byType(ReverseImageSearchPage), findsOneWidget);
    expect(find.text('图片已准备好'), findsWidgets);
    expect(find.text('开始反向搜图'), findsOneWidget);
    expect(platform.deletedPaths, isEmpty);
  });

  testWidgets('reads platformCapsProvider instead of static host platform', (
    tester,
  ) async {
    final methods = <String>[];
    mockMethodChannel(const MethodChannel('parfait/reverse_image_input'), (
      call,
    ) async {
      methods.add(call.method);
      return null;
    });
    await _pumpPage(
      tester,
      providers: _sauceNao(UnavailableReverseImageProvider(reason: 'unused')),
    );
    await tester.tap(find.text('选择图片'));
    await tester.pump();
    expect(methods, ['pickImage']);
  });

  testWidgets(
    'shows browser fallback for resultUrl and parsed clickable matches for HTML on Linux',
    (tester) async {
      await _pumpPage(
        tester,
        platform: platform,
        caps: const PlatformCaps(isLinux: true),
        providers: _sauceNao(
          OutcomeReverseImageProvider(
            ReverseImageSearchWebView(
              resultUrl: Uri.parse('https://saucenao.com/search.php?url=x'),
              observedAt: 'test',
            ),
          ),
        ),
      );
      await _pickAndSearch(tester);
      await pumpUntilVisible(tester, find.text('在浏览器打开'));
      expect(find.byType(InAppWebView), findsNothing);

      final openedExternal = <Uri>[];
      final pushedLocations = <String>[];
      const html = '''
        <div class="result">
          <table><tr><td class="resulttablecontent">
            <div class="resultsimilarityinfo">96.4%</div>
            <div class="resulttitle"><strong>Moonlit Harbor</strong></div>
            <a href="https://www.pixiv.net/artworks/424242">424242</a>
          </td></tr></table>
        </div>
        <div class="result">
          <table><tr><td class="resulttablecontent">
            <div class="resultsimilarityinfo">87.2%</div>
            <div class="resulttitle"><strong>External Mirror</strong></div>
            <a href="https://danbooru.donmai.us/posts/777">post</a>
          </td></tr></table>
        </div>
      ''';
      final router = GoRouter(
        initialLocation: '/reverse-image',
        routes: [
          GoRoute(
            path: '/reverse-image',
            builder: (_, _) => ReverseImageSearchPage(
              platform: platform,
              externalLauncher: _RecordingExternalLauncher(openedExternal),
              providers: _sauceNao(
                OutcomeReverseImageProvider(
                  ReverseImageSearchWebView(html: html, observedAt: 'test'),
                ),
              ),
            ),
            routes: [
              GoRoute(
                path: 'illust/:id',
                builder: (_, state) {
                  pushedLocations.add(state.uri.toString());
                  return Scaffold(
                    body: Text('illust-${state.pathParameters['id']}'),
                  );
                },
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        localizedRouterApp(
          router,
          overrides: [
            platformCapsProvider.overrideWithValue(
              const PlatformCaps(isLinux: true),
            ),
          ],
          builder: promptHostBuilder,
        ),
      );
      await tester.pumpAndSettle();
      await _pickAndSearch(tester);
      await pumpUntilVisible(tester, find.text('Moonlit Harbor'));

      expect(find.byType(InAppWebView), findsNothing);
      expect(find.byType(ReverseImageHtmlResultsView), findsOneWidget);
      expect(find.text('96.4%'), findsOneWidget);
      expect(find.text('External Mirror'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('reverse-html-match-1')));
      await tester.pump();
      expect(openedExternal, [
        Uri.parse('https://danbooru.donmai.us/posts/777'),
      ]);

      await tester.tap(find.byKey(const ValueKey('reverse-html-match-0')));
      await tester.pumpAndSettle();
      expect(pushedLocations, ['/reverse-image/illust/424242']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'desktop Ctrl+V pastes clipboard image, reports empty clipboard, and handles file drop',
    (tester) async {
      final previousPaths = AppStoragePaths.active;
      AppStoragePaths.setActive(
        AppStoragePaths.dev(directory, profileName: 'rev-test'),
      );
      addTearDown(() => AppStoragePaths.setActive(previousPaths));

      Uint8List? clipboardImage;
      final dropEvents = StreamController<DesktopFileDropEvent>.broadcast();
      addTearDown(dropEvents.close);

      await _pumpPage(
        tester,
        platform: platform,
        caps: const PlatformCaps(isWindows: true),
        providers: _sauceNao(UnavailableReverseImageProvider(reason: 'unused')),
        extraOverrides: [
          desktopImageClipboardReaderProvider.overrideWithValue((
            targetPath,
          ) async {
            final bytes = clipboardImage;
            if (bytes == null || bytes.isEmpty) return false;
            await File(targetPath).writeAsBytes(bytes, flush: true);
            return true;
          }),
          desktopFileDropSourceProvider.overrideWithValue(
            _StreamDropSource(dropEvents.stream),
          ),
        ],
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await pumpUntilVisible(tester, find.text('剪贴板中没有图片'));

      clipboardImage = image.readAsBytesSync();
      await tester.tap(find.text('粘贴图片'));
      await pumpUntilVisible(tester, find.text('开始反向搜图'));

      dropEvents.add(const DesktopFileDropEntered());
      await tester.pump();
      expect(
        find.byKey(const ValueKey('desktop-file-drop-overlay')),
        findsOneWidget,
      );
      dropEvents.add(DesktopFileDropped([image.path]));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('desktop-file-drop-overlay')),
        findsNothing,
      );
      await pumpUntilVisible(tester, find.text('开始反向搜图'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}

class _StreamDropSource implements DesktopFileDropSource {
  const _StreamDropSource(this.events);

  @override
  final Stream<DesktopFileDropEvent> events;
}

class _RecordingExternalLauncher implements ReverseImageExternalLauncher {
  _RecordingExternalLauncher(this.opened);

  final List<Uri> opened;

  @override
  Future<void> open(Uri uri) async {
    validateExternalResultUrl(uri);
    opened.add(uri);
  }
}

class _FakeArmer implements ReverseImageUploadArmer {
  _FakeArmer(this.result);

  final String? result;
  final armedPaths = <String>[];
  int disarmCount = 0;

  @override
  Future<String?> armUpload(
    String path, {
    Set<String> allowedHosts = const {},
  }) async {
    armedPaths.add(path);
    return result;
  }

  @override
  Future<void> disarmUpload() async {
    disarmCount++;
  }
}
