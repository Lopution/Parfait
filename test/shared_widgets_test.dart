import 'dart:async' show unawaited;
import 'dart:ui' show PointerDeviceKind, SemanticsValidationResult, Tristate;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/app_snack_bar.dart';
import 'package:parfait/app/widgets/app_top_bar.dart';
import 'package:parfait/app/widgets/artwork_controls.dart';
import 'package:parfait/app/widgets/author_row.dart';
import 'package:parfait/app/widgets/feed/feed_states.dart';
import 'package:parfait/app/widgets/person_card.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/network/api_error.dart';
import 'package:parfait/core/network/network_restore_signal.dart';
import 'package:parfait/core/paging/paged_feed_controller.dart';
import 'package:parfait/features/login/login_webview_error_card.dart';

import 'helpers/fake_account.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/stub_router.dart';
import 'helpers/view_size.dart';

Future<GoRouter> _pumpAuthorOnRouter(WidgetTester tester, Widget row) async {
  final router = stubGoRouter(
    '/recommended',
    routes: [
      stubRoute('/recommended', [stubRoute('user/:userId')]),
    ],
  );
  await tester.pumpWidget(
    localizedRouterApp(
      router,
      overrides: await signedInAccountOverrides(
        const Account(id: '100', userId: 100, name: 't'),
      ),
    ),
  );
  await tester.pump();
  router.routerDelegate.navigatorKey.currentState!.push(
    PageRouteBuilder<void>(
      pageBuilder: (context, _, _) => Scaffold(
        body: Center(child: SizedBox(width: 300, child: row)),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  return router;
}

void main() {
  group('retry on network restore (HCI 9)', () {
    test('only the way back from no network counts as a restore', () {
      final container = ProviderContainer.test();
      final signal = container.read(networkRestoreSignalProvider.notifier);
      int restores() => container.read(networkRestoreSignalProvider);

      signal.observe('wifi');
      signal.observe('mobile');
      expect(restores(), 0, reason: 'switching live networks');
      expect(container.read(networkIsOfflineProvider), isFalse);
      signal.observe(offlineNetworkIdentity);
      expect(container.read(networkIsOfflineProvider), isTrue);
      signal.observe('vpn+wifi');
      expect(container.read(networkIsOfflineProvider), isFalse);
      expect(restores(), 1);
      signal.observe('wifi');
      expect(restores(), 1);
    });

    Future<ProviderContainer> pumpError(
      WidgetTester tester,
      Widget state,
    ) async {
      final container = ProviderContainer.test();
      await tester.pumpWidget(
        localizedApp(
          container: container,
          locale: null,
          theme: replicaTheme(Brightness.light),
          body: state,
        ),
      );
      return container;
    }

    void restore(ProviderContainer container) {
      container.read(networkRestoreSignalProvider.notifier)
        ..observe(offlineNetworkIdentity)
        ..observe('wifi');
    }

    FeedError feedError(Object error, [VoidCallback? onRetry]) => FeedError(
      title: 'Failed',
      error: error,
      onRetry: onRetry ?? () {},
      retryLabel: 'Retry',
    );

    testWidgets('a connection failure retries once per restore', (
      tester,
    ) async {
      var retries = 0;
      final container = await pumpError(
        tester,
        feedError(const ApiNetworkError('socket closed'), () => retries++),
      );
      restore(container);
      await tester.pump();
      expect(retries, 1);
      container.read(networkRestoreSignalProvider.notifier).observe('mobile');
      await tester.pump();
      expect(retries, 1, reason: 'a network switch is not a restore');
      restore(container);
      await tester.pump();
      expect(retries, 2);
    });

    testWidgets('a failed page further down retries too', (tester) async {
      var retries = 0;
      final container = await pumpError(
        tester,
        FeedTail(
          feed: const PagedFeedState(
            initialPhase: FeedPhase.idle,
            loadMorePhase: FeedPhase.error,
            loadMoreError: ApiTimeout(),
          ),
          onRetry: () => retries++,
          retryLabel: 'Retry',
        ),
      );
      restore(container);
      await tester.pump();
      expect(retries, 1);
    });

    testWidgets('a failure the network does not explain stays put', (
      tester,
    ) async {
      var retries = 0;
      final container = await pumpError(
        tester,
        feedError(const ApiHttpError(404), () => retries++),
      );
      restore(container);
      await tester.pump();
      expect(retries, 0);
    });

    testWidgets(
      'FeedError exposes category-scoped settings action with GoRouter and LoginWebViewErrorCard offers browser fallback',
      (tester) async {
        // Without GoRouter, network errors omit secondary action safely.
        await pumpError(
          tester,
          feedError(const ApiNetworkError('socket closed')),
        );
        expect(find.text('网络'), findsNothing);

        final visited = <String>[];
        GoRoute settingsRoute(String path, String label) => GoRoute(
          path: path,
          builder: (_, _) {
            visited.add(path);
            return Scaffold(body: Text(label));
          },
        );
        final container = ProviderContainer.test();
        Future<void> pumpErrorRoute(Object error) async {
          await tester.pumpWidget(const SizedBox.shrink());
          final router = GoRouter(
            routes: [
              GoRoute(
                path: '/',
                builder: (_, _) => Scaffold(body: feedError(error)),
              ),
              settingsRoute('/settings/network', 'net-settings'),
              settingsRoute('/settings/account', 'acct-settings'),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            localizedRouterApp(router, container: container),
          );
          await tester.pumpAndSettle();
        }

        await pumpErrorRoute(const ApiTimeout());
        await tester.tapText('网络');
        expect(visited, ['/settings/network']);

        await pumpErrorRoute(const ApiUnauthorized());
        await tester.tapText('账号');
        expect(visited, ['/settings/network', '/settings/account']);

        await pumpErrorRoute(const ApiHttpError(404));
        expect(find.text('网络'), findsNothing);
        expect(find.text('账号'), findsNothing);

        // FeedTail exposes the same contextual settings shortcut & liveRegion.
        await tester.pumpWidget(const SizedBox.shrink());
        final tailRouter = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => Scaffold(
                body: FeedTail(
                  feed: const PagedFeedState(
                    initialPhase: FeedPhase.idle,
                    loadMorePhase: FeedPhase.error,
                    loadMoreError: ApiTimeout(),
                  ),
                  errorTitle: 'Load failed',
                  onRetry: () {},
                  retryLabel: 'Retry',
                ),
              ),
            ),
            settingsRoute('/settings/network', 'net-settings'),
          ],
        );
        addTearDown(tailRouter.dispose);
        await tester.pumpWidget(
          localizedRouterApp(tailRouter, container: container),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widgetList<Semantics>(find.byType(Semantics))
              .any((s) => s.properties.liveRegion == true),
          isTrue,
        );
        visited.clear();
        await tester.tapText('网络');
        expect(visited, ['/settings/network']);

        // FeedLoading surfaces slow-load hint + Network Settings after delay.
        await tester.pumpWidget(const SizedBox.shrink());
        final loadRouter = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: FeedLoading()),
            ),
            settingsRoute('/settings/network', 'net-settings'),
          ],
        );
        addTearDown(loadRouter.dispose);
        await tester.pumpWidget(
          localizedRouterApp(loadRouter, container: container),
        );
        await tester.pump();
        expect(find.text('加载较慢，可检查网络设置'), findsNothing);
        await tester.pump(FeedLoading.slowHintDelay);
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('加载较慢，可检查网络设置'), findsOneWidget);
        visited.clear();
        await tester.tap(find.text('网络'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(visited, ['/settings/network']);

        // LoginWebViewErrorCard shows external browser fallback on recoverable errors.
        var openedBrowser = false;
        await tester.pumpWidget(
          localizedApp(
            body: LoginWebViewErrorCard(
              message: 'Load failed',
              fatal: false,
              signup: false,
              onReload: () {},
              onRestart: () {},
              onDismiss: () {},
              onOpenInBrowser: () => openedBrowser = true,
            ),
          ),
        );
        await tester.tap(find.text('在浏览器打开'));
        expect(openedBrowser, isTrue);
      },
    );
  });

  testWidgets('a section retries twice on its own, then waits for the user', (
    tester,
  ) async {
    var retries = 0;
    Future<void> show({required bool failed, Object? error}) =>
        tester.pumpWidget(
          AutoRetry(
            failed: failed,
            error: error,
            onRetry: () => retries++,
            child: const SizedBox(),
          ),
        );
    const rateLimited = ApiRateLimited(Duration(seconds: 5));
    final [first, second] = AutoRetry.delays;

    await show(failed: true, error: const ApiTimeout());
    await tester.pump(first);
    expect(retries, 1);
    await show(failed: false);
    // A rate limit waits at least as long as the server asked.
    await show(failed: true, error: rateLimited);
    await tester.pump(second);
    expect(retries, 1);
    await tester.pump(rateLimited.retryAfter! - second);
    expect(retries, 2);
    await show(failed: false);
    await show(failed: true, error: const ApiTimeout());
    await tester.pump(const Duration(minutes: 1));
    expect(retries, 2);
  });

  testWidgets('a paused feed tail offers continue, which pages on', (
    tester,
  ) async {
    var continued = 0;
    await tester.pumpWidget(
      localizedApp(
        locale: const Locale('en'),
        theme: replicaTheme(Brightness.light),
        body: FeedTail(
          feed: const PagedFeedState(
            initialPhase: FeedPhase.idle,
            loadMorePaused: true,
          ),
          onRetry: () => continued++,
          retryLabel: 'Retry',
        ),
      ),
    );
    final button = find.byKey(const Key('feed-continue-loading'));
    expect(button, findsOneWidget);
    expect(find.text('Continue loading'), findsOneWidget);
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    await tester.tap(button);
    expect(continued, 1);
  });

  testWidgets(
    'AppTopBar keeps disabled ParfaitButton quiet and iconCircle foreground alpha >= 0.45',
    (tester) async {
      setViewSize(tester, const Size(390, 800));
      for (final brightness in Brightness.values) {
        final theme = replicaTheme(brightness);
        final parfait = theme.extension<ParfaitThemeExtension>()!.data;
        await tester.pumpWidget(
          localizedApp(
            theme: theme,
            home: ParfaitScaffold(
              appBar: AppTopBar(
                title: const Text('History'),
                actions: [
                  const ParfaitButton.quiet(
                    onPressed: null,
                    child: Text('Manage'),
                  ),
                  ParfaitButton.iconCircle(
                    tooltip: 'Clear',
                    onPressed: null,
                    icon: Icons.delete_outline,
                  ),
                ],
              ),
              body: const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final bar = tester.widget<ParfaitTopBar>(find.byType(ParfaitTopBar));
        expect(bar.backgroundColor, isNull);
        final barSurface = SurfaceScope.resolveSurface(
          tester.element(find.byType(ParfaitTopBar)),
          level: SurfaceLevel.page,
        );
        final scaffoldSurface = SurfaceScope.resolveSurface(
          tester.element(find.byType(ParfaitScaffold)),
          level: SurfaceLevel.page,
        );
        expect(barSurface, scaffoldSurface);
        expect(barSurface, parfait.colors.surfaces.pageGallery);
        expect(parfait.colors.surfaces.pageGallery.a, 1.0);
        final textColor = DefaultTextStyle.of(
          tester.element(find.text('Manage')),
        ).style.color!;
        final iconWidget = tester.widget<Icon>(
          find.byIcon(Icons.delete_outline),
        );
        final iconColor = iconWidget.color!;
        expect(textColor.a, greaterThanOrEqualTo(0.45), reason: '$brightness');
        expect(iconColor.a, greaterThanOrEqualTo(0.45), reason: '$brightness');
      }
    },
  );

  testWidgets('app snackbars are exposed as live regions', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: localizedApp(
          locale: null,
          builder: promptHostBuilder,
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppSnackBar(context, 'Saved'),
              child: const Text('Show'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Show'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.bySemanticsLabel('Saved'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Saved')),
      isSemantics(label: 'Saved', isLiveRegion: true),
    );
  });

  group('AuthorRow and PersonCard', () {
    testWidgets('the whole row is one 48dp target that opens the profile', (
      tester,
    ) async {
      final router = await _pumpAuthorOnRouter(
        tester,
        const AuthorRow(userId: 42, name: 'author'),
      );

      final target = find.byType(ParfaitTappable);
      expect(target, findsOneWidget);
      expect(
        tester.getSize(target).height,
        greaterThanOrEqualTo(AuthorRow.minHeight),
      );
      expect(tester.getSize(target).width, 300);
      final chevron = find.descendant(
        of: target,
        matching: find.byIcon(UiIcons.chevronRight),
      );
      expect(
        tester.getTopLeft(chevron).dx,
        moreOrLessEquals(tester.getTopRight(find.text('author')).dx),
      );

      await tester.tapAt(
        tester.getRect(target).centerRight - const Offset(8, 0),
      );
      await tester.pump();
      expect(router.state.uri.path, '/recommended/user/42');
    });

    testWidgets('a person card is one target; its trailing button is its own', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      var opened = 0;
      var followed = 0;
      await tester.pumpWidget(
        localizedApp(
          body: Center(
            child: SizedBox(
              width: 300,
              child: PersonCard(
                onTap: () => opened++,
                tapHint: 'open',
                trailing: TextButton(
                  onPressed: () => followed++,
                  child: const Text('follow'),
                ),
                child: const Text('name'),
              ),
            ),
          ),
        ),
      );

      final card = find.byType(PersonCard);
      expect(
        tester.getSize(card).height,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );
      expect(
        tester.getSemantics(
          find
              .descendant(of: card, matching: find.byType(ParfaitTappable))
              .first,
        ),
        isSemantics(
          label: 'name',
          isButton: true,
          hasTapAction: true,
          onTapHint: 'open',
        ),
      );

      await tester.tapAt(tester.getRect(card).centerLeft + const Offset(8, 0));
      await tester.tap(find.text('follow'));
      expect((opened, followed), (1, 1));
      semantics.dispose();
    });
  });

  group('M2 UI controls, scoped InheritedTheme & accessibility', () {
    testWidgets(
      'scoped dark InheritedTheme propagates to ParfaitTooltip, ParfaitDialog, ParfaitMenu & ArtworkControls',
      (tester) async {
        late BuildContext scopedCtx;
        await tester.pumpWidget(
          MotionScope(
            reduce: true,
            child: localizedApp(
              theme: replicaTheme(Brightness.light),
              home: Builder(
                builder: (rootCtx) => ParfaitThemeScope.dark(
                  context: rootCtx,
                  child: Builder(
                    builder: (innerCtx) {
                      scopedCtx = innerCtx;
                      return Column(
                        children: [
                          const ParfaitTooltip(
                            message: 'Dark tip',
                            child: Text('Anchor'),
                          ),
                          ArtworkControls(
                            glyph: const Color(0xFFFFFFFF),
                            child: ParfaitButton.iconCircle(
                              icon: UiIcons.arrowBack,
                              tooltip: 'Back',
                              onPressed: () {},
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        final darkColors = ParfaitTheme.colorsOf(scopedCtx);
        // ParfaitTooltip keeps non-zero hoverDwell under reduceMotion and
        // captures dark ParfaitTheme in its overlay bubble.
        final rawTip = tester.widget<RawTooltip>(find.byType(RawTooltip).first);
        expect(rawTip.hoverDelay, ParfaitTooltip.hoverDwell);
        tester
            .state<RawTooltipState>(find.byType(RawTooltip).first)
            .ensureTooltipVisible();
        await tester.pumpAndSettle();
        final tipSurface = tester.widget<ParfaitSurface>(
          find
              .ancestor(
                of: find.text('Dark tip'),
                matching: find.byType(ParfaitSurface),
              )
              .first,
        );
        expect(tipSurface.color, darkColors.surfaces.floating);
        RawTooltip.dismissAllToolTips();
        await tester.pumpAndSettle();

        // ArtworkControls marker drives iconCircle glyph color when omitted.
        expect(
          tester.widget<Icon>(find.byIcon(UiIcons.arrowBack)).color,
          const Color(0xFFFFFFFF),
        );

        // showAppDialog / ParfaitDialog & showParfaitMenu stay dark inside light host.
        unawaited(
          showAppDialog<void>(
            context: scopedCtx,
            builder: (_) => const ParfaitDialog(title: Text('Dark dialog')),
          ),
        );
        await tester.pumpAndSettle();
        final dlgSurface = tester.widget<ParfaitSurface>(
          find
              .descendant(
                of: find.byType(ParfaitDialog),
                matching: find.byType(ParfaitSurface),
              )
              .first,
        );
        expect(dlgSurface.color, darkColors.elevatedSurfaces.floating);
        Navigator.of(scopedCtx, rootNavigator: true).pop();
        await tester.pumpAndSettle();

        unawaited(
          showParfaitMenu<int>(
            context: scopedCtx,
            anchorRect: const Rect.fromLTWH(20, 20, 40, 40),
            items: const [ParfaitMenuItem(value: 1, label: 'Dark item')],
          ),
        );
        await tester.pumpAndSettle();
        final menuSurface = tester.widget<ParfaitSurface>(
          find
              .ancestor(
                of: find.text('Dark item'),
                matching: find.byType(ParfaitSurface),
              )
              .first,
        );
        expect(menuSurface.color, darkColors.elevatedSurfaces.floating);
        Navigator.of(scopedCtx, rootNavigator: true).pop();
        await tester.pumpAndSettle();

        // Light ParfaitDialog restores 1dp neutralHairline border.
        final lightTheme = replicaTheme(Brightness.light);
        final lightColors = lightTheme
            .extension<ParfaitThemeExtension>()!
            .data
            .colors;
        await tester.pumpWidget(
          localizedApp(
            theme: lightTheme,
            body: const ParfaitDialog(title: Text('Light dialog')),
          ),
        );
        final lightDlg = tester.widget<ParfaitSurface>(
          find
              .descendant(
                of: find.byType(ParfaitDialog),
                matching: find.byType(ParfaitSurface),
              )
              .first,
        );
        expect(lightDlg.borderSide.color, lightColors.neutralHairline);
      },
    );

    testWidgets(
      'ParfaitTappable defaults dark foreground overlays and compact ParfaitButton keeps 48dp hit target',
      (tester) async {
        final darkTheme = replicaTheme(Brightness.dark);
        final darkColors = darkTheme
            .extension<ParfaitThemeExtension>()!
            .data
            .colors;
        var compactTaps = 0;
        await tester.pumpWidget(
          localizedApp(
            theme: darkTheme,
            body: Column(
              children: [
                ParfaitTappable(
                  onTap: () {},
                  child: const SizedBox(
                    key: Key('tap-box'),
                    width: 60,
                    height: 32,
                  ),
                ),
                ParfaitButton.primary(
                  compact: true,
                  onPressed: () => compactTaps++,
                  child: const Text('Go'),
                ),
              ],
            ),
          ),
        );

        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(
          () => FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic,
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(500, 500));
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(find.byKey(const Key('tap-box'))));
        await tester.pumpAndSettle();
        final overlayBox = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(ParfaitTappable).first,
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        expect(overlayBox.position, DecorationPosition.foreground);
        expect(
          (overlayBox.decoration as ShapeDecoration).color,
          darkColors.hoverOverlay,
        );

        final compactBtn = find.byType(ParfaitButton);
        final pillSurface = find.descendant(
          of: compactBtn,
          matching: find.byType(ParfaitSurface),
        );
        expect(tester.getSize(compactBtn).height, greaterThanOrEqualTo(48));
        expect(tester.getSize(pillSurface).height, closeTo(36, 1));
        await tester.tapAt(tester.getTopLeft(compactBtn) + const Offset(12, 2));
        await tester.pump();
        expect(compactTaps, 1);
      },
    );

    testWidgets(
      'ParfaitTextField counter/semantics, ParfaitSegmented arrow nav & ParfaitSlider focus/semantics',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final ctrl = TextEditingController();
          addTearDown(ctrl.dispose);
          var segment = 'a';
          var sliderVal = 0.5;
          var sliderEnabled = true;
          late StateSetter rebuild;
          final lightTheme = replicaTheme(Brightness.light);
          final lightColors = lightTheme
              .extension<ParfaitThemeExtension>()!
              .data
              .colors;

          await tester.pumpWidget(
            localizedApp(
              theme: lightTheme,
              body: StatefulBuilder(
                builder: (_, setState) {
                  rebuild = setState;
                  return Column(
                    children: [
                      ParfaitTextField(
                        controller: ctrl,
                        labelText: 'Bio',
                        errorText: 'Too short',
                        maxLength: 20,
                      ),
                      ParfaitSegmented<String>(
                        options: const [
                          ParfaitSegmentOption(value: 'a', label: 'A'),
                          ParfaitSegmentOption(value: 'b', label: 'B'),
                          ParfaitSegmentOption(value: 'c', label: 'C'),
                        ],
                        selected: segment,
                        onSelected: (v) => setState(() => segment = v),
                      ),
                      ParfaitChip(
                        label: const Text('Tag'),
                        selected: true,
                        onDeleted: () {},
                      ),
                      ParfaitSlider(
                        value: sliderVal,
                        label: '0.50',
                        onChanged: sliderEnabled
                            ? (v) => setState(() => sliderVal = v)
                            : null,
                      ),
                    ],
                  );
                },
              ),
            ),
          );

          // ParfaitTextField: preserves counterText: '', renders outer counter & a11y.
          final tf = tester.widget<TextField>(find.byType(TextField));
          expect(tf.decoration?.counterText, '');
          expect(find.text('0 / 20'), findsOneWidget);
          await tester.enterText(find.byType(TextField), 'hello');
          await tester.pump();
          expect(find.text('5 / 20'), findsOneWidget);
          final fieldNode = tester.getSemantics(find.byType(TextField));
          expect(fieldNode.label, contains('Bio'));
          expect(fieldNode.validationResult, SemanticsValidationResult.invalid);

          // ParfaitSegmented: selected stays enabled, >= 48dp target, arrow nav works.
          final segTappables = find.descendant(
            of: find.byType(ParfaitSegmented<String>),
            matching: find.byType(ParfaitTappable),
          );
          expect(
            tester.widget<ParfaitTappable>(segTappables.first).onTap,
            isNotNull,
          );
          expect(
            tester.getSize(segTappables.first).height,
            greaterThanOrEqualTo(48),
          );
          final segData = tester
              .getSemantics(segTappables.first)
              .getSemanticsData();
          expect(segData.flagsCollection.isSelected, Tristate.isTrue);
          expect(segData.flagsCollection.isEnabled, Tristate.isTrue);
          Focus.of(tester.element(find.text('A'))).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          expect(segment, 'b');
          expect(Focus.of(tester.element(find.text('B'))).hasFocus, isTrue);

          // Delete-only ParfaitChip keeps active accentText foreground.
          expect(
            DefaultTextStyle.of(tester.element(find.text('Tag'))).style.color,
            lightColors.accentText,
          );
          expect(
            tester.widget<Icon>(find.byIcon(UiIcons.close)).color,
            lightColors.accentText,
          );

          // ParfaitSlider: focusable by default with distinct semantic values & stepping.
          final sliderNode = tester.getSemantics(find.byType(ParfaitSlider));
          expect(sliderNode.value, '0.50');
          expect(sliderNode.increasedValue, isNotEmpty);
          expect(sliderNode.decreasedValue, isNotEmpty);
          expect(sliderNode.increasedValue, isNot(sliderNode.value));
          expect(sliderNode.decreasedValue, isNot(sliderNode.value));
          expect(sliderNode.increasedValue, isNot(sliderNode.decreasedValue));
          Focus.of(
            tester.element(
              find.descendant(
                of: find.byType(ParfaitSlider),
                matching: find.byType(LayoutBuilder),
              ),
            ),
          ).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          expect(sliderVal, greaterThan(0.5));

          // Disabling an actively dragged ParfaitSlider(label: ...) hides bubble safely.
          final drag = await tester.startGesture(
            tester.getCenter(find.byType(ParfaitSlider)),
          );
          await drag.moveBy(const Offset(20, 0));
          await tester.pump();
          expect(find.text('0.50'), findsOneWidget);
          rebuild(() => sliderEnabled = false);
          await tester.pumpAndSettle();
          expect(find.text('0.50'), findsNothing);
          await drag.up();
          await tester.pumpAndSettle();
        } finally {
          semantics.dispose();
        }
      },
    );
  });
}
