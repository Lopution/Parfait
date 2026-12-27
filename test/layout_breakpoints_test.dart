import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:parfait/app/layout/app_breakpoints.dart';
import 'package:parfait/app/layout/form_factor.dart';
import 'package:parfait/app/layout/input_modality.dart';
import 'package:parfait/app/layout/two_pane.dart';
import 'package:parfait/app/layout/window_layout_spec.dart';
import 'package:parfait/app/navigation/home_shell_metrics.dart';
import 'package:parfait/core/settings/app_settings.dart';

import 'helpers/view_size.dart';

const _pKey = Key('p');
const _sKey = Key('s');

ui.DisplayFeature _hinge(
  double left,
  double top,
  double width,
  double height, {
  ui.DisplayFeatureType type = ui.DisplayFeatureType.hinge,
  ui.DisplayFeatureState state = ui.DisplayFeatureState.postureHalfOpened,
}) => ui.DisplayFeature(
  bounds: Rect.fromLTWH(left, top, width, height),
  type: type,
  state: state,
);

Future<void> _pumpAdaptive(
  WidgetTester tester,
  Size surface, {
  List<ui.DisplayFeature> features = const [],
  String? persistenceKey,
  double? railExtent,
  InputModality? modality,
  bool withProviderScope = false,
}) async {
  setViewSize(tester, surface);
  Widget home = AdaptiveTwoPane(
    persistenceKey: persistenceKey,
    primary: const Placeholder(key: _pKey),
    secondary: const Placeholder(key: _sKey),
  );
  if (railExtent != null) {
    home = HomeShellChrome(
      bottomBarExtent: 0,
      railExtent: railExtent,
      bottomBarVisibleExtent: const AlwaysStoppedAnimation(0),
      bottomBarVisibility: const AlwaysStoppedAnimation(0),
      onBranchRootScroll: (_) => false,
      child: Padding(
        padding: EdgeInsets.only(left: railExtent),
        child: home,
      ),
    );
  }
  Widget tree = MaterialApp(home: home);
  if (modality != null) {
    tree = InputModalityScope(initialModality: modality, child: tree);
  }
  tree = MediaQuery(
    data: MediaQueryData(size: surface, displayFeatures: features),
    child: tree,
  );
  if (withProviderScope) tree = ProviderScope(child: tree);
  await tester.pumpWidget(tree);
  await tester.pump();
}

