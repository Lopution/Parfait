import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_test/flutter_test.dart';

import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/scroll_behavior.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/app_date_picker.dart';
import 'package:parfait/core/platform/app_root_pipeline_owner.dart';

import 'helpers/app_root_binding.dart';
import 'helpers/localized_app.dart';
import 'helpers/view_size.dart';

const _page = Size(400, 800);

Future<GlobalKey<NavigatorState>> _pumpPage(
  WidgetTester tester, {
  required Future<void> Function(BuildContext context) open,
  Size size = _page,
}) async {
  setViewSize(tester, size);
  final navigatorKey = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(size: size),
      child: MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Text('root')),
      ),
    ),
  );
  navigatorKey.currentState!.push(
    MaterialPageRoute<void>(
      builder: (context) => Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: TextButton(
            onPressed: () => open(context),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tapText('open');
  return navigatorKey;
}

Future<void> _openDialog(BuildContext context, {bool dismissible = true}) =>
    showAppDialog<void>(
      context: context,
      barrierDismissible: dismissible,
      builder: (_) => const AlertDialog(content: Text('overlay')),
    );

Future<void> _openSheet(BuildContext context) => showAppBottomSheet<void>(
  context: context,
  builder: (_) => const SizedBox(height: 200, child: Text('overlay')),
);

void main() {
  AppRootTestBinding();
  for (final (kind, open) in [
    ('dialog', (BuildContext c) => _openDialog(c)),
    ('sheet', _openSheet),
  ]) {
    group(kind, () {
      testWidgets('a drag outside closes it on release, one layer only', (
        tester,
      ) async {
        await _pumpPage(tester, open: open);
        expect(find.text('overlay'), findsOneWidget);

        // Starts and ends on the scrim, well above the overlay.
        final gesture = await tester.startGesture(const Offset(200, 120));
        await gesture.moveBy(const Offset(0, 100));
        await tester.pump();
        expect(find.text('overlay'), findsOneWidget, reason: 'not yet');
        await gesture.up();
        await tester.pumpAndSettle();

        expect(find.text('overlay'), findsNothing);
        expect(find.text('open'), findsOneWidget);
        expect(find.text('root'), findsNothing);
      });

      testWidgets('a drag that ends over the content keeps it open', (
        tester,
      ) async {
        await _pumpPage(tester, open: open);
        final target = tester.getCenter(find.text('overlay'));
        final gesture = await tester.startGesture(const Offset(200, 120));
        await gesture.moveTo(target);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.text('overlay'), findsOneWidget);
      });

      testWidgets('the scrim offers a dismiss action to assistive tech', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await _pumpPage(tester, open: open);
        final scrim = tester.semantics.find(
          find.byWidgetPredicate((w) => w is BlockSemantics).last,
        );
        expect(scrim, isSemantics(hasDismissAction: true, hasTapAction: true));
        tester.semantics.performAction(
          find.semantics.byAction(SemanticsAction.dismiss),
          SemanticsAction.dismiss,
        );
        await tester.pumpAndSettle();
        expect(find.text('overlay'), findsNothing);
        expect(find.text('open'), findsOneWidget);
        handle.dispose();
      });
    });
  }

  testWidgets('a dialog that is not barrier-dismissible stays open', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      open: (context) => _openDialog(context, dismissible: false),
    );
    await tester.tapAt(const Offset(200, 120));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(200, 120), const Offset(0, 100));
    await tester.pumpAndSettle();
    expect(find.text('overlay'), findsOneWidget);
  });

  testWidgets('the page below never sees a touch on the scrim', (tester) async {
    var taps = 0;
    await _pumpPage(
      tester,
      open: (context) {
        taps++;
        return _openDialog(context, dismissible: false);
      },
    );
    expect(taps, 1);
    await tester.tap(find.text('open'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets(
    'AppDatePickerDialog clamps out-of-range today and returns a local DateTime',
    (tester) async {
      DateTime? picked;
      await tester.pumpWidget(
        localizedApp(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await showAppDatePicker(
                  context: context,
                  firstDate: DateTime(2007, 9, 13),
                  lastDate: DateTime(2007, 9, 20),
                  initialDate: DateTime(2007, 9, 18),
                );
              },
              child: const Text('Pick'),
            ),
          ),
        ),
      );

      await tester.tapText('Pick');
      expect(find.byType(ParfaitCalendar), findsOneWidget);

      await tester.tapText('应用');
      expect(picked, DateTime(2007, 9, 18));
      expect(picked!.isUtc, isFalse);
    },
  );

  testWidgets('ParfaitDialog mounts inner Material for TextField', (
    tester,
  ) async {
    await tester.pumpWidget(
      localizedApp(
        body: ParfaitDialog(
          title: const Text('Title'),
          content: const TextField(),
          actions: [TextButton(onPressed: () {}, child: const Text('OK'))],
        ),
      ),
    );

    expect(find.byType(ParfaitDialog), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ParfaitDialog),
        matching: find.byType(Material),
      ),
      findsWidgets,
    );
  });

  testWidgets(
    'ParfaitSheet handles scroll handoff, detents and reduced motion',
    (tester) async {
      setViewSize(tester, _page);
      Future<void> pumpSheetHost({
        required Widget child,
        bool isScrollControlled = false,
        bool disableAnimations = false,
        bool showDragHandle = false,
        double bottomSafe = 0,
      }) => tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(
            size: _page,
            disableAnimations: disableAnimations,
            viewPadding: EdgeInsets.only(bottom: bottomSafe),
            padding: EdgeInsets.only(bottom: bottomSafe),
          ),
          child: MaterialApp(
            scrollBehavior: const FuncScrollBehavior(),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppBottomSheet<void>(
                  context: context,
                  isScrollControlled: isScrollControlled,
                  showDragHandle: showDragHandle,
                  builder: (_) => child,
                ),
                child: const Text('open-sheet'),
              ),
            ),
          ),
        ),
      );

      Future<void> dragSettle(Finder target, Offset offset) async {
        await tester.drag(target, offset);
        await tester.pumpAndSettle();
      }

      // Scroll down, return to top, then drag downward to close the sheet.
      await pumpSheetHost(
        child: ListView.builder(
          itemCount: 30,
          itemBuilder: (_, i) => ListTile(title: Text('item $i')),
        ),
      );
      await tester.tapText('open-sheet');
      await dragSettle(find.text('item 1'), const Offset(0, -180));
      expect(find.byType(ParfaitSheet), findsOneWidget);
      await dragSettle(find.text('item 4'), const Offset(0, 600));
      if (find.byType(ParfaitSheet).evaluate().isNotEmpty) {
        await dragSettle(find.text('item 1'), const Offset(0, 350));
      }
      expect(find.byType(ParfaitSheet), findsNothing);

      // Reduced motion opens immediately with floating superellipse chrome for
      // compact (non-scroll-controlled) sheets.
      await pumpSheetHost(
        isScrollControlled: false,
        disableAnimations: true,
        child: const SizedBox(height: 160, child: Text('reduced-sheet')),
      );
      await tester.tap(find.text('open-sheet'));
      await tester.pump();
      expect(find.text('reduced-sheet'), findsOneWidget);
      expect(find.byType(ParfaitSheet), findsOneWidget);
      final sheetClips = find.descendant(
        of: find.byType(ParfaitSheet),
        matching: find.byType(ClipRSuperellipse),
      );
      expect(sheetClips, findsWidgets);
      final sheetRect = tester.getRect(sheetClips.first);
      expect(sheetRect.left, greaterThan(0));
      expect(sheetRect.right, lessThan(_page.width));
      expect(sheetRect.bottom, lessThan(_page.height));
      Navigator.of(tester.element(find.text('reduced-sheet'))).pop();
      await tester.pumpAndSettle();

      // Tall form sheets (`isScrollControlled: true`) dock flush to bottom edge
      // with zero 12dp floating margin and rubber-band upward pulls < 28dp.
      await pumpSheetHost(
        isScrollControlled: true,
        bottomSafe: 34,
        child: const SizedBox(height: 240, child: Text('docked-form-sheet')),
      );
      await tester.tapText('open-sheet');
      expect(find.text('docked-form-sheet'), findsOneWidget);
      final dockedClips = find.descendant(
        of: find.byType(ParfaitSheet),
        matching: find.byType(ClipRSuperellipse),
      );
      final dockedRect = tester.getRect(dockedClips.first);
      expect(dockedRect.left, closeTo(0, 0.5));
      expect(dockedRect.right, closeTo(_page.width, 0.5));
      expect(dockedRect.bottom, closeTo(_page.height, 0.5));
      final overpullGesture = await tester.startGesture(
        tester.getCenter(find.text('docked-form-sheet')),
      );
      await overpullGesture.moveBy(const Offset(0, -24));
      await overpullGesture.moveBy(const Offset(0, -160));
      await tester.pump();
      final pulledRect = tester.getRect(dockedClips.first);
      expect(dockedRect.top - pulledRect.top, greaterThan(0));
      expect(dockedRect.top - pulledRect.top, lessThan(28.0));
      await overpullGesture.up();
      await tester.pumpAndSettle();
      expect(
        tester.getRect(dockedClips.first).top,
        closeTo(dockedRect.top, 0.5),
      );
      Navigator.of(tester.element(find.text('docked-form-sheet'))).pop();
      await tester.pumpAndSettle();

      // Safe-area drag-handle expansion preserves child state and vetoed pop recovers.
      var mounts = 0;
      await pumpSheetHost(
        showDragHandle: true,
        bottomSafe: 34,
        child: PopScope(
          canPop: false,
          child: StatefulBuilder(
            builder: (context, _) {
              mounts++;
              return const SizedBox(height: 600, child: Text('safe-sheet'));
            },
          ),
        ),
      );
      await tester.tapText('open-sheet');
      final safeSheet = find.text('safe-sheet');
      final startTop = tester.getTopLeft(safeSheet).dy;
      await dragSettle(safeSheet, const Offset(0, -220));
      expect(mounts, 1);
      expect(tester.getTopLeft(safeSheet).dy, lessThan(startTop));
      await dragSettle(safeSheet, const Offset(0, 600));
      expect(safeSheet, findsOneWidget);
      final afterVeto = tester.getTopLeft(safeSheet).dy;
      await dragSettle(safeSheet, const Offset(0, -220));
      expect(tester.getTopLeft(safeSheet).dy, lessThan(afterVeto));
    },
  );

  testWidgets(
    'ParfaitSurface, ParfaitCalendar, AppAccordion, and AppProgressBar work without forui',
    (tester) async {
      await tester.pumpWidget(
        localizedApp(
          body: SingleChildScrollView(
            child: Column(
              children: [
                const ParfaitSurface(
                  color: Color(0xFFFFFFFF),
                  child: Text('unclipped'),
                ),
                const ParfaitSurface(
                  color: Color(0xFFFFFFFF),
                  clipContent: true,
                  child: Text('clipped'),
                ),
                const ParfaitAccordion(
                  items: [
                    ParfaitAccordionItem(
                      title: Text('Section A'),
                      child: Text('Hidden body'),
                    ),
                  ],
                ),
                const ParfaitProgressBar(value: 0.5, semanticsLabel: 'Half'),
                AppDatePickerDialog(
                  firstDate: DateTime(2025, 6, 10),
                  lastDate: DateTime(2026, 3, 20),
                  initialDate: DateTime(2026, 3, 15),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // ParfaitSurface only inserts ClipRSuperellipse when clipContent is true
      // (plus 1 inside ParfaitProgressBar).
      expect(find.byType(ClipRSuperellipse), findsNWidgets(2));

      // ParfaitAccordion toggles body visibility cleanly.
      expect(find.text('Hidden body'), findsNothing);
      await tester.tapText('Section A');
      expect(find.text('Hidden body'), findsOneWidget);

      // ParfaitCalendar switches to year/month picker, clamps year-step into range, and jumps cleanly.
      Future<void> tapPump(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tapPump(find.text('16'));
      await tapPump(find.text('2026年3月'));
      expect(find.text('2026年'), findsOneWidget);
      await tapPump(find.byIcon(UiIcons.chevronLeft));
      expect(find.text('2025年'), findsOneWidget);
      await tapPump(find.text('2025年'));
      expect(find.text('2025年6月'), findsOneWidget);
      await tapPump(find.text('2025年6月'));
      await tapPump(find.byIcon(UiIcons.chevronRight));
      await tapPump(find.text('2月'));
      expect(find.text('2026年2月'), findsOneWidget);

      // Indeterminate progress bar animates normally and stays static under
      // reduced motion.
      await tester.pumpWidget(
        localizedApp(body: const ParfaitProgressBar(semanticsLabel: 'Loading')),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ParfaitProgressBar), findsOneWidget);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: localizedApp(
            body: const ParfaitProgressBar(semanticsLabel: 'Static'),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(ParfaitProgressBar), findsOneWidget);
    },
  );

  testWidgets(
    'showAppAdaptiveDialog consumes bottom viewInsets on wide viewports and exposes dismiss barrier on Windows',
    (tester) async {
      const wide = Size(900, 700);
      setViewSize(tester, wide);
      final handle = tester.ensureSemantics();
      double? childBottomInset;
      try {
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: wide,
              viewInsets: EdgeInsets.only(bottom: 240),
            ),
            child: localizedApp(
              theme: ThemeData(platform: TargetPlatform.windows),
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showAppAdaptiveDialog<void>(
                    context: context,
                    builder: (dialogCtx) {
                      childBottomInset = MediaQuery.viewInsetsOf(dialogCtx)
                          .bottom;
                      return const SizedBox(
                        height: 120,
                        child: Text('adaptive-body'),
                      );
                    },
                  ),
                  child: const Text('open-adaptive'),
                ),
              ),
            ),
          ),
        );
        await tester.tapText('open-adaptive');
        expect(find.text('adaptive-body'), findsOneWidget);
        expect(childBottomInset, 0.0);

        final scrim = tester.semantics.find(
          find.byWidgetPredicate((w) => w is BlockSemantics).last,
        );
        expect(scrim, isSemantics(hasDismissAction: true, hasTapAction: true));
      } finally {
        handle.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'bottom sheets, side sheets, and panels scope route semantics without double-wrapping dialogs',
    (tester) async {
      Finder routeScopesOf(String label) => find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              w.properties.scopesRoute == true &&
              w.explicitChildNodes == true,
        ),
      );

      await _pumpPage(tester, open: _openSheet);
      expect(routeScopesOf('overlay'), findsOneWidget);

      await _pumpPage(
        tester,
        size: const Size(1200, 800),
        open: (context) => showAppAdaptiveSideSheet<void>(
          context: context,
          barrierLabel: 'Close',
          builder: (_) => const Center(child: Text('side-sheet-body')),
        ),
      );
      expect(routeScopesOf('side-sheet-body'), findsOneWidget);

      await _pumpPage(
        tester,
        open: (context) => showAppPanel<void>(
          context: context,
          barrierLabel: 'Close',
          builder: (_) => const Center(child: Text('panel-body')),
        ),
      );
      expect(routeScopesOf('panel-body'), findsOneWidget);

      await _pumpPage(
        tester,
        open: (context) => showAppDialog<void>(
          context: context,
          builder: (_) => const Center(child: Text('dialog-body')),
        ),
      );
      expect(routeScopesOf('dialog-body'), findsOneWidget);
    },
  );

  testWidgets(
    'ParfaitBannerCard keeps short actions inline at 320dp @ 1.3x and wraps long ones',
    (tester) async {
      setViewSize(tester, const Size(320, 640));
      Future<void> pumpBanner(String label) => tester.pumpWidget(
        localizedApp(
          builder: (_, child) => MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(1.3),
            ),
            child: child!,
          ),
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ParfaitBannerCard(
                message: '已移除收藏',
                actionLabel: label,
                onAction: () {},
              ),
            ),
          ),
        ),
      );

      await pumpBanner('撤销');
      final msgShort = tester.getRect(find.text('已移除收藏'));
      final actShort = tester.getRect(find.byKey(ParfaitBannerCard.actionKey));
      expect(actShort.top, lessThan(msgShort.bottom));

      await pumpBanner('在下载管理中查看全部任务');
      final msgLong = tester.getRect(find.text('已移除收藏'));
      final actLong = tester.getRect(find.byKey(ParfaitBannerCard.actionKey));
      expect(actLong.top, greaterThanOrEqualTo(msgLong.bottom - 1));
    },
  );

  testWidgets(
    'ParfaitSheet.coverProgress tracks sheet lifecycle and fades underlying top-bar actions',
    (tester) async {
      setViewSize(tester, _page);
      expect(ParfaitSheet.coverProgress.value, 0.0);

      Future<void> pumpHost({required bool disableAnimations}) =>
          tester.pumpWidget(
            localizedApp(
              builder: (_, child) => MediaQuery(
                data: MediaQueryData(
                  size: _page,
                  disableAnimations: disableAnimations,
                ),
                child: child!,
              ),
              home: ParfaitScaffold(
                appBar: const ParfaitTopBar(
                  leading: Text('lead-btn'),
                  title: Text('page-title'),
                  actions: [Text('trail-btn')],
                ),
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => showAppBottomSheet<void>(
                      context: context,
                      builder: (_) =>
                          const SizedBox(height: 180, child: Text('cover')),
                    ),
                    child: const Text('open-cover'),
                  ),
                ),
              ),
            ),
          );

      await pumpHost(disableAnimations: false);
      double opacityOf(String label) => tester
          .widget<DirectOpacity>(
            find
                .ancestor(
                  of: find.text(label, skipOffstage: false),
                  matching: find.byType(DirectOpacity),
                )
                .first,
          )
          .opacity;
      expect(opacityOf('trail-btn'), 1.0);
      expect(opacityOf('lead-btn'), 1.0);

      await tester.tapText('open-cover');
      expect(ParfaitSheet.coverProgress.value, 1.0);
      expect(opacityOf('trail-btn'), 0.0);
      expect(opacityOf('lead-btn'), 0.0);
      expect(
        find.ancestor(
          of: find.text('page-title'),
          matching: find.byType(DirectOpacity),
        ),
        findsNothing,
      );

      Navigator.of(tester.element(find.text('cover'))).pop();
      await tester.pumpAndSettle();
      expect(ParfaitSheet.coverProgress.value, 0.0);
      expect(opacityOf('trail-btn'), 1.0);
      expect(opacityOf('lead-btn'), 1.0);

      await pumpHost(disableAnimations: true);
      await tester.tap(find.text('open-cover'));
      await tester.pump();
      expect(ParfaitSheet.coverProgress.value, 1.0);
      expect(
        find.ancestor(
          of: find.text('trail-btn'),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );
      Navigator.of(tester.element(find.text('cover'))).pop();
      await tester.pumpAndSettle();
      expect(ParfaitSheet.coverProgress.value, 0.0);
    },
  );

  testWidgets(
    'ParfaitSheet bottom upward over-pull retracts strictly to zero without collapsing Detent 2',
    (tester) async {
      setViewSize(tester, _page);
      await tester.pumpWidget(
        localizedApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppBottomSheet<void>(
                context: context,
                showDragHandle: true,
                builder: (_) => ListView.builder(
                  itemCount: 30,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 48, child: Text('row $i')),
                ),
              ),
              child: const Text('open-overpull'),
            ),
          ),
        ),
      );
      await tester.tapText('open-overpull');
      final sheet = tester.state<ParfaitSheetState>(find.byType(ParfaitSheet));
      sheet.setExpanded(true);
      await tester.pumpAndSettle();
      expect(sheet.expandProgress, 1.0);

      final scrollPos = Scrollable.of(tester.element(find.text('row 0')))
          .position;
      scrollPos.jumpTo(scrollPos.maxScrollExtent);
      await tester.pump();

      final g = await tester.startGesture(
        tester.getCenter(find.byType(ListView)),
      );
      await g.moveBy(const Offset(0, -40));
      await tester.pump();
      await g.moveBy(const Offset(0, 120));
      await tester.pump();
      expect(sheet.expandProgress, 1.0);
      await g.up();
      await tester.pumpAndSettle();
      expect(sheet.expandProgress, 1.0);
    },
  );

  testWidgets(
    'non-overflowing ParfaitMenu never bounces under Android FuncScrollBehavior while touch-sliding',
    (tester) async {
      String? picked;
      await tester.pumpWidget(
        MaterialApp(
          scrollBehavior: const FuncScrollBehavior(),
          home: ParfaitTheme(
            data: ParfaitThemeData.resolve(brightness: Brightness.light),
            child: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ParfaitMenuAnchor<String>(
                    enableDragOpen: false,
                    items: const [
                      ParfaitMenuItem(value: 'a', label: 'OptA', checked: true),
                      ParfaitMenuItem(
                        value: 'b',
                        label: 'OptB',
                        checked: false,
                      ),
                      ParfaitMenuItem(
                        value: 'c',
                        label: 'OptC',
                        checked: false,
                      ),
                    ],
                    onSelected: (_, v) => picked = v,
                    builder: (_, open, _) => GestureDetector(
                      onTap: open,
                      child: const Text('MenuTrigger'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('MenuTrigger'));
      await tester.pumpAndSettle();
      expect(find.text('OptC'), findsOneWidget);

      final scrollPos = Scrollable.of(tester.element(find.text('OptA')))
          .position;
      expect(scrollPos.maxScrollExtent, 0.0);

      final drag = await tester.startGesture(
        tester.getCenter(find.text('OptA')),
        kind: PointerDeviceKind.touch,
      );
      await drag.moveTo(tester.getCenter(find.text('OptC')));
      await tester.pump();
      expect(scrollPos.pixels, 0.0);
      await drag.up();
      await tester.pumpAndSettle();
      expect(picked, 'c');

      // Overflowing menu still scrolls under ClampingScrollPhysics without
      // picking a row when scrolling.
      picked = null;
      await tester.pumpWidget(
        MaterialApp(
          scrollBehavior: const FuncScrollBehavior(),
          home: ParfaitTheme(
            data: ParfaitThemeData.resolve(brightness: Brightness.light),
            child: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ParfaitMenuAnchor<String>(
                    enableDragOpen: false,
                    items: [
                      for (var i = 0; i < 20; i++)
                        ParfaitMenuItem(value: 'v$i', label: 'LongOpt$i'),
                    ],
                    onSelected: (_, v) => picked = v,
                    builder: (_, open, _) => GestureDetector(
                      onTap: open,
                      child: const Text('LongTrigger'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('LongTrigger'));
      await tester.pumpAndSettle();
      final longPos = Scrollable.of(tester.element(find.text('LongOpt0')))
          .position;
      expect(longPos.maxScrollExtent, greaterThan(0));
      await tester.drag(find.text('LongOpt2'), const Offset(0, -140));
      await tester.pumpAndSettle();
      expect(longPos.pixels, greaterThan(0));
      expect(picked, isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'ParfaitSheet vertical drag holds semantics and releases on end, cancel, and dispose',
    (tester) async {
      setViewSize(tester, _page);
      await tester.pumpWidget(
        localizedApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppBottomSheet<void>(
                context: context,
                showDragHandle: true,
                builder: (_) =>
                    const SizedBox(height: 200, child: Text('body')),
              ),
              child: const Text('open-hold'),
            ),
          ),
        ),
      );
      await tester.tapText('open-hold');
      await tester.pumpAndSettle();
      expect(AppRootPipelineOwner.isMotionActive, isFalse);

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('body')),
      );
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      expect(AppRootPipelineOwner.isMotionActive, isTrue);

      await gesture.up();
      await tester.binding.delayed(kSemanticsPushInterval * 2);
      await tester.pumpAndSettle();
      expect(AppRootPipelineOwner.isMotionActive, isFalse);

      final canceled = await tester.startGesture(
        tester.getCenter(find.text('body')),
      );
      await canceled.moveBy(const Offset(0, -30));
      await tester.pump();
      expect(AppRootPipelineOwner.isMotionActive, isTrue);
      await canceled.cancel();
      await tester.binding.delayed(kSemanticsPushInterval * 2);
      await tester.pumpAndSettle();
      expect(AppRootPipelineOwner.isMotionActive, isFalse);

      final mid = await tester.startGesture(
        tester.getCenter(find.text('body')),
      );
      await mid.moveBy(const Offset(0, -30));
      await tester.pump();
      expect(AppRootPipelineOwner.isMotionActive, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await mid.up();
      await tester.binding.delayed(kSemanticsPushInterval * 2);
      await tester.pump();
      expect(AppRootPipelineOwner.isMotionActive, isFalse);
    },
  );
}
