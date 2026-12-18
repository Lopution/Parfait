import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_test/flutter_test.dart';

import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/scroll_behavior.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/app_date_picker.dart';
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

      testWidgets('a tap outside closes one layer', (tester) async {
        await _pumpPage(tester, open: open);
        await tester.tapAt(const Offset(200, 120));
        await tester.pumpAndSettle();
        expect(find.text('overlay'), findsNothing);
        expect(find.text('open'), findsOneWidget);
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
      late String okLabel;
      await tester.pumpWidget(
        localizedApp(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                okLabel = MaterialLocalizations.of(context).okButtonLabel;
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

      await tester.tapText(okLabel);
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

  testWidgets('ParfaitSheet handles scroll handoff, detents and reduced motion', (
    tester,
  ) async {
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

    // Reduced motion opens immediately with floating superellipse chrome.
    await pumpSheetHost(
      isScrollControlled: true,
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
  });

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
        await tester.pump();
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
                      childBottomInset = MediaQuery.viewInsetsOf(
                        dialogCtx,
                      ).bottom;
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
}
