import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:parfait/app/haptics/haptics_driver.dart';
import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/ui/ui.dart' show ParfaitMenuRow;
import 'package:parfait/app/widgets/app_dialog.dart';
import 'package:parfait/core/localnovel/local_novel_database.dart';
import 'package:parfait/core/localnovel/local_novel_repository.dart';
import 'package:parfait/core/localnovel/local_novel_store.dart';
import 'package:parfait/core/platform/desktop_file_drop.dart';
import 'package:parfait/core/platform/platform_caps.dart';
import 'package:parfait/core/platform/saf_tree.dart';
import 'package:parfait/features/novel/local_novel_reader_page.dart';
import 'package:parfait/features/localnovel/local_novels_page.dart';
import 'package:parfait/app/motion/removal.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'helpers/recording_haptics.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/waits.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/icons/ui_icons.dart';

Widget _app(Widget child) =>
    localizedApp(locale: null, builder: promptHostBuilder, home: child);

/// Alternates real-async waits (file/db IO) with frames until [condition]
/// holds — `pumpAndSettle` cannot be used because the loading spinner
/// animates while real futures resolve.
Future<void> _pumpIoUntil(
  WidgetTester tester,
  bool Function() condition, {
  int rounds = 60,
}) => pumpIoUntil(
  tester,
  condition,
  io: const Duration(milliseconds: 10),
  step: const Duration(milliseconds: 50),
  rounds: rounds,
);

/// [_pumpIoUntil] until [finder] matches.
Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  int rounds = 60,
}) => _pumpIoUntil(tester, () => finder.tryEvaluate(), rounds: rounds);

/// Reads a row back without crossing the async boundary twice: the sqflite
/// call is issued inside the fake-async zone (same zone the reader's
/// unawaited cursor writes run in) so its lock queue advances on `pump`,
/// while `runAsync` only buys real time. Awaiting a db future inside
/// `runAsync` deadlocks when a fake-zone write still holds the lock —
/// the real zone waits, the fake zone never runs again.
Future<LocalNovel?> _readStored(
  WidgetTester tester,
  ProviderContainer container,
  int id,
) async {
  LocalNovel? result;
  var done = false;
  unawaited(
    container.read(localNovelRepositoryProvider).get(id).then((value) {
      result = value;
      done = true;
    }),
  );
  await _pumpIoUntil(tester, () => done, rounds: 120);
  return result;
}

