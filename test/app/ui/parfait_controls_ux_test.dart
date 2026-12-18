import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/motion/press_scale.dart';
import 'package:parfait/app/ui/ui.dart';

import '../../helpers/localized_app.dart';
import '../../helpers/view_size.dart';

Widget _enApp(Widget body, {bool reduceMotion = false}) => localizedApp(
  locale: const Locale('en'),
  body: MotionScope(reduce: reduceMotion, child: body),
);

void main() {
  testWidgets(
    'ParfaitButton preserves size while loading, blocks re-entry, enforces 48x48 hit target, and keeps single iconCircle semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        var taps = 0;
        var iconTaps = 0;
        var loading = false;
        late StateSetter rebuild;
        await tester.pumpWidget(
          _enApp(
            StatefulBuilder(
              builder: (_, setState) {
                rebuild = setState;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ParfaitButton.primary(
                      key: const Key('primary-btn'),
                      loading: loading,
                      onPressed: () => taps++,
                      child: const Text('Save'),
                    ),
                    ParfaitButton.quiet(
                      key: const Key('short-btn'),
                      compact: true,
                      onPressed: () {},
                      child: const Text('Go'),
                    ),
                    ParfaitButton.iconCircle(
                      key: const Key('icon-btn'),
                      icon: UiIcons.close,
                      tooltip: 'Clear',
                      loading: loading,
                      onPressed: () => iconTaps++,
                    ),
                  ],
                );
              },
            ),
          ),
        );

        final primary = find.byKey(const Key('primary-btn'));
        final idleSize = tester.getSize(primary);
        final shortBtn = find.byKey(const Key('short-btn'));
        expect(tester.getSize(shortBtn).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(shortBtn).height, greaterThanOrEqualTo(48));

        final iconBtn = find.byKey(const Key('icon-btn'));
        expect(find.byTooltip('Clear'), findsOneWidget);
        final iconNode = tester.getSemantics(iconBtn);
        expect(iconNode.tooltip, 'Clear');
        expect(iconNode.label, isEmpty);

        final primaryTap = find.descendant(
          of: primary,
          matching: find.byType(ParfaitTappable),
        );
        final iconTap = find.descendant(
          of: iconBtn,
          matching: find.byType(ParfaitTappable),
        );
        FocusNode focusOf(Finder tappable) => Focus.of(
          tester.element(
            find.descendant(
              of: tappable,
              matching: find.byType(GestureDetector),
            ),
          ),
        );
        final primaryState = tester.state(primaryTap);
        final primaryFocus = focusOf(primaryTap);
        final iconState = tester.state(iconTap);
        final iconFocus = focusOf(iconTap);

        rebuild(() => loading = true);
        await tester.pump();
        await tester.pump();
        expect(tester.getSize(primary), idleSize);
        expect(find.byType(ParfaitSpinner), findsNWidgets(2));
        expect(tester.state(primaryTap), same(primaryState));
        expect(focusOf(primaryTap), same(primaryFocus));
        expect(tester.state(iconTap), same(iconState));
        expect(focusOf(iconTap), same(iconFocus));
        expect(
          tester.getSemantics(primaryTap),
          matchesSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            isLiveRegion: true,
            label: 'Save',
            value: 'Loading',
          ),
        );

        await tester.tap(primary, warnIfMissed: false);
        await tester.tap(iconBtn, warnIfMissed: false);
        await tester.pump();
        expect(taps, 0);
        expect(iconTaps, 0);

        rebuild(() => loading = false);
        await tester.pump();
        expect(tester.state(primaryTap), same(primaryState));
        expect(focusOf(primaryTap), same(primaryFocus));
        expect(tester.state(iconTap), same(iconState));
        expect(focusOf(iconTap), same(iconFocus));
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'ParfaitTextField syncs programmatic controller edits to FormField and focusFirstFormError scrolls, focuses, and announces',
    (tester) async {
      final formKey = GlobalKey<FormState>();
      final ctrl = TextEditingController();
      final focus = FocusNode();
      final targetKey = GlobalKey();
      final scroll = ScrollController();
      addTearDown(ctrl.dispose);
      addTearDown(focus.dispose);
      addTearDown(scroll.dispose);

      final announcements = <Object?>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, (
            msg,
          ) async {
            announcements.add(msg);
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockDecodedMessageHandler<Object?>(
              SystemChannels.accessibility,
              null,
            ),
      );

      late BuildContext formCtx;
      await tester.pumpWidget(
        _enApp(
          reduceMotion: true,
          Form(
            key: formKey,
            child: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  Builder(
                    builder: (c) {
                      formCtx = c;
                      return const SizedBox(height: 900);
                    },
                  ),
                  ParfaitTextField(
                    key: targetKey,
                    controller: ctrl,
                    focusNode: focus,
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Required field'
                        : null,
                  ),
                  const SizedBox(height: 400),
                ],
              ),
            ),
          ),
        ),
      );

      // Programmatic controller mutation must sync FormFieldState directly.
      FormFieldState<String> fieldState() =>
          tester.state<FormFieldState<String>>(find.byType(FormField<String>));
      expect(fieldState().value, '');
      expect(formKey.currentState!.validate(), isFalse);
      ctrl.text = 'updated';
      await tester.pump();
      expect(fieldState().value, 'updated');
      expect(formKey.currentState!.validate(), isTrue);
      ctrl.clear();
      await tester.pump();
      expect(fieldState().value, '');
      expect(formKey.currentState!.validate(), isFalse);

      // Removing external controller syncs FormFieldState back to initialValue.
      ctrl.text = 'external';
      await tester.pump();
      expect(fieldState().value, 'external');
      await tester.pumpWidget(
        _enApp(
          reduceMotion: true,
          Form(
            key: formKey,
            child: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  Builder(
                    builder: (c) {
                      formCtx = c;
                      return const SizedBox(height: 900);
                    },
                  ),
                  ParfaitTextField(
                    key: targetKey,
                    initialValue: '',
                    focusNode: focus,
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Required field'
                        : null,
                  ),
                  const SizedBox(height: 400),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(fieldState().value, '');
      expect(formKey.currentState!.validate(), isFalse);

      // focusFirstFormError scrolls off-screen invalid field into view, focuses, announces.
      expect(scroll.offset, 0);
      final found = focusFirstFormError(formCtx, [
        (key: null, focusNode: null, error: null),
        (key: targetKey, focusNode: focus, error: 'Required field'),
      ]);
      expect(found, isTrue);
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(0));
      expect(focus.hasFocus, isTrue);
      expect(
        announcements.any((m) => m.toString().contains('Required field')),
        isTrue,
      );
    },
  );

  testWidgets(
    'ParfaitSwitch keeps 48dp hit target & desktop hover tint; ParfaitChip delete has 48dp hit & single tooltip; ParfaitSpinner defaults semantics; ParfaitBackButton avoids double-announce',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _enApp(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ParfaitSwitch(value: false, onChanged: (_) {}),
                ParfaitChip(
                  label: const Text('Tag'),
                  onDeleted: () {},
                  deleteTooltip: 'Remove tag',
                ),
                const ParfaitSpinner(key: Key('spin-default')),
                const ParfaitSpinner(
                  key: Key('spin-excluded'),
                  excludeFromSemantics: true,
                ),
                const ParfaitBackButton(key: Key('back-flat')),
                const ParfaitBackButton(key: Key('back-float'), floating: true),
              ],
            ),
          ),
        );

        // ParfaitSwitch: 50x48 hit target, 50x30 visual track, mouse hover tints track.
        final sw = find.byType(ParfaitSwitch);
        expect(tester.getSize(sw).height, greaterThanOrEqualTo(48));
        final trackFinder = find
            .descendant(of: sw, matching: find.byType(DecoratedBox))
            .first;
        expect(tester.getSize(trackFinder), const Size(50, 30));
        Color trackColor() =>
            (tester.widget<DecoratedBox>(trackFinder).decoration
                    as ShapeDecoration)
                .color!;
        final restColor = trackColor();
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(500, 500));
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(sw));
        await tester.pump();
        expect(trackColor(), isNot(restColor));
        await mouse.moveTo(const Offset(500, 500));
        await tester.pump();
        expect(trackColor(), restColor);

        // ParfaitChip delete button: 48x48 hit target & single semantic source.
        final chipDel = find.byTooltip('Remove tag');
        expect(chipDel, findsOneWidget);
        final delTappable = find
            .ancestor(of: chipDel, matching: find.byType(ParfaitTappable))
            .first;
        expect(tester.getSize(delTappable).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(delTappable).height, greaterThanOrEqualTo(48));
        final delNode = tester.getSemantics(delTappable);
        expect(delNode.tooltip, 'Remove tag');
        expect(delNode.label, isEmpty);

        // ParfaitSpinner default vs excluded semantics.
        expect(
          tester.getSemantics(find.byKey(const Key('spin-default'))).label,
          'Loading',
        );
        expect(
          tester.getSemantics(find.byKey(const Key('spin-excluded'))).label,
          isEmpty,
        );

        // ParfaitBackButton: single announcement on both flat and floating modes.
        for (final key in const [Key('back-flat'), Key('back-float')]) {
          final node = tester.getSemantics(find.byKey(key));
          expect(node.tooltip, 'Back');
          expect(node.label, isEmpty);
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'ParfaitInlineBanner stacks actions on 320dp/1.3x and exposes liveRegion for error/warning',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        Widget banner(double width, double scale, PromptKind kind) =>
            MediaQuery(
              data: MediaQueryData(
                size: Size(width, 600),
                textScaler: TextScaler.linear(scale),
              ),
              child: _enApp(
                SizedBox(
                  width: width,
                  child: ParfaitInlineBanner(
                    kind: kind,
                    content: const Text('Connection failed while loading.'),
                    actions: [
                      ParfaitButton.quiet(
                        compact: true,
                        onPressed: () {},
                        child: const Text('Retry'),
                      ),
                      ParfaitButton.quiet(
                        compact: true,
                        onPressed: () {},
                        child: const Text('Settings'),
                      ),
                    ],
                  ),
                ),
              ),
            );

        await tester.pumpWidget(banner(320, 1.3, PromptKind.error));
        expect(tester.takeException(), isNull);
        final msgRect = tester.getRect(
          find.text('Connection failed while loading.'),
        );
        final retryRect = tester.getRect(find.text('Retry'));
        expect(retryRect.top, greaterThanOrEqualTo(msgRect.bottom));
        expect(
          tester
              .getSemantics(find.byType(ParfaitInlineBanner))
              .flagsCollection
              .isLiveRegion,
          isTrue,
        );

        await tester.pumpWidget(banner(320, 1.3, PromptKind.warning));
        expect(
          tester
              .getSemantics(find.byType(ParfaitInlineBanner))
              .flagsCollection
              .isLiveRegion,
          isTrue,
        );

        await tester.pumpWidget(banner(600, 1.0, PromptKind.info));
        expect(
          tester
              .getSemantics(find.byType(ParfaitInlineBanner))
              .flagsCollection
              .isLiveRegion,
          isFalse,
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'ParfaitSheet drag handle has 48dp target with tap/Enter detent toggle and PressScale degrades to opacity under reduced motion',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        setViewSize(tester, const Size(390, 844));
        await tester.pumpWidget(
          _enApp(
            reduceMotion: true,
            Column(
              children: [
                const PressScale(
                  child: SizedBox(
                    width: 120,
                    height: 48,
                    child: Text('PressCard'),
                  ),
                ),
                Builder(
                  builder: (context) => ParfaitButton.primary(
                    onPressed: () => showAppBottomSheet<void>(
                      context: context,
                      showDragHandle: true,
                      builder: (_) =>
                          const SizedBox(height: 600, child: Text('SheetBody')),
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ],
            ),
          ),
        );

        // PressScale under reduced motion: no 0.97 scale snap, calm opacity feedback.
        final g = await tester.startGesture(
          tester.getCenter(find.byType(PressScale)),
        );
        await tester.pump();
        final scale = tester.widget<ScaleTransition>(
          find.descendant(
            of: find.byType(PressScale),
            matching: find.byType(ScaleTransition),
          ),
        );
        final opacity = tester.widget<Opacity>(
          find.descendant(
            of: find.byType(PressScale),
            matching: find.byType(Opacity),
          ),
        );
        expect(scale.scale.value, 1.0);
        expect(opacity.opacity, lessThan(1.0));
        await g.up();
        await tester.pump();
        expect(
          tester
              .widget<Opacity>(
                find.descendant(
                  of: find.byType(PressScale),
                  matching: find.byType(Opacity),
                ),
              )
              .opacity,
          1.0,
        );

        // ParfaitSheet accessible 48dp drag handle toggles detents via tap & Enter.
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        final expandHandle = find.bySemanticsLabel('Expand');
        expect(expandHandle, findsOneWidget);
        expect(tester.getSize(expandHandle).height, greaterThanOrEqualTo(48));
        final sheet = tester.state<ParfaitSheetState>(
          find.byType(ParfaitSheet),
        );
        expect(sheet.expandProgress, 0.0);

        await tester.tap(expandHandle);
        await tester.pumpAndSettle();
        expect(sheet.expandProgress, 1.0);
        final collapseHandle = find.bySemanticsLabel('Collapse');
        expect(collapseHandle, findsOneWidget);

        Focus.of(tester.element(collapseHandle)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(sheet.expandProgress, 0.0);

        // Dismissing blocks programmatic or handle re-expand while popping.
        await tester.fling(expandHandle, const Offset(0, 320), 1200);
        sheet.setExpanded(true);
        expect(sheet.expandProgress, 0.0);
        await tester.pumpAndSettle();
        expect(find.byType(ParfaitSheet), findsNothing);
      } finally {
        semantics.dispose();
      }
    },
  );
}