void main() {
  group('AppBreakpoints', () {
    test('a phone is a display under the medium boundary', () {
      expect(AppBreakpoints.isPhoneDisplay(const Size(411, 896)), isTrue);
      expect(AppBreakpoints.isPhoneDisplay(const Size(360, 748)), isTrue);
      expect(AppBreakpoints.isPhoneDisplay(const Size(673, 841)), isFalse);
      expect(AppBreakpoints.isPhoneDisplay(null), isFalse);
    });

    test('two-pane detail needs a landscape area at least medium wide', () {
      expect(AppBreakpoints.useTwoPaneDetail(const Size(896, 480)), isTrue);
      expect(AppBreakpoints.useTwoPaneDetail(const Size(919, 640)), isTrue);
      expect(AppBreakpoints.useTwoPaneDetail(const Size(896, 411)), isFalse);
      expect(AppBreakpoints.useTwoPaneDetail(const Size(720, 1280)), isFalse);
      expect(AppBreakpoints.useTwoPaneDetail(const Size(620, 840)), isFalse);
      expect(AppBreakpoints.useTwoPaneDetail(const Size(599, 300)), isFalse);
    });

    testWidgets('bounded detail overlay activates on large flat workspaces', (
      tester,
    ) async {
      Future<bool> check(
        Size content, {
        List<ui.DisplayFeature> features = const [],
      }) async {
        late bool result;
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(size: content, displayFeatures: features),
            child: Builder(
              builder: (context) {
                result = AppBreakpoints.useBoundedDetailOverlayOf(
                  context,
                  content,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        return result;
      }

      expect(await check(const Size(960, 600)), isTrue);
      expect(await check(const Size(959, 600)), isFalse);
      expect(await check(const Size(960, 599)), isFalse);
      expect(
        await check(const Size(1200, 800), features: [_hinge(594, 0, 12, 800)]),
        isFalse,
      );
    });
  });

  group('FormFactor', () {
    FormFactor form(
      Size? display,
      TargetPlatform platform, [
      InterfaceForm choice = InterfaceForm.auto,
    ]) => FormFactor.resolve(
      display: display,
      platform: platform,
      choice: choice,
    );
    const phone = Size(411, 896);
    const tablet = Size(1280, 800);

    test('a phone, a touch screen or a PC, by display and platform', () {
      expect(form(phone, TargetPlatform.android), FormFactor.phone);
      expect(form(tablet, TargetPlatform.android), FormFactor.touch);
      expect(form(null, TargetPlatform.android), FormFactor.touch);
      expect(form(tablet, TargetPlatform.windows), FormFactor.pc);
      expect(
        form(tablet, TargetPlatform.windows, InterfaceForm.touch),
        FormFactor.touch,
      );
      expect(
        form(tablet, TargetPlatform.android, InterfaceForm.pc),
        FormFactor.touch,
      );
    });

    test('the rail engages at the medium boundary, never on a phone', () {
      expect(FormFactor.touch.hasRail(599), isFalse);
      expect(FormFactor.touch.hasRail(600), isTrue);
      expect(FormFactor.pc.hasRail(600), isTrue);
      expect(FormFactor.phone.hasRail(1200), isFalse);
    });

    test("a PC's rail stays expanded whenever the rail shows; "
        'a large touch rail opens only when requested', () {
      expect(FormFactor.pc.canToggleRail(1200, height: 900), isFalse);
      expect(FormFactor.pc.railExpanded(599, choice: null), isFalse);
      expect(FormFactor.pc.railExpanded(600, choice: null), isTrue);
      expect(FormFactor.pc.railExpanded(1200, choice: null), isTrue);
      expect(FormFactor.pc.railExpanded(1920, choice: false), isTrue);
      expect(FormFactor.pc.railExpanded(800, choice: true), isTrue);
      expect(FormFactor.touch.canToggleRail(840, height: 480), isTrue);
      expect(FormFactor.touch.canToggleRail(839, height: 600), isFalse);
      expect(FormFactor.touch.canToggleRail(1000, height: 479), isFalse);
      expect(FormFactor.touch.railExpanded(1920, choice: null), isFalse);
      expect(
        FormFactor.touch.railExpanded(1920, height: 900, choice: true),
        isTrue,
      );
      expect(
        FormFactor.touch.railExpanded(700, height: 900, choice: true),
        isFalse,
      );
      expect(
        FormFactor.touch.railExpanded(1000, height: 411, choice: true),
        isFalse,
      );
    });
  });

  group('TwoPane', () {
    testWidgets('renders primary and secondary side by side', (tester) async {
      setViewSize(tester, const Size(1400, 800));
      await tester.pumpWidget(
        const MaterialApp(
          home: TwoPane(
            primary: Placeholder(key: _pKey),
            secondary: Placeholder(key: _sKey),
          ),
        ),
      );
      expect(
        tester.getRect(find.byKey(_pKey)).right,
        tester.getRect(find.byKey(_sKey)).left,
      );
    });

    testWidgets('the secondary column stays between its bounds', (
      tester,
    ) async {
      Future<double> secondaryWidth(double width) async {
        setViewSize(tester, Size(width, 600));
        await tester.pumpWidget(
          const MaterialApp(
            home: TwoPane(
              primary: Placeholder(key: _pKey),
              secondary: Placeholder(key: _sKey),
            ),
          ),
        );
        return tester.getSize(find.byKey(_sKey)).width;
      }

      expect(await secondaryWidth(815), 320);
      expect(await secondaryWidth(1000), moreOrLessEquals(380));
      expect(await secondaryWidth(1440), 480);
    });

    testWidgets('AdaptiveTwoPane avoids vertical book hinge including rail', (
      tester,
    ) async {
      await _pumpAdaptive(
        tester,
        const Size(960, 740),
        features: [_hinge(474, 0, 12, 740)],
        railExtent: 72,
      );
      expect(tester.getRect(find.byKey(_pKey)).right, 474);
      expect(tester.getRect(find.byKey(_sKey)).left, 486);
    });

    testWidgets('AdaptiveTwoPane splits vertically on tabletop hinge', (
      tester,
    ) async {
      await _pumpAdaptive(
        tester,
        const Size(884, 740),
        features: [_hinge(0, 364, 884, 12)],
      );
      expect(tester.getRect(find.byKey(_pKey)).bottom, 364);
      expect(tester.getRect(find.byKey(_sKey)).top, 376);
    });

    testWidgets('AdaptiveTwoPane pointer handle resizes and saves ratio', (
      tester,
    ) async {
      Future<void> pumpPane() => _pumpAdaptive(
        tester,
        const Size(1000, 700),
        persistenceKey: 'test.two_pane.resize',
        modality: InputModality.pointer,
      );

      await pumpPane();
      expect(tester.getSize(find.byKey(_sKey)).width, closeTo(380, 1));
      await tester.drag(
        find.byKey(const ValueKey('two-pane-resize-handle')),
        const Offset(-60, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      final resized = tester.getSize(find.byKey(_sKey)).width;
      expect(resized, greaterThan(410));

      await tester.pumpWidget(const SizedBox.shrink());
      await pumpPane();
      expect(tester.getSize(find.byKey(_sKey)).width, resized);
    });

    testWidgets(
      'AdaptiveTwoPane loads and persists ratio through sharedPreferencesProvider',
      (tester) async {
        const key = 'test.two_pane.provider_roundtrip';
        final prefs = SharedPreferencesAsync();
        await prefs.setDouble(key, 0.42);

        await _pumpAdaptive(
          tester,
          const Size(1000, 700),
          persistenceKey: key,
          modality: InputModality.pointer,
          withProviderScope: true,
        );
        await tester.pumpAndSettle();
        expect(tester.getSize(find.byKey(_sKey)).width, closeTo(420, 1));

        await tester.drag(
          find.byKey(const ValueKey('two-pane-resize-handle')),
          const Offset(-40, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(await prefs.getDouble(key), greaterThan(0.42));
      },
    );
  });

  group('WindowLayoutSpec', () {
    test('classifies width tiers and fold postures accurately', () {
      expect(WindowLayoutSpec.widthClassFor(599), WindowWidthClass.compact);
      expect(WindowLayoutSpec.widthClassFor(600), WindowWidthClass.medium);
      expect(WindowLayoutSpec.widthClassFor(840), WindowWidthClass.expanded);
      expect(WindowLayoutSpec.widthClassFor(1200), WindowWidthClass.large);
      expect(WindowLayoutSpec.widthClassFor(1600), WindowWidthClass.extraLarge);

      FoldPosture foldOf(Size s, [List<ui.DisplayFeature> f = const []]) =>
          WindowLayoutSpec.resolveFold(s, f).$1;
      expect(foldOf(const Size(390, 844)), FoldPosture.flat);
      expect(
        foldOf(const Size(412, 915), [
          _hinge(
            0,
            450,
            412,
            0,
            type: ui.DisplayFeatureType.fold,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ]),
        FoldPosture.flat,
      );
      expect(
        foldOf(const Size(500, 740), [_hinge(244, 0, 12, 740)]),
        FoldPosture.flat,
      );
      expect(
        foldOf(const Size(884, 740), [_hinge(436, 0, 12, 740)]),
        FoldPosture.book,
      );
      expect(
        foldOf(const Size(884, 740), [_hinge(0, 364, 884, 12)]),
        FoldPosture.tabletop,
      );
      expect(AppBreakpoints.useTwoPaneDetail(const Size(840, 1000)), isTrue);
      expect(AppBreakpoints.useTwoPaneDetail(const Size(924, 1480)), isFalse);
      expect(
        AppBreakpoints.useTwoPaneDetail(
          const Size(640, 800),
          posture: FoldPosture.book,
        ),
        isTrue,
      );
    });
  });
}
