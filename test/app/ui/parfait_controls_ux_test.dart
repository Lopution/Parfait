import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart'
    show OpacityLayer, RenderProxyBox, ShaderMaskLayer;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/motion/hero_chrome.dart'
    show DirectSliverFadeTransition;
import 'package:parfait/app/motion/liftable_chrome.dart'
    show LiftedFloatingGlass, RenderLiftedFloatingGlass;
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/motion/press_scale.dart';
import 'package:parfait/app/motion/removal.dart';
import 'package:parfait/app/navigation/frozen_while_hidden.dart';
import 'package:parfait/app/navigation/func_page.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/expandable_text.dart';
import 'package:parfait/app/widgets/settings/settings_group.dart';
import 'package:parfait/core/settings/theme_appearance_settings.dart';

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
        final opacity = tester.widget<DirectOpacity>(
          find.descendant(
            of: find.byType(PressScale),
            matching: find.byType(DirectOpacity),
          ),
        );
        expect(scale.scale.value, 1.0);
        expect(opacity.opacity, lessThan(1.0));
        await g.up();
        await tester.pump();
        expect(
          tester
              .widget<DirectOpacity>(
                find.descendant(
                  of: find.byType(PressScale),
                  matching: find.byType(DirectOpacity),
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

  testWidgets(
    'SettingsGroup propagates ParfaitRow corner radii and ParfaitRow applies optical trailing icon inset',
    (tester) async {
      await tester.pumpWidget(
        _enApp(
          SingleChildScrollView(
            child: Column(
              children: [
                SettingsGroup(
                  key: const Key('solo-group'),
                  children: [
                    ParfaitRow(
                      key: const Key('solo-row'),
                      title: const Text('Solo'),
                      trailing: const Icon(UiIcons.chevronRight),
                      onTap: () {},
                    ),
                  ],
                ),
                SettingsGroup(
                  key: const Key('multi-group'),
                  children: [
                    ParfaitRow(
                      key: const Key('first-row'),
                      title: const Text('First'),
                      trailing: const Icon(UiIcons.chevronRight),
                      onTap: () {},
                    ),
                    ParfaitRow(
                      key: const Key('mid-row'),
                      title: const Text('Middle'),
                      trailing: const Text('Value'),
                      onTap: () {},
                    ),
                    ParfaitRow(
                      key: const Key('last-row'),
                      title: const Text('Last'),
                      onTap: () {},
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );

      BorderRadiusGeometry radiusOf(Key rowKey) => tester
          .widget<ParfaitTappable>(
            find.descendant(
              of: find.byKey(rowKey),
              matching: find.byType(ParfaitTappable),
            ),
          )
          .borderRadius;

      expect(radiusOf(const Key('solo-row')), ParfaitShape.group);
      expect(
        radiusOf(const Key('first-row')),
        BorderRadius.vertical(top: ParfaitShape.group.topLeft),
      );
      expect(radiusOf(const Key('mid-row')), BorderRadius.zero);
      expect(
        radiusOf(const Key('last-row')),
        BorderRadius.vertical(bottom: ParfaitShape.group.bottomLeft),
      );

      EdgeInsetsGeometry paddingOf(Key rowKey) => tester
          .widget<Padding>(
            find
                .descendant(
                  of: find.byKey(rowKey),
                  matching: find.byType(Padding),
                )
                .first,
          )
          .padding;

      expect(
        paddingOf(const Key('first-row')).resolve(TextDirection.ltr).right,
        ParfaitSpacing.md + ParfaitSpacing.xxs,
      );
      expect(
        paddingOf(const Key('mid-row')).resolve(TextDirection.ltr).right,
        ParfaitSpacing.lg,
      );
    },
  );

  testWidgets(
    'ParfaitTappable delays touch highlight inside ListView while mouse highlights immediately',
    (tester) async {
      await tester.pumpWidget(
        _enApp(
          ListView(
            children: [
              ParfaitTappable(
                key: const Key('scroll-item'),
                onTap: () {},
                child: const SizedBox(height: 56, child: Text('Item')),
              ),
              const SizedBox(height: 1200),
            ],
          ),
        ),
      );

      final item = find.byKey(const Key('scroll-item'));
      bool hasOverlay() {
        final box = tester.widget<DecoratedBox>(
          find.descendant(of: item, matching: find.byType(DecoratedBox)).first,
        );
        return box.decoration is ShapeDecoration &&
            ((box.decoration as ShapeDecoration).color?.a ?? 0) > 0;
      }

      // Touch canceled within 50ms: zero accidental press flash.
      final touch = await tester.startGesture(tester.getCenter(item));
      await tester.pump(const Duration(milliseconds: 50));
      expect(hasOverlay(), isFalse);
      await touch.cancel();
      await tester.pump();
      expect(hasOverlay(), isFalse);

      // Touch held past 120ms: press highlight appears.
      final hold = await tester.startGesture(tester.getCenter(item));
      await tester.pump(const Duration(milliseconds: 130));
      await tester.pump();
      expect(hasOverlay(), isTrue);
      await hold.up();
      await tester.pumpAndSettle();
      expect(hasOverlay(), isFalse);

      // Mouse click highlights immediately with zero delay.
      final mouse = await tester.startGesture(
        tester.getCenter(item),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(hasOverlay(), isTrue);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(hasOverlay(), isFalse);
    },
  );

  testWidgets(
    'ParfaitSegmented drags thumb live across slots and commits on release',
    (tester) async {
      var selected = 'a';
      final commits = <String>[];
      await tester.pumpWidget(
        _enApp(
          SizedBox(
            width: 300,
            child: StatefulBuilder(
              builder: (_, setState) => ParfaitSegmented<String>(
                options: const [
                  ParfaitSegmentOption(value: 'a', label: 'A'),
                  ParfaitSegmentOption(value: 'b', label: 'B'),
                  ParfaitSegmentOption(value: 'c', label: 'C'),
                ],
                selected: selected,
                onSelected: (v) {
                  commits.add(v);
                  setState(() => selected = v);
                },
              ),
            ),
          ),
        ),
      );

      final thumbAlign = find.descendant(
        of: find.byType(ParfaitSegmented<String>),
        matching: find.byType(AnimatedAlign),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('A')),
      );
      // Drag across touch slop into middle slot 'B'.
      await gesture.moveBy(const Offset(100, 0));
      await tester.pump();
      expect(commits, isEmpty);
      final midAlign = tester.widget<AnimatedAlign>(thumbAlign);
      expect(midAlign.duration, Duration.zero);
      expect((midAlign.alignment as Alignment).x, closeTo(0.0, 0.1));
      expect(
        tester.widget<Text>(find.text('B')).style?.fontWeight,
        FontWeight.w600,
      );

      // Continue to 'C' and release to commit.
      await gesture.moveTo(tester.getCenter(find.text('C')));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(commits, ['c']);
      expect(selected, 'c');
      expect(
        tester.widget<AnimatedAlign>(thumbAlign).duration,
        isNot(Duration.zero),
      );
      await tester.pumpAndSettle();
      expect(
        (tester.widget<AnimatedAlign>(thumbAlign).alignment as Alignment).x,
        closeTo(1.0, 0.01),
      );
    },
  );

  testWidgets(
    'DirectOpacity, DirectFadeTransition, and resting PressScale emit zero OpacityLayer at rest',
    (tester) async {
      Iterable<int?> opacityAlphas() =>
          tester.layers.whereType<OpacityLayer>().map((l) => l.alpha);

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DirectOpacity(opacity: 1.0, child: Text('full')),
        ),
      );
      expect(opacityAlphas(), isEmpty);

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DirectOpacity(opacity: 0.5, child: Text('half')),
        ),
      );
      expect(opacityAlphas(), [128]);

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DirectOpacity(opacity: 0.0, child: Text('hidden')),
        ),
      );
      expect(opacityAlphas(), isEmpty);
      expect(
        tester
            .renderObject(find.byType(DirectOpacity))
            .paintsChild(tester.renderObject(find.text('hidden'))),
        isFalse,
      );

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DirectFadeTransition(
            opacity: AlwaysStoppedAnimation<double>(1.0),
            child: Text('settled'),
          ),
        ),
      );
      expect(opacityAlphas(), isEmpty);

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DirectFadeTransition(
            opacity: AlwaysStoppedAnimation<double>(0.5),
            child: Text('mid'),
          ),
        ),
      );
      expect(opacityAlphas(), [128]);

      final removals = RemovalController();
      addTearDown(removals.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RemovalScope(
            controller: removals,
            child: const Column(
              children: [
                Removable(id: 'a', child: Text('a')),
                Removable(id: 'b', style: RemovalStyle.tile, child: Text('b')),
              ],
            ),
          ),
        ),
      );
      expect(opacityAlphas(), isEmpty);

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: MotionScope(
            reduce: false,
            child: PressScale(child: SizedBox(width: 80, height: 40)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(opacityAlphas(), isEmpty);

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DirectAnimatedOpacity(
            opacity: 0.0,
            duration: Duration(milliseconds: 200),
            child: Text('implicit'),
          ),
        ),
      );
      expect(opacityAlphas(), isEmpty);
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DirectAnimatedOpacity(
            opacity: 1.0,
            duration: Duration(milliseconds: 200),
            child: Text('implicit'),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacityAlphas(), isNotEmpty);
      await tester.pumpAndSettle();
      expect(opacityAlphas(), isEmpty);

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DirectAnimatedOpacity(
            opacity: 0.0,
            duration: Duration.zero,
            child: Text('implicit'),
          ),
        ),
      );
      expect(opacityAlphas(), isEmpty);
      expect(
        tester
            .renderObject(find.byType(DirectFadeTransition))
            .paintsChild(tester.renderObject(find.text('implicit'))),
        isFalse,
      );

      for (final (value, expected) in [
        (1.0, <int>[]),
        (0.5, [128]),
        (0.0, <int>[]),
      ]) {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: CustomScrollView(
              slivers: [
                DirectSliverFadeTransition(
                  opacity: AlwaysStoppedAnimation<double>(value),
                  sliver: const SliverToBoxAdapter(child: Text('sliver')),
                ),
              ],
            ),
          ),
        );
        expect(opacityAlphas(), expected);
      }
    },
  );

  testWidgets(
    'ExpandableText collapses with zero ShaderMaskLayer and expands on tap',
    (tester) async {
      final longCaption = List.filled(
        4,
        'Long multilingual caption text',
      ).join(' ');
      await tester.pumpWidget(
        _enApp(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 240,
              child: ExpandableText(TextSpan(text: longCaption), maxLines: 2),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ShaderMask), findsNothing);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
      expect(find.text('Show more'), findsOneWidget);

      await tester.tap(find.byType(ExpandableText));
      await tester.pumpAndSettle();
      expect(find.text('Show less'), findsOneWidget);
    },
  );

  testWidgets(
    'ParfaitTopBar and ParfaitScaffold skip push/pop frame-0 rebuilds while keeping back button and largeTitle heights exact',
    (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      late BuildContext navHostCtx;
      await tester.pumpWidget(
        localizedApp(
          home: Builder(
            builder: (context) {
              navHostCtx = context;
              return Navigator(
                key: navKey,
                pages: const [
                  FuncPage<void>(
                    key: ValueKey('root'),
                    child: ParfaitScaffold(
                      key: ValueKey('root-scaffold'),
                      appBar: ParfaitTopBar(
                        key: ValueKey('root-topbar'),
                        largeTitle: true,
                        title: Text('Root'),
                      ),
                      body: SizedBox.expand(),
                    ),
                  ),
                ],
                onDidRemovePage: (_) {},
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ParfaitBackButton), findsNothing);
      expect(
        tester.getSize(find.byKey(const ValueKey('root-topbar'))).height,
        56.0,
      );

      final pushRebuilt = <Key?>[];
      final prevPush = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (e, once) {
        if (e.widget is ParfaitScaffold || e.widget is ParfaitTopBar) {
          pushRebuilt.add(e.widget.key);
        }
        prevPush?.call(e, once);
      };
      try {
        unawaited(
          navKey.currentState!.push<void>(
            FuncPage<void>(
              transitionDuration: const Duration(milliseconds: 200),
              child: const ParfaitScaffold(
                key: ValueKey('detail-scaffold'),
                appBar: ParfaitTopBar(
                  key: ValueKey('detail-topbar'),
                  largeTitle: true,
                  title: Text('Detail'),
                ),
                body: SizedBox.expand(),
              ),
            ).createRoute(navHostCtx),
          ),
        );
        await tester.pump();
      } finally {
        debugOnRebuildDirtyWidget = prevPush;
      }
      expect(pushRebuilt, isNot(contains(const ValueKey('root-scaffold'))));
      expect(pushRebuilt, isNot(contains(const ValueKey('root-topbar'))));

      await tester.pumpAndSettle();
      expect(find.byType(ParfaitBackButton), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('detail-topbar'))).height,
        48.0,
      );

      final popRebuilt = <Key?>[];
      final prevPop = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (e, once) {
        if (e.widget is ParfaitScaffold || e.widget is ParfaitTopBar) {
          popRebuilt.add(e.widget.key);
        }
        prevPop?.call(e, once);
      };
      try {
        navKey.currentState!.pop();
        await tester.pump();
      } finally {
        debugOnRebuildDirtyWidget = prevPop;
      }
      expect(popRebuilt, isEmpty);
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitBackButton), findsNothing);
    },
  );

  testWidgets(
    'LiquidGlass glowListenable, Level-1 LensGlass hold, LiftedFloatingGlass flight hold, and zero-pane cleanup avoid redundant atlas captures',
    (tester) async {
      addTearDown(LiquidGlassDebug.reset);
      final glow = ValueNotifier<LiquidGlassGlow>(LiquidGlassGlow.none);
      final lensLeft = ValueNotifier<double>(20);
      addTearDown(glow.dispose);
      addTearDown(lensLeft.dispose);
      var surfaceChildBuilds = 0;

      await tester.pumpWidget(
        localizedApp(
          home: GlassScope(
            mode: GlassMaterialMode.standard,
            child: LiquidGlassHost(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: Color(0xFF224466)),
                  Positioned(
                    left: 20,
                    top: 100,
                    width: 240,
                    height: 60,
                    child: RepaintBoundary(
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Positioned.fill(
                            child: RepaintBoundary(
                              child: LiquidGlassSurface(
                                borderRadius: ParfaitShape.pill,
                                shadows: ParfaitElevation.none,
                                glowListenable: glow,
                                child: Builder(
                                  builder: (_) {
                                    surfaceChildBuilds++;
                                    return const SizedBox.expand();
                                  },
                                ),
                              ),
                            ),
                          ),
                          ValueListenableBuilder<double>(
                            valueListenable: lensLeft,
                            builder: (_, left, _) => Positioned(
                              left: left,
                              top: 4,
                              width: 72,
                              height: 52,
                              child: LensGlass(
                                lift: 1.0,
                                fill: const Color(0x44FFFFFF),
                                shadow: const BoxShadow(
                                  color: Color(0x22000000),
                                  blurRadius: 5,
                                  offset: Offset(0, 8),
                                ),
                                hold: Rect.fromLTRB(
                                  -10 - left,
                                  -16,
                                  250 - left,
                                  68,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final buildsAfterMount = surfaceChildBuilds;
      final recordersAfterMount = LiquidGlassDebug.atlasRecorders;
      final initialLensSlot = LiquidGlassDebug.lastCapture!.panes[1].slot;

      // Glow ticks repaint Level 0 without rebuilding LiquidGlassSurface or invalidating Level 1.
      for (var i = 1; i <= 5; i++) {
        glow.value = LiquidGlassGlow(
          center: Offset(30.0 + i * 20, 30),
          reach: 48,
          strength: 0.05 * i / 5,
          wash: 0.7,
        );
        await tester.pump();
      }
      expect(surfaceChildBuilds, buildsAfterMount);
      expect(LiquidGlassDebug.atlasRecorders, recordersAfterMount);

      // Sliding LensGlass within its track-wide hold reuses the Level 1 slot and atlas.
      for (final x in const [60.0, 110.0, 160.0]) {
        lensLeft.value = x;
        await tester.pump();
      }
      expect(LiquidGlassDebug.lastCapture!.panes[1].slot, initialLensSlot);
      expect(LiquidGlassDebug.atlasRecorders, recordersAfterMount);

      // LiftedFloatingGlass keeps one held live-glass slot across vertical flight frames.
      const liftedKey = ValueKey('lifted-hold-test');
      await tester.pumpWidget(
        localizedApp(
          home: GlassScope(
            mode: GlassMaterialMode.standard,
            child: LiquidGlassHost(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: Color(0xFF335577)),
                  RepaintBoundary(
                    child: LiftedFloatingGlass(
                      key: liftedKey,
                      rect: const Rect.fromLTWH(20, 460, 260, 62),
                      slideDistance: 90,
                      shown: 1.0,
                      child: const RepaintBoundary(
                        child: LiquidGlassSurface(
                          borderRadius: ParfaitShape.pill,
                          child: SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final flightSlot = LiquidGlassDebug.lastCapture!.panes.single.slot;
      final flightRecorders = LiquidGlassDebug.atlasRecorders;
      final liftedRo = tester.renderObject<RenderLiftedFloatingGlass>(
        find.byKey(liftedKey),
      );
      for (final shown in const [0.75, 0.4, 0.2, 0.85, 1.0]) {
        liftedRo
          ..setShownForPaint(shown)
          ..markNeedsPaint();
        await tester.pump();
        expect(LiquidGlassDebug.lastCapture!.panes.single.slot, flightSlot);
      }
      expect(LiquidGlassDebug.atlasRecorders, flightRecorders);

      // Removing all glass panes drops attachedCount and heldCaptures to 0 cleanly.
      await tester.pumpWidget(
        localizedApp(
          home: const LiquidGlassHost(
            child: ColoredBox(color: Color(0xFF112233)),
          ),
        ),
      );
      await tester.pump();
      expect(LiquidGlassLayer.attachedCount, 0);
      expect(LiquidGlassDebug.heldCaptures, 0);
      expect(LiquidGlassDebug.lastCapture!.panes, isEmpty);
    },
  );

  testWidgets(
    'FrozenWhileHidden skips redundant unfreeze layout and ParfaitTappable isolates fade ticks from GestureDetector rebuilds',
    (tester) async {
      var childLayouts = 0;
      Widget buildFrozen(bool hidden, double width) => Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: 100,
            child: FrozenWhileHidden.when(
              hidden: hidden,
              child: _LayoutCountingBox(
                onLayout: () => childLayouts++,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildFrozen(false, 200));
      expect(childLayouts, 1);

      // Hide and unhide with unchanged constraints: zero extra child layout.
      await tester.pumpWidget(buildFrozen(true, 200));
      await tester.pumpWidget(buildFrozen(false, 200));
      expect(childLayouts, 1);

      // Change constraints while hidden (skipped), then unhide: lays out once with new constraints.
      await tester.pumpWidget(buildFrozen(true, 200));
      await tester.pumpWidget(buildFrozen(true, 260));
      expect(childLayouts, 1);
      await tester.pumpWidget(buildFrozen(false, 260));
      expect(childLayouts, 2);

      // ParfaitTappable release fade animation ticks must not rebuild outer GestureDetector.
      await tester.pumpWidget(
        _enApp(
          Center(
            child: ParfaitTappable(
              key: const Key('fade-tick-tappable'),
              onTap: () {},
              child: const SizedBox(width: 100, height: 48, child: Text('Go')),
            ),
          ),
        ),
      );
      final target = find.byKey(const Key('fade-tick-tappable'));
      final mouse = await tester.startGesture(
        tester.getCenter(target),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await mouse.up();
      await tester.pump();

      var outerGestureRebuilds = 0;
      final prev = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (e, once) {
        if (e.widget is GestureDetector) outerGestureRebuilds++;
        prev?.call(e, once);
      };
      try {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      } finally {
        debugOnRebuildDirtyWidget = prev;
      }
      expect(outerGestureRebuilds, 0);
      await tester.pumpAndSettle();
    },
  );
}

class _LayoutCountingBox extends SingleChildRenderObjectWidget {
  const _LayoutCountingBox({required this.onLayout, super.child});
  final VoidCallback onLayout;

  @override
  _RenderLayoutCountingBox createRenderObject(BuildContext context) =>
      _RenderLayoutCountingBox(onLayout);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLayoutCountingBox renderObject,
  ) => renderObject.onLayout = onLayout;
}

class _RenderLayoutCountingBox extends RenderProxyBox {
  _RenderLayoutCountingBox(this.onLayout);
  VoidCallback onLayout;

  @override
  void performLayout() {
    onLayout();
    super.performLayout();
  }
}
