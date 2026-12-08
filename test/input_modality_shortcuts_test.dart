import 'dart:async';
import 'dart:ui' show ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/layout/input_modality.dart';
import 'package:parfait/app/navigation/keyboard_back.dart';
import 'package:parfait/app/pull_to_refresh.dart';
import 'package:parfait/app/ui/controls/parfait_slider.dart';

import 'helpers/localized_app.dart';

Future<void> _sendChord(
  WidgetTester tester,
  LogicalKeyboardKey key, [
  LogicalKeyboardKey? modifier,
]) async {
  if (modifier != null) await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyDownEvent(key);
  await tester.sendKeyUpEvent(key);
  if (modifier != null) await tester.sendKeyUpEvent(modifier);
}

Future<Object?> _invokeNavCommand(String method) async {
  const codec = StandardMethodCodec();
  final completer = Completer<ByteData?>();
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'parfait/navigation_commands',
        codec.encodeMethodCall(MethodCall(method)),
        completer.complete,
      );
  final reply = await completer.future;
  return reply == null ? null : codec.decodeEnvelope(reply);
}

void main() {
  testWidgets(
    'InputModalityScope sets desktop/touch defaults and tracks pointer transitions',
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
    (tester) async {
      InputModality? seen;
      await tester.pumpWidget(
        MaterialApp(
          home: InputModalityScope(
            child: Builder(
              builder: (context) {
                seen = InputModalityScope.maybeOf(context);
                return const SizedBox.expand(child: Text('probe'));
              },
            ),
          ),
        ),
      );
      expect(
        seen,
        defaultInputModalityFor(
          Theme.of(tester.element(find.text('probe'))).platform,
        ),
      );

      await tester.tap(find.text('probe'));
      await tester.pump();
      expect(seen, InputModality.touch);

      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(const Offset(50, 50)));
      await tester.pump();
      expect(seen, InputModality.pointer);

      final unknown = TestPointer(2, PointerDeviceKind.unknown);
      await tester.sendEventToBinding(unknown.down(const Offset(50, 50)));
      await tester.sendEventToBinding(unknown.up());
      await tester.pump();
      expect(seen, InputModality.pointer);
    },
  );

  testWidgets(
    'ParfaitSlider pointer drag does not hijack viewer arrow-key focus',
    (tester) async {
      final viewerFocus = FocusNode();
      final sliderFocus = FocusNode();
      addTearDown(viewerFocus.dispose);
      addTearDown(sliderFocus.dispose);
      var arrows = 0;
      var value = 0.5;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Focus(
              focusNode: viewerFocus,
              autofocus: true,
              onKeyEvent: (_, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.arrowRight) {
                  arrows++;
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Column(
                children: [
                  ParfaitSlider(value: value, onChanged: (v) => value = v),
                  ParfaitSlider(
                    value: 0.2,
                    focusNode: sliderFocus,
                    canRequestFocus: true,
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(viewerFocus.hasFocus, isTrue);

      await tester.drag(find.byType(ParfaitSlider).first, const Offset(80, 0));
      await tester.pump();
      expect(viewerFocus.hasFocus, isTrue);

      await _sendChord(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(arrows, 1);

      sliderFocus.requestFocus();
      await tester.pump();
      expect(sliderFocus.hasFocus, isTrue);
    },
  );

  testWidgets(
    'KeyboardBack handles desktop back, search, refresh, editing guard, and focus loss',
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.macOS,
    }),
    (tester) async {
      final isMac = defaultTargetPlatform == TargetPlatform.macOS;
      final modifier = isMac
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      final backModifier = isMac
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.altLeft;
      final backKey = isMac
          ? LogicalKeyboardKey.bracketLeft
          : LogicalKeyboardKey.arrowLeft;

      var refreshes = 0;
      var anchorSearches = 0;
      final showAnchor = ValueNotifier(true);
      final controller = TextEditingController();
      addTearDown(showAnchor.dispose);
      addTearDown(controller.dispose);

      final rootNavKey = GlobalKey<NavigatorState>();
      GoRoute pageRoute(
        String path,
        String text, {
        GlobalKey<NavigatorState>? navKey,
      }) => GoRoute(
        path: path,
        parentNavigatorKey: navKey,
        builder: (_, _) => Scaffold(body: Text(text)),
      );
      late final GoRouter router;
      router = GoRouter(
        navigatorKey: rootNavKey,
        initialLocation: '/recommended',
        routes: [
          pageRoute('/login', 'login'),
          pageRoute('/search/input', 'root search'),
          GoRoute(
            path: '/recommended',
            builder: (ctx, _) => Scaffold(
              body: PullToRefresh(
                onRefresh: () async => refreshes++,
                child: ListView(
                  children: [
                    ValueListenableBuilder<bool>(
                      valueListenable: showAnchor,
                      builder: (_, visible, _) => visible
                          ? SearchShortcutAnchor(
                              onTrigger: () => anchorSearches++,
                              child: const Text('anchor'),
                            )
                          : const SizedBox.shrink(),
                    ),
                    TextButton(
                      onPressed: () =>
                          unawaited(router.push('/recommended/detail')),
                      child: const Text('go detail'),
                    ),
                    TextButton(
                      onPressed: () => unawaited(
                        showDialog<void>(
                          context: ctx,
                          builder: (_) => const AlertDialog(title: Text('dlg')),
                        ),
                      ),
                      child: const Text('open dlg'),
                    ),
                    TextField(controller: controller),
                    const SizedBox(height: 1200),
                  ],
                ),
              ),
            ),
            routes: [
              pageRoute('detail', 'detail page'),
              pageRoute('search/input', 'search route'),
              pageRoute('illust/1/viewer/0', 'viewer', navKey: rootNavKey),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);
      Future<void> chord(LogicalKeyboardKey key, [LogicalKeyboardKey? mod]) =>
          _sendChord(tester, key, mod);
      Future<void> chordAndSettle(
        LogicalKeyboardKey key, [
        LogicalKeyboardKey? mod,
      ]) async {
        await chord(key, mod);
        await tester.pumpAndSettle();
      }

      Future<void> pumpKb(Key key) async {
        await tester.pumpWidget(
          localizedRouterApp(
            router,
            builder: (_, child) =>
                KeyboardBack(key: key, router: router, child: child!),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pumpKb(const ValueKey('kb1'));

      // Back via keyboard chord, mouse side button, and Windows channel.
      for (final trigger in [
        () => chord(backKey, backModifier),
        () async {
          final mouse = TestPointer(1, PointerDeviceKind.mouse);
          await tester.sendEventToBinding(
            mouse.down(const Offset(100, 100), buttons: kBackMouseButton),
          );
          await tester.sendEventToBinding(mouse.up());
        },
        () async {
          expect(await _invokeNavCommand('forward'), isFalse);
          expect(await _invokeNavCommand('back'), isTrue);
        },
      ]) {
        await tester.tapText('go detail');
        expect(find.text('detail page'), findsOneWidget);
        await trigger();
        await tester.pumpAndSettle();
        expect(find.text('detail page'), findsNothing);
      }

      // Search & refresh shortcuts while not editing.
      await chord(LogicalKeyboardKey.keyF, modifier);
      await chord(LogicalKeyboardKey.slash);
      await tester.pump();
      expect(anchorSearches, 2);

      await chordAndSettle(LogicalKeyboardKey.f5);
      await chordAndSettle(LogicalKeyboardKey.keyR, modifier);
      expect(refreshes, 2);

      // Blocked behind modal dialog & root viewer & on /login.
      await tester.tapText('open dlg');
      await chordAndSettle(LogicalKeyboardKey.slash);
      expect(anchorSearches, 2);
      expect(find.text('search route'), findsNothing);
      expect(await _invokeNavCommand('back'), isTrue);
      await tester.pumpAndSettle();

      // While editing TextField: `/` does not search, Escape unfocuses only.
      EditableText? focusedEditor() =>
          primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>();
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await chord(LogicalKeyboardKey.slash);
      await chord(backKey, backModifier);
      await tester.pump();
      expect(anchorSearches, 2);
      expect(focusedEditor(), isNotNull);
      await chord(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(focusedEditor(), isNull);

      // Root viewer & auth /login block search; replacing KeyboardBack keeps channel alive.
      unawaited(router.push('/recommended/illust/1/viewer/0'));
      await tester.pumpAndSettle();
      await chordAndSettle(LogicalKeyboardKey.keyF, modifier);
      expect(anchorSearches, 2);
      expect(find.text('search route'), findsNothing);
      await pumpKb(const ValueKey('kb2'));
      expect(await _invokeNavCommand('back'), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('viewer'), findsNothing);

      // Anchor absent falls back to pushing /recommended/search/input.
      showAnchor.value = false;
      await tester.pump();
      await chordAndSettle(LogicalKeyboardKey.keyF, modifier);
      expect(find.text('search route'), findsOneWidget);

      router.go('/login');
      await tester.pumpAndSettle();
      await chord(LogicalKeyboardKey.keyF, modifier);
      await chordAndSettle(LogicalKeyboardKey.slash);
      expect(find.text('login'), findsOneWidget);
      expect(find.text('root search'), findsNothing);

      // Focus gain keeps held modifiers; focus loss releases them.
      bool backModPressed() => isMac
          ? HardwareKeyboard.instance.isMetaPressed
          : HardwareKeyboard.instance.isAltPressed;
      void setViewFocus(ViewFocusState state) =>
          WidgetsBinding.instance.handleViewFocusChanged(
            ViewFocusEvent(
              viewId: 0,
              state: state,
              direction: ViewFocusDirection.undefined,
            ),
          );
      await tester.sendKeyDownEvent(backModifier);
      setViewFocus(ViewFocusState.focused);
      expect(backModPressed(), isTrue);
      setViewFocus(ViewFocusState.unfocused);
      expect(backModPressed(), isFalse);
    },
  );

  testWidgets(
    'mouse side button held past 120ms suppresses duplicate channel back while held and on release',
    (tester) async {
      var backCalls = 0;
      final router = GoRouter(
        initialLocation: '/ranking',
        routes: [
          GoRoute(
            path: '/ranking',
            builder: (_, _) => PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) backCalls += 1;
              },
              child: const Scaffold(body: Text('ranking')),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        localizedRouterApp(
          router,
          builder: (_, child) => KeyboardBack(router: router, child: child!),
        ),
      );
      await tester.pumpAndSettle();

      final mouse = TestPointer(9, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.down(const Offset(100, 100), buttons: kBackMouseButton),
      );
      await tester.pumpAndSettle();
      expect(backCalls, 1);

      // Hold >120ms: channel back while still held and right after release are
      // both suppressed; a subsequent keyboard channel back still fires.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 160)),
      );
      expect(await _invokeNavCommand('back'), isTrue);
      await tester.pump();
      expect(backCalls, 1);

      await tester.sendEventToBinding(mouse.up());
      expect(await _invokeNavCommand('back'), isTrue);
      await tester.pump();
      expect(backCalls, 1);

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 160)),
      );
      await _invokeNavCommand('back');
      await tester.pump();
      expect(backCalls, 2);
    },
  );
}