void main() {
  sqfliteFfiInit();
  late Directory dir;
  late LocalNovelDatabase database;
  late ProviderContainer container;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('local-novels-page');
    database = LocalNovelDatabase(
      factory: databaseFactoryFfiNoIsolate,
      databasePath: '${dir.path}/local_novels.db',
    );
    container = ProviderContainer.test(
      overrides: [
        localNovelDatabaseProvider.overrideWithValue(database),
        localNovelDirectoryProvider.overrideWithValue(() async => dir),
        localNovelFilePickerProvider.overrideWithValue(
          () async => (
            'My Story.txt',
            Uint8List.fromList(utf8.encode('First line.\n\nSecond line.')),
          ),
        ),
      ],
    );
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  /// A database first opened inside the fake-async zone binds sqflite's
  /// internal lock to that zone; later real-async operations (import,
  /// close) then deadlock on it. Warming the connection inside `runAsync`
  /// keeps every zone-crossing operation resolvable.
  Future<void> warmDatabase(WidgetTester tester) async {
    await tester.runAsync(
      () => container.read(localNovelRepositoryProvider).list(),
    );
  }

  testWidgets(
    'a TXT over the byte or layout budget is refused with the limit',
    (tester) async {
      for (final (Object error, String expected) in const [
        (
          DocumentTooLargeException(LocalNovelRepository.maxImportBytes),
          'larger than 64 MB',
        ),
        (
          LocalNovelTooLargeException(
            kind: LocalNovelLimitKind.chars,
            actual: 5000000,
            limit: LocalNovelRepository.maxImportChars,
          ),
          'character reader limit',
        ),
      ]) {
        final refusing = ProviderContainer.test(
          overrides: [
            localNovelDatabaseProvider.overrideWithValue(database),
            localNovelDirectoryProvider.overrideWithValue(() async => dir),
            localNovelFilePickerProvider.overrideWithValue(
              () async => throw error,
            ),
          ],
        );
        await tester.runAsync(
          () => refusing.read(localNovelRepositoryProvider).list(),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: refusing,
            child: _app(const LocalNovelsPage()),
          ),
        );
        await _pumpUntil(tester, find.byTooltip('Import TXT'));
        await tester.tap(find.byTooltip('Import TXT'));
        await _pumpUntil(tester, find.textContaining(expected));
        expect(find.textContaining(expected), findsOneWidget);
      }
    },
  );

  testWidgets('delete failure restores row and reports an error snackbar', (
    tester,
  ) async {
    await warmDatabase(tester);
    final novel = await tester.runAsync(
      () => container
          .read(localNovelRepositoryProvider)
          .importBytes(
            fileName: 'Keep Me.txt',
            bytes: Uint8List.fromList(utf8.encode('body')),
            targetDir: dir,
          ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _app(const LocalNovelsPage()),
      ),
    );
    await _pumpUntil(tester, find.text('Keep Me'));
    await tester.runAsync(
      () async => (await database.database).execute(
        'DROP TABLE ${LocalNovelDatabase.table}',
      ),
    );

    await tester.tap(find.byIcon(UiIcons.more));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.trash));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ParfaitButton, 'Delete'));
    await _pumpUntil(
      tester,
      find.textContaining('Failed to delete local novel'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Keep Me'), findsOneWidget);
    expect(File(novel!.path).existsSync(), isTrue);
  });

  testWidgets('returning from reader refreshes list progress without reload', (
    tester,
  ) async {
    await warmDatabase(tester);
    final text = [
      'opening paragraph',
      for (var i = 0; i < 120; i++) 'filler line $i',
      'closing paragraph',
    ].join('\n');
    await tester.runAsync(
      () => container
          .read(localNovelRepositoryProvider)
          .importBytes(
            fileName: 'Live Progress.txt',
            bytes: Uint8List.fromList(utf8.encode(text)),
            targetDir: dir,
          ),
    );
    final router = GoRouter(
      initialLocation: '/settings/local-novels',
      routes: [
        GoRoute(
          path: '/settings/local-novels',
          builder: (_, _) => const LocalNovelsPage(),
        ),
        GoRoute(
          path: '/settings/local-novels/:localId',
          builder: (_, state) => LocalNovelReaderPage(
            localId: int.parse(state.pathParameters['localId']!),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      localizedRouterApp(
        router,
        container: container,
        locale: null,
        builder: promptHostBuilder,
      ),
    );
    await _pumpUntil(tester, find.text('Live Progress'));
    expect(find.textContaining('Continue reading'), findsNothing);

    await tester.tap(find.text('Live Progress'));
    await _pumpUntil(tester, find.text('opening paragraph'));
    await tester.drag(
      find.descendant(
        of: find.byType(LocalNovelReaderPage),
        matching: find.byType(ListView),
      ),
      const Offset(0, -400),
    );
    await tester.pumpAndSettle();
    router.pop();
    await _pumpUntil(tester, find.textContaining('Continue reading'));
  });

  testWidgets('tile tap pushes the local reader route', (tester) async {
    await warmDatabase(tester);
    final novel = await tester.runAsync(
      () => container
          .read(localNovelRepositoryProvider)
          .importBytes(
            fileName: 'Tap Story.txt',
            bytes: Uint8List.fromList(utf8.encode('Hello.')),
            targetDir: dir,
          ),
    );
    final router = GoRouter(
      initialLocation: '/settings/local-novels',
      routes: [
        GoRoute(
          path: '/settings/local-novels',
          builder: (_, _) => const LocalNovelsPage(),
        ),
        GoRoute(
          path: '/settings/local-novels/:localId',
          builder: (_, state) =>
              Scaffold(body: Text('reader ${state.pathParameters['localId']}')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      localizedRouterApp(router, container: container, locale: null),
    );
    await _pumpUntil(tester, find.text('Tap Story'));

    await tester.tap(find.text('Tap Story'));
    await tester.pumpAndSettle();
    // Continue reading = the reader route for this novel.
    expect(find.text('reader ${novel!.id}'), findsOneWidget);
  });

  testWidgets('meta shows continue progress only with a stored cursor', (
    tester,
  ) async {
    await warmDatabase(tester);
    final novel = await tester.runAsync(
      () => container
          .read(localNovelRepositoryProvider)
          .importBytes(
            fileName: 'Progress Book.txt',
            bytes: Uint8List.fromList(utf8.encode('0123456789' * 10)),
            targetDir: dir,
          ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _app(const LocalNovelsPage()),
      ),
    );
    await _pumpUntil(tester, find.text('Progress Book'));
    // null cursor = never opened — no progress text at all.
    expect(find.textContaining('Continue reading'), findsNothing);

    await tester.runAsync(
      () => container
          .read(localNovelRepositoryProvider)
          .updateReadOffset(novel!.id, 0),
    );
    container.invalidate(localNovelStoreProvider);
    await _pumpUntil(tester, find.textContaining('Continue reading'));
    // 0 is a real record at the start — it renders instead of hiding
    // like null does.
    expect(find.textContaining('0%'), findsOneWidget);

    await tester.runAsync(
      () => container
          .read(localNovelRepositoryProvider)
          .updateReadOffset(novel!.id, 42),
    );
    container.invalidate(localNovelStoreProvider);
    await _pumpUntil(tester, find.textContaining('42%'));
    expect(find.textContaining('42%'), findsOneWidget);
  });

  testWidgets('delete lives in the more menu behind the shared dialog', (
    tester,
  ) async {
    // The destructive confirm surface opening is the explicit-vibration
    // role.
    final haptics = recordHaptics();
    await warmDatabase(tester);
    await tester.runAsync(
      () => container.read(localNovelStoreProvider.notifier).importPicked(),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _app(const LocalNovelsPage()),
      ),
    );
    await _pumpUntil(tester, find.text('My Story'));

    await tester.tap(find.byIcon(UiIcons.more));
    await tester.pumpAndSettle();
    // A row-anchored menu with the one action, not a bottom sheet.
    expect(find.byType(AppBottomSheet), findsNothing);
    expect(find.widgetWithIcon(ParfaitMenuRow, AppIcons.trash), findsOneWidget);

    await tester.tap(find.byIcon(AppIcons.trash));
    await tester.pumpAndSettle();
    // The menu closed and the shared confirm dialog (showAppDialog →
    // AppAlertDialog) is up — its opening fired the explicit vibration;
    // the neutral overflow menu itself stayed silent.
    expect(find.byType(ParfaitMenuRow), findsNothing);
    expect(find.byType(AppAlertDialog), findsOneWidget);
    expect(haptics.roles, [HapticRole.confirm]);
    expect(
      find.text('Delete "My Story"? The local file will be removed too.'),
      findsOneWidget,
    );

    // Cancel keeps the record.
    await tester.tap(find.widgetWithText(ParfaitButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('My Story'), findsOneWidget);

    await tester.tap(find.byIcon(UiIcons.more));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.trash));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ParfaitButton, 'Delete'));
    // The row's exit plays before the delete is issued.
    await tester.pump();
    expect(
      find.ancestor(
        of: find.text('My Story'),
        matching: find.byType(Removable),
      ),
      findsOneWidget,
    );
    // The store's delete is sqflite IO issued inside the fake-async zone:
    // its lock queue advances on `pump` while `runAsync` buys real time —
    // the same zone dance as `_pumpUntil`. Deleting the only row lands on
    // the empty state.
    await _pumpUntil(tester, find.text('No imported local novels yet'));
    expect(find.text('My Story'), findsNothing);
    final remaining = await tester.runAsync(
      () => container.read(localNovelRepositoryProvider).list(),
    );
    expect(remaining, isEmpty);
  });

  testWidgets(
    'read_offset stays null until the text moves, then stores the top line',
    (tester) async {
      await warmDatabase(tester);
      final text = [
        'opening paragraph',
        for (var i = 0; i < 200; i++) 'filler line $i',
        'closing paragraph',
      ].join('\n');
      final novel = await tester.runAsync(
        () => container
            .read(localNovelRepositoryProvider)
            .importBytes(
              fileName: 'Cursor Book.txt',
              bytes: Uint8List.fromList(utf8.encode(text)),
              targetDir: dir,
            ),
      );
      expect(novel!.readOffset, isNull);

      // Push the reader over a host so the page can actually pop back out.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _app(_ReaderHost(localId: novel.id)),
        ),
      );
      await tester.tap(find.text('open'));
      // Push lands on a loading spinner first — pumpUntil waits the real
      // async load out instead of pumpAndSettle, which never settles while
      // the indicator animates.
      await _pumpUntil(tester, find.byType(ListView));

      // Open, reveal the chrome and leave — nothing was read, so the
      // cursor must stay null (W6's "unread" signal).
      await tester.tapAt(const Offset(400, 300));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      var stored = await _readStored(tester, container, novel.id);
      expect(stored!.readOffset, isNull);
      // System back closed the chrome first; a second one leaves.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(LocalNovelReaderPage), findsNothing);
      stored = await _readStored(tester, container, novel.id);
      expect(stored!.readOffset, isNull);

      // Reopen, scroll and the cursor lands on the line now at the top —
      // a newline boundary in the stored text.
      await tester.tap(find.text('open'));
      await _pumpUntil(tester, find.byType(ListView));
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      stored = await _readStored(tester, container, novel.id);
      final offset = stored!.readOffset;
      expect(offset, isNotNull);
      expect(offset, greaterThan(0));
      expect(offset, lessThan(text.length));
      expect(text[offset! - 1], '\n');
    },
  );

  testWidgets('reader restores the persisted read offset on open', (
    tester,
  ) async {
    await warmDatabase(tester);
    // Enough short paragraphs to span several pages at the default
    // viewport, bracketed by unique marker lines.
    final text = [
      'opening paragraph',
      for (var i = 0; i < 200; i++) 'filler line $i',
      'closing paragraph',
    ].join('\n');
    final novel = await tester.runAsync(
      () => container
          .read(localNovelRepositoryProvider)
          .importBytes(
            fileName: 'Long Read.txt',
            bytes: Uint8List.fromList(utf8.encode(text)),
            targetDir: dir,
          ),
    );
    // The cursor sits on the last paragraph of the document.
    final storedOffset = text.indexOf('closing paragraph');
    await tester.runAsync(
      () => container
          .read(localNovelRepositoryProvider)
          .updateReadOffset(novel!.id, storedOffset),
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _app(LocalNovelReaderPage(localId: novel!.id)),
      ),
    );
    // Asserting the rendered page instead of re-reading the database
    // avoids racing the reader's unawaited cursor writes, which are issued
    // inside the fake-async zone and can hold sqflite's lock across a
    // real-zone `runAsync` call.
    await _pumpUntil(tester, find.text('closing paragraph'), rounds: 240);
    expect(find.text('closing paragraph'), findsOneWidget);
    expect(find.text('opening paragraph'), findsNothing);
  });

  testWidgets(
    'desktop file drop shows highlight, rejects non-TXT, and imports TXT',
    (tester) async {
      await warmDatabase(tester);
      final dropEvents = StreamController<DesktopFileDropEvent>.broadcast();
      addTearDown(dropEvents.close);
      final droppedTxt = File('${dir.path}/Dropped Story.txt')
        ..writeAsStringSync('Chapter 1\nDropped body.');
      final dropContainer = ProviderContainer.test(
        overrides: [
          localNovelDatabaseProvider.overrideWithValue(database),
          localNovelDirectoryProvider.overrideWithValue(() async => dir),
          platformCapsProvider.overrideWithValue(
            const PlatformCaps(isLinux: true),
          ),
          desktopFileDropSourceProvider.overrideWithValue(
            _LocalNovelDropSource(dropEvents.stream),
          ),
        ],
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: dropContainer,
          child: _app(const LocalNovelsPage()),
        ),
      );
      await _pumpUntil(tester, find.text('No imported local novels yet'));

      dropEvents.add(const DesktopFileDropEntered());
      await tester.pump();
      expect(
        find.byKey(const ValueKey('desktop-file-drop-overlay')),
        findsOneWidget,
      );

      dropEvents.add(const DesktopFileDropped(['/tmp/picture.png']));
      await tester.pump();
      expect(find.text('Only .txt files can be imported'), findsOneWidget);

      dropEvents.add(DesktopFileDropped([droppedTxt.path]));
      await _pumpUntil(tester, find.text('Dropped Story'));
      expect(find.text('Dropped Story'), findsOneWidget);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}

class _LocalNovelDropSource implements DesktopFileDropSource {
  const _LocalNovelDropSource(this.events);

  @override
  final Stream<DesktopFileDropEvent> events;
}

/// Host page that pushes [LocalNovelReaderPage], so a system back has a
/// route to land on.
class _ReaderHost extends StatelessWidget {
  const _ReaderHost({required this.localId});

  final int localId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => LocalNovelReaderPage(localId: localId),
            ),
          ),
          child: const Text('open'),
        ),
      ),
    );
  }
}
