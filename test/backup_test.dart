import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/backup/backup_envelope.dart';
import 'package:parfait/core/backup/backup_service.dart';
import 'package:parfait/core/history/history_database.dart';
import 'package:parfait/core/history/history_models.dart';
import 'package:parfait/core/history/history_repository.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/network/data_worker.dart';
import 'package:parfait/core/platform/desktop_file_sink.dart';
import 'package:parfait/core/platform/saf_tree.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/preference_keys.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/features/settings/pages/backup_settings_page.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/test_preferences.dart';
import 'helpers/prompt_host.dart';
import 'helpers/localized_app.dart';
import 'helpers/waits.dart';

class _FakeTreePicker implements SafTreePicker {
  _FakeTreePicker(this.nextTree);

  String? nextTree;
  int picks = 0;

  @override
  Future<String?> pickTree() async {
    picks++;
    return nextTree;
  }
}

class _FakeSink implements SafDocumentSink {
  _FakeSink(this.uri, {this.failOnWrite = false});

  @override
  final String uri;
  final bool failOnWrite;
  final bytes = <int>[];
  var closed = false;
  var deleted = false;

  @override
  Future<void> write(List<int> chunk) async {
    if (failOnWrite) throw StateError('write failed');
    bytes.addAll(chunk);
  }

  @override
  Future<void> close() async => closed = true;

  @override
  Future<void> delete() async => deleted = true;
}

class _FakeSinkFactory implements SafDocumentSinkFactory {
  _FakeSink? last;
  String? lastTreeUri;
  String? lastDisplayName;
  String? lastMimeType;
  bool failOnWrite = false;

  @override
  Future<SafDocumentSink> create({
    required String treeUri,
    required String displayName,
    required String mimeType,
    Object? owner,
    bool staged = false,
    List<String> subdirectories = const [],
  }) async {
    lastTreeUri = treeUri;
    lastDisplayName = displayName;
    lastMimeType = mimeType;
    return last = _FakeSink('content://backup/1', failOnWrite: failOnWrite);
  }
}

typedef _World = ({
  ProviderContainer container,
  BackupService service,
  _FakeSinkFactory sinks,
  _FakeTreePicker picker,
  HistoryRepository history,
});

Future<_World> _world({
  String? accountId = '100',
  Set<String> listTags = const {},
  List<Map<String, dynamic>> listUsers = const [],
  Map<String, Object?>? seededSettings,
  List<HistoryRecord> seededHistory = const [],
  String? nextTree = 'tree-1',
  BackupShareExporter? shareExporter,
  GatedPreferences? preferences,
}) async {
  if (preferences != null) {
    installPreferencesForTest(preferences);
    if (seededSettings != null) {
      await SharedPreferencesAsync().setString(
        PreferenceKeys.settings,
        jsonEncode(seededSettings),
      );
    }
  } else {
    installMemoryPreferences({
      if (seededSettings != null)
        PreferenceKeys.settings: jsonEncode(seededSettings),
    });
  }

  final transport = MockClient((request) async {
    if (request.method == 'GET' && request.url.path.endsWith('/v1/mute/list')) {
      return jsonResponse(muteListJson(tags: listTags, users: listUsers));
    }
    fail('unexpected ${request.method} ${request.url}');
  });
  final ProviderContainer container;
  if (accountId != null) {
    container = await signedInApiContainer(
      transport,
      account: Account(id: accountId, userId: 100, name: 'tester'),
    );
  } else {
    await seedAccounts(const []);
    container = ProviderContainer.test(overrides: accountProviderOverrides());
    await container.read(accountStoreProvider.future);
  }

  final dir = await Directory.systemTemp.createTemp('pixiv-backup-test-');
  addTearDown(() => dir.delete(recursive: true));
  final database = HistoryDatabase(
    databasePath: p.join(dir.path, 'history.db'),
  );
  addTearDown(database.close);
  final history = HistoryRepository(database: database);
  if (accountId != null) {
    for (final record in seededHistory) {
      await history.upsert(record);
    }
  }

  final picker = _FakeTreePicker(nextTree);
  final sinks = _FakeSinkFactory();
  final service = BackupService(
    settingsReader: () => container.read(settingsProvider.future),
    settingsWriter: (settings) =>
        container.read(settingsProvider.notifier).replaceAll(settings),
    muteStore: container.read(muteStoreProvider.notifier),
    muteStateReader: () => container.read(muteStoreProvider),
    historyRepository: history,
    treePicker: picker,
    sinkFactory: sinks,
    currentAccountId: () => accountId,
    shareExporter: shareExporter,
    tempDirResolver: () async => dir,
    now: () => DateTime.utc(2026, 9, 20, 10, 30),
  );
  return (
    container: container,
    service: service,
    sinks: sinks,
    picker: picker,
    history: history,
  );
}

HistoryRecord _record(
  int contentId, {
  String accountId = '100',
  HistoryContentType type = HistoryContentType.illust,
  DateTime? lastViewedAt,
  String title = 'work',
}) {
  return HistoryRecord(
    accountId: accountId,
    contentType: type,
    contentId: contentId,
    lastViewedAt: lastViewedAt ?? DateTime.utc(2026, 9, 1),
    snapshot: HistorySnapshot(title: '$title $contentId', authorName: 'author'),
  );
}

Map<int, MutedWork> _works(Iterable<int> ids) => {
  for (final id in ids) id: MutedWork(illustId: id),
};

BackupEnvelope _envelope({
  DateTime? exportedAt,
  String? accountId,
  Map<String, Object?> settings = const {},
  Set<String> muteTags = const {},
  List<MutedUser> muteUsers = const [],
  Map<int, MutedWork> muteWorks = const {},
  List<HistoryRecord> history = const [],
}) => BackupEnvelope(
  exportedAt: exportedAt ?? DateTime.utc(2026, 9, 20),
  accountId: accountId,
  settings: settings,
  muteTags: muteTags,
  muteUsers: muteUsers,
  muteWorks: muteWorks,
  history: history,
);

Matcher _throwsImportCode(BackupImportErrorCode code) =>
    throwsA(isA<BackupImportException>().having((e) => e.code, 'code', code));

void main() {
  group('BackupEnvelope', () {
    test('round-trips settings, mutes and history rows', () {
      final envelope = BackupEnvelope(
        exportedAt: DateTime.utc(2026, 9, 20, 10, 30),
        accountId: '100',
        settings: const {'languageTag': 'en-US', 'themeCode': 0},
        muteTags: {'nsfw', 'spoiler'},
        muteUsers: const [MutedUser(userId: 42, name: 'author', account: 'a')],
        muteWorks: {
          7: const MutedWork(illustId: 7, title: 'seven', thumbnailUrl: 's7'),
          ..._works([9]),
        },
        history: [
          _record(5).copyWith(
            snapshot: _record(5).snapshot.copyWith(tagsText: 'ミカ\n未花'),
          ),
        ],
      );

      final parsed = BackupEnvelope.parse(envelope.encode());

      expect(parsed.exportedAt, envelope.exportedAt);
      expect(parsed.accountId, '100');
      expect(parsed.settings['languageTag'], 'en-US');
      expect(parsed.muteTags, {'nsfw', 'spoiler'});
      expect(parsed.muteUsers.single.userId, 42);
      expect(parsed.muteUsers.single.account, 'a');
      expect(parsed.muteWorks.keys, unorderedEquals([7, 9]));
      expect(parsed.muteWorks[7]!.title, 'seven');
      expect(parsed.muteWorks[7]!.thumbnailUrl, 's7');
      expect(parsed.muteWorks[9]!.title, isNull);
      final row = parsed.history.single;
      expect(row.accountId, '100');
      expect(row.contentType, HistoryContentType.illust);
      expect(row.contentId, 5);
      expect(row.snapshot.title, 'work 5');
      expect(row.snapshot.tagsText, 'ミカ\n未花');
    });

    test('reads work mutes from files made before titles were kept', () {
      final json =
          jsonDecode(utf8.decode(_envelope().encode())) as Map<String, dynamic>;
      (json['mutes'] as Map<String, dynamic>)
        ..remove('works')
        ..['workIds'] = [7, 9];
      json['history'] = [_record(3).toColumns()..remove('tags_text')];

      final parsed = BackupEnvelope.parse(utf8.encode(jsonEncode(json)));

      expect(parsed.muteWorks.keys, unorderedEquals([7, 9]));
      expect(parsed.muteWorks[7]!.title, isNull);
      expect(parsed.history.single.snapshot.tagsText, isNull);
    });

    test('rejects garbage bytes', () {
      expect(
        () => BackupEnvelope.parse(utf8.encode('not json {')),
        _throwsImportCode(BackupImportErrorCode.notJson),
      );
    });

    test('rejects an unknown schema tag', () {
      final bytes = utf8.encode(jsonEncode({'schema': 'other.v9'}));
      expect(
        () => BackupEnvelope.parse(bytes),
        _throwsImportCode(BackupImportErrorCode.unknownSchema),
      );
    });

    test('rejects structurally malformed fields', () {
      Map<String, Object?> doc() => {
        'schema': BackupEnvelope.schema,
        'exportedAt': '2026-09-20T10:30:00Z',
      };

      for (final patch in [
        {'exportedAt': 42},
        {'settings': 'oops'},
        {'mutes': 'oops'},
        {
          'mutes': {
            'tags': [1],
          },
        },
        {
          'mutes': {
            'users': [
              {'userId': 'x', 'name': 'y'},
            ],
          },
        },
        {
          'mutes': {
            'workIds': [-1],
          },
        },
        {
          'mutes': {
            'works': [
              {'title': 'no id'},
            ],
          },
        },
        {
          'mutes': {
            'works': [
              {'id': 3, 'title': 4},
            ],
          },
        },
        {'history': 'oops'},
        {
          'history': [
            {'content_id': 'x'},
          ],
        },
        // Rows that parse but that the history table refuses.
        for (final bad in [
          {'content_id': 0},
          {'snapshot_version': 0},
          {'tags_text': 123},
        ])
          {
            'history': [_record(1).toColumns()..addAll(bad)],
          },
      ]) {
        final json = doc()..addAll(patch);
        expect(
          () => BackupEnvelope.parse(utf8.encode(jsonEncode(json))),
          throwsA(isA<BackupImportException>()),
          reason: 'patch $patch must not parse',
        );
      }
    });

    test('fileName carries a timestamped json suffix', () {
      expect(
        BackupEnvelope.fileName(DateTime.utc(2026, 9, 20, 10, 5)),
        'parfait-backup-20260920-1005.json',
      );
    });

    test('encodeOn and parseOn round-trip across IsolateDataWorker', () async {
      final worker = IsolateDataWorker();
      addTearDown(worker.close);
      final envelope = _envelope(
        accountId: '999',
        muteTags: {'t1'},
        muteWorks: _works([10]),
        history: [_record(7)],
      );
      final encoded = await envelope.encodeOn(worker);
      final parsed = await BackupEnvelope.parseOn(worker, encoded);
      expect(parsed.accountId, '999');
      expect(parsed.muteTags, {'t1'});
      expect(parsed.history.single.contentId, 7);
      await expectLater(
        BackupEnvelope.parseOn(worker, utf8.encode('not json {')),
        throwsA(
          isA<BackupImportException>().having(
            (e) => e.code,
            'code',
            BackupImportErrorCode.notJson,
          ),
        ),
      );
    });
  });

  group('BackupService export', () {
    test('writes the effective mute set and paged history to SAF', () async {
      final world = await _world(
        listTags: {'server-tag'},
        listUsers: [mutedUserJson(id: 42, name: 'author', account: 'a')],
        seededSettings: {'languageTag': 'ja'},
        seededHistory: [_record(1), _record(2), _record(3)],
      );
      final container = world.container;
      container.read(muteStoreProvider);
      final store = container.read(muteStoreProvider.notifier);
      await pollUntil(() => container.read(muteStoreProvider).serverMigrated);
      await store.muteWork(
        const MutedWork(illustId: 7, title: 'seven', thumbnailUrl: 's7'),
      );
      await store.toggleTag('local-tag');

      final result = await world.service.export();

      expect(result?.uri, 'content://backup/1');
      expect(result?.fileName, 'parfait-backup-20260920-1030.json');
      expect(world.picker.picks, 1);
      expect(world.sinks.lastTreeUri, 'tree-1');
      expect(world.sinks.lastDisplayName, 'parfait-backup-20260920-1030.json');
      expect(world.sinks.lastMimeType, 'application/json');

      final parsed = BackupEnvelope.parse(world.sinks.last!.bytes);
      expect(parsed.accountId, '100');
      expect(parsed.settings['languageTag'], 'ja-JP');
      expect(parsed.muteTags, containsAll(['server-tag', 'local-tag']));
      expect(parsed.muteUsers.single.userId, 42);
      expect(parsed.muteWorks.keys, [7]);
      expect(parsed.muteWorks[7]!.title, 'seven');
      expect(parsed.history.map((r) => r.contentId), containsAll([1, 2, 3]));
    });

    test(
      'views recorded during an export neither repeat nor drop a row',
      () async {
        final start = DateTime.utc(2026, 9, 1);
        final world = await _world(
          seededHistory: [
            for (var id = 1; id <= 250; id++)
              _record(id, lastViewedAt: start.add(Duration(minutes: id))),
          ],
        );
        var exporting = true;
        final export = world.service.export().whenComplete(
          () => exporting = false,
        );
        // Views keep arriving from the oldest row up, each moving a row the
        // export has not reached to the top.
        var viewedDuring = 0;
        for (var id = 1; exporting && id <= 250; id++) {
          await world.history.upsert(
            _record(
              id,
              lastViewedAt: start.add(Duration(days: 30, minutes: id)),
            ),
          );
          if (exporting) viewedDuring++;
        }
        await export;
        expect(viewedDuring, greaterThan(0), reason: 'views landed mid-export');

        final ids = BackupEnvelope.parse(
          world.sinks.last!.bytes,
        ).history.map((r) => r.contentId);
        expect(ids, hasLength(250));
        expect(ids.toSet(), hasLength(250));
      },
    );

    test('picker cancel produces no document', () async {
      final world = await _world(nextTree: null);
      expect(await world.service.export(), isNull);
      expect(world.sinks.last, isNull);
    });

    test('a failed write deletes the partial document and rethrows', () async {
      final world = await _world();
      world.sinks.failOnWrite = true;

      await expectLater(world.service.export(), throwsA(isA<StateError>()));
      expect(world.sinks.last!.deleted, isTrue);
    });

    test(
      'iOS share exporter writes temp JSON, handles cancel and keeps shared file',
      () async {
        final exporter = _FakeBackupShareExporter();
        final world = await _world(shareExporter: exporter);
        const origin = Rect.fromLTWH(10, 20, 100, 40);

        // Dismissed share sheet returns null and removes the staged file.
        exporter.nextResult = false;
        expect(await world.service.export(sharePositionOrigin: origin), isNull);
        expect(world.picker.picks, 0);
        expect(exporter.lastOrigin, origin);
        expect(File(exporter.lastPath!).existsSync(), isFalse);

        // Completed share sheet keeps the temp file and returns its filename.
        exporter.nextResult = true;
        final exported = await world.service.export(
          sharePositionOrigin: origin,
        );
        expect(exported?.fileName, 'parfait-backup-20260920-1030.json');
        final file = File(exporter.lastPath!);
        expect(file.existsSync(), isTrue);
        expect(BackupEnvelope.parse(file.readAsBytesSync()).accountId, '100');
      },
    );

    test(
      'DesktopDocumentPicker supplies non-empty Apple UTIs for iOS',
      () async {
        final recorded = <List<String>?>[];
        final picker = DesktopDocumentPicker(
          openFileHandler: ({acceptedTypeGroups = const []}) async {
            recorded.add(acceptedTypeGroups.single.uniformTypeIdentifiers);
            return null;
          },
        );
        for (final (label, ext, mime) in const [
          ('JSON', 'json', 'application/json'),
          ('TXT', 'txt', 'text/plain'),
          ('Custom', 'bin', 'application/octet-stream'),
        ]) {
          await picker.pickDocument(
            label: label,
            extensions: [ext],
            mimeTypes: [mime],
            maxBytes: 1024,
          );
        }
        expect(recorded, [
          ['public.json'],
          ['public.plain-text'],
          ['public.data'],
        ]);
      },
    );
  });

  group('BackupService apply', () {
    test(
      'merge unions local mutes and keeps newer history without server writes',
      () async {
        final older = DateTime.utc(2026, 9, 1);
        final newer = DateTime.utc(2026, 9, 10);
        final world = await _world(
          listTags: {'existing-tag'},
          seededSettings: {'languageTag': 'en-US'},
          seededHistory: [
            _record(1, lastViewedAt: newer), // local is newer → kept
            _record(2, lastViewedAt: older), // import is newer → replaced
          ],
        );
        final container = world.container;
        container.read(muteStoreProvider);
        final store = container.read(muteStoreProvider.notifier);
        await pollUntil(() => container.read(muteStoreProvider).serverMigrated);
        await store.muteWork(
          const MutedWork(illustId: 7),
        ); // pre-existing local work mute

        final envelope = BackupEnvelope(
          exportedAt: DateTime.utc(2026, 9, 20),
          accountId: 'other-account',
          settings: const {'languageTag': 'ja', 'enableLocalBlockR18': true},
          muteTags: {'existing-tag', 'imported-tag'},
          muteUsers: const [MutedUser(userId: 42, name: 'a')],
          muteWorks: {
            ..._works([9]),
            // The local entry predates titles: the file's fill it in.
            7: const MutedWork(illustId: 7, title: 'seven', thumbnailUrl: 's7'),
          },
          history: [
            _record(1, accountId: 'other-account', lastViewedAt: older),
            _record(2, accountId: 'other-account', lastViewedAt: newer),
            _record(3, accountId: 'other-account', lastViewedAt: older),
          ],
        );

        final result = await world.service.apply(
          envelope,
          BackupImportStrategy.merge,
        );

        expect(result.tagsChanged, 1); // existing-tag skipped
        expect(result.usersChanged, 1);
        expect(result.workMutesChanged, 1); // only 9 added, 7 stays
        expect(result.historyRows, 2); // row 1 skipped (local newer)

        final mute = container.read(muteStoreProvider);
        expect(mute.tags, containsAll(['existing-tag', 'imported-tag']));
        expect(mute.users.keys, {42});
        expect(mute.works.keys, unorderedEquals([7, 9]));
        expect(
          mute.works[7],
          const MutedWork(illustId: 7, title: 'seven', thumbnailUrl: 's7'),
        );

        final settings = await container.read(settingsProvider.future);
        // Merge adds mutes and history without overwriting local settings.
        expect(settings.languageTag, 'en-US');
        expect(settings.enableLocalBlockR18, isFalse);

        final rows = await world.history.page(accountId: '100', limit: 100);
        expect(rows.records, hasLength(3));
        final byId = {for (final r in rows.records) r.contentId: r};
        // Imported rows land under the *current* account.
        expect(byId.values.every((r) => r.accountId == '100'), isTrue);
        expect(byId[1]!.lastViewedAt, newer);
        expect(byId[2]!.lastViewedAt, newer);
        expect(byId[3]!.lastViewedAt, older);
      },
    );

    test(
      'overwrite replaces all local mutes and clears history first',
      () async {
        final world = await _world(seededHistory: [_record(1), _record(2)]);
        final container = world.container;
        container.read(muteStoreProvider);
        final store = container.read(muteStoreProvider.notifier);
        await pollUntil(() => container.read(muteStoreProvider).serverMigrated);
        await store.toggleTag('stale-tag');
        await store.toggleUser(
          const MutedUser(
            userId: 10,
            name: 'drop-user',
            profileImageUrl: 'https://i.pximg.net/drop.jpg',
          ),
        );
        await store.toggleUser(
          const MutedUser(
            userId: 42,
            name: 'keep-user',
            profileImageUrl: 'https://i.pximg.net/keep.jpg',
          ),
        );
        await store.muteWork(
          const MutedWork(illustId: 7),
        ); // not in the import → removed
        await store.muteWork(
          const MutedWork(illustId: 8, title: 'mine'),
        ); // in the import → kept, its title too

        final envelope = BackupEnvelope(
          exportedAt: DateTime.utc(2026, 9, 20),
          settings: const {
            'languageTag': 'ru',
            'destinationKind': 'safFolder',
            'safTreeUri': '/tmp/unconsented-dir',
            'novelExportSafTreeUri': '/tmp/unconsented-novel-dir',
            'dohEndpointOverride': 'https://9.9.9.9/dns-query',
            'echFrontHost': 'ech.mirror-test.invalid',
            'imageSource': 'https://img.mirror-test.invalid',
            'customImageSource': 'https://img.mirror-test.invalid',
            'updateSource': 'https://upd.mirror-test.invalid',
            'customUpdateSource': 'https://upd.mirror-test.invalid',
            'loginProxyNoticeAcknowledged': true,
          },
          muteTags: {'fresh-tag'},
          muteUsers: const [
            MutedUser(userId: 42, name: 'from-file', account: 'k42'),
          ],
          muteWorks: {
            ..._works([9]),
            8: const MutedWork(illustId: 8, title: 'file', thumbnailUrl: 't8'),
          },
          history: [_record(9, accountId: 'other', title: 'imported')],
        );

        final result = await world.service.apply(
          envelope,
          BackupImportStrategy.overwrite,
        );

        expect(result.tagsChanged, 2); // +fresh-tag, -stale-tag
        expect(result.usersChanged, 1); // -10 (42 backfills account only)
        expect(result.workMutesChanged, 2); // +9, -7
        expect(result.historyRows, 1);
        final mutes = container.read(muteStoreProvider);
        expect(mutes.tags, {'fresh-tag'});
        expect(mutes.users, {
          42: const MutedUser(
            userId: 42,
            name: 'keep-user',
            account: 'k42',
            profileImageUrl: 'https://i.pximg.net/keep.jpg',
          ),
        });
        final works = mutes.works;
        expect(works.keys, unorderedEquals([8, 9]));
        // Only what was missing comes from the file.
        expect(
          works[8],
          const MutedWork(illustId: 8, title: 'mine', thumbnailUrl: 't8'),
        );

        final rows = await world.history.page(accountId: '100', limit: 100);
        expect(rows.records, hasLength(1));
        expect(rows.records.single.contentId, 9);
        expect(rows.records.single.snapshot.title, 'imported 9');
        final updated = container.read(settingsProvider).value!;
        expect(updated.languageTag, 'ru-RU');
        expect(updated.downloadDestination.isBuiltin, isTrue);
        expect(updated.novelExportSafTreeUri, isNull);
        expect(updated.dohEndpointOverride, isNull);
        expect(updated.echFrontHost, AppSettings.defaultEchFrontHost);
        expect(updated.imageSource, AppSettings.defaultImageSource);
        expect(updated.customImageSource, isNull);
        expect(updated.updateSource, UpdateMirror.defaultSetting);
        expect(updated.customUpdateSource, isNull);
        expect(updated.loginProxyNoticeAcknowledged, isFalse);
      },
    );

    test('a row overwrite cannot store leaves the old history whole', () async {
      final world = await _world(seededHistory: [_record(1), _record(2)]);
      final envelope = _envelope(history: [_record(9), _record(0)]);

      await expectLater(
        world.service.apply(envelope, BackupImportStrategy.overwrite),
        throwsArgumentError,
      );
      final rows = await world.history.page(accountId: '100', limit: 100);
      expect(rows.records.map((r) => r.contentId), unorderedEquals([1, 2]));
    });

    test('import without a usable account fails visibly', () async {
      final world = await _world(accountId: null);

      await expectLater(
        world.service.apply(_envelope(), BackupImportStrategy.merge),
        _throwsImportCode(BackupImportErrorCode.accountRequired),
      );
    });

    test(
      'a failed local mute write aborts before settings and history',
      () async {
        final prefs = GatedPreferences(
          keys: {PreferenceKeys.mutesForAccount('100')},
        );
        final world = await _world(
          preferences: prefs,
          seededSettings: {'languageTag': 'en-US'},
        );
        world.container.read(muteStoreProvider);
        await pollUntil(
          () => world.container.read(muteStoreProvider).serverMigrated,
        );
        final failing = Completer<void>()
          ..completeError(StateError('disk full'));
        unawaited(failing.future.catchError((Object _) {}));
        prefs.writeGate = failing.future;

        final envelope = BackupEnvelope(
          exportedAt: DateTime.utc(2026, 9, 20),
          settings: const {'languageTag': 'ja'},
          muteTags: {'boom-tag'},
          history: [_record(1)],
        );

        await expectLater(
          world.service.apply(envelope, BackupImportStrategy.overwrite),
          throwsA(isA<StateError>()),
        );
        // Settings and history were not touched by the failed import.
        expect(
          (await world.container.read(settingsProvider.future)).languageTag,
          'en-US',
        );
        expect(await world.history.count(accountId: '100'), 0);
      },
    );
  });

  group('BackupSettingsPage', () {
    Future<_FakeBackupService> pumpPage(
      WidgetTester tester, {
      List<int>? fileBytes,
      Future<List<int>?> Function()? picker,
      DataWorker worker = const InlineDataWorker(),
      double textScale = 1,
    }) async {
      final service = _FakeBackupService();
      await tester.pumpWidget(
        localizedApp(
          overrides: [
            dataWorkerProvider.overrideWithValue(worker),
            backupServiceProvider.overrideWithValue(service),
            backupFilePickerProvider.overrideWithValue(
              picker ?? () async => fileBytes,
            ),
          ],
          builder: promptHostBuilder,
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
            child: const BackupSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return service;
    }

    Future<void> tapSettle(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> tapButton(WidgetTester tester, String label) =>
        tapSettle(tester, find.widgetWithText(ParfaitButton, label));

    Future<void> pickImportStep(
      WidgetTester tester,
      String strategy, {
      String? confirm,
    }) async {
      await tapSettle(tester, find.text('导入备份'));
      await tapSettle(tester, find.text(strategy));
      await tapButton(tester, '继续');
      if (confirm != null) await tapButton(tester, confirm);
    }

    testWidgets('a picked file over the limit is refused with the limit', (
      tester,
    ) async {
      final service = await pumpPage(
        tester,
        picker: () async => throw const DocumentTooLargeException(
          BackupEnvelope.maxEncodedLength,
        ),
      );

      await tapSettle(tester, find.text('导入备份'));

      expect(find.textContaining('文件超过 64 MB'), findsOneWidget);
      expect(service.lastEnvelope, isNull);
    });

    testWidgets('import picks a strategy, then confirms before applying', (
      tester,
    ) async {
      final bytes = _envelope(
        accountId: 'other',
        muteTags: {'t1', 't2'},
        muteWorks: _works([1]),
        history: [_record(3)],
      ).encode();
      final service = await pumpPage(tester, fileBytes: bytes);

      await tapSettle(tester, find.text('导入备份'));

      // Step 1 states scope and origin account; 继续 stays disabled until
      // a strategy is picked.
      expect(find.text('选择导入方式'), findsOneWidget);
      expect(find.textContaining('导出账号：other'), findsOneWidget);
      expect(
        tester
            .widget<ParfaitButton>(find.widgetWithText(ParfaitButton, '继续'))
            .onPressed,
        isNull,
      );
      expect(service.lastEnvelope, isNull);

      await tapSettle(tester, find.text('合并'));
      await tapButton(tester, '继续');

      // Step 2 restates the merge consequence in the title.
      expect(find.textContaining('将添加 2 个屏蔽标签'), findsOneWidget);
      await tapButton(tester, '合并');

      expect(service.lastStrategy, BackupImportStrategy.merge);
      expect(service.lastEnvelope, isNotNull);
      expect(find.textContaining('导入完成'), findsOneWidget);
    });

    testWidgets('overwrite confirms against the destructive consequence', (
      tester,
    ) async {
      final service = await pumpPage(tester, fileBytes: _envelope().encode());

      await pickImportStep(tester, '覆盖');

      // The overwrite consequence names history, full local mute list and settings.
      expect(find.textContaining('将清空本地历史'), findsOneWidget);
      expect(find.textContaining('替换全部本地屏蔽列表'), findsOneWidget);
      expect(
        tester
            .widget<ParfaitButton>(find.widgetWithText(ParfaitButton, '覆盖'))
            .variant,
        ParfaitButtonVariant.danger,
      );

      await tapButton(tester, '覆盖');

      expect(service.lastStrategy, BackupImportStrategy.overwrite);
    });

    testWidgets('cancelling either step aborts the import', (tester) async {
      final service = await pumpPage(tester, fileBytes: _envelope().encode());

      // Step 1 cancel.
      await tapSettle(tester, find.text('导入备份'));
      await tapButton(tester, '取消');
      expect(service.lastEnvelope, isNull);
      expect(find.text('选择导入方式'), findsNothing);

      // Step 2 cancel.
      await pickImportStep(tester, '合并', confirm: '取消');
      expect(service.lastEnvelope, isNull);
    });

    testWidgets('an unparsable file fails visibly without a dialog', (
      tester,
    ) async {
      await pumpPage(tester, fileBytes: utf8.encode('{"schema":"nope"}'));
      await tapSettle(tester, find.text('导入备份'));

      expect(find.textContaining('备份文件无效'), findsOneWidget);
      expect(find.text('选择导入方式'), findsNothing);
    });

    testWidgets('a DataWorker failure during parse surfaces an error', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fileBytes: _envelope().encode(),
        worker: const _FailingDataWorker(),
      );
      await tapSettle(tester, find.text('导入备份'));

      expect(find.textContaining('导入失败'), findsOneWidget);
      expect(find.byType(ParfaitSpinner), findsNothing);
    });

    testWidgets('apply failure surfaces a visible error', (tester) async {
      (await pumpPage(tester, fileBytes: _envelope().encode())).applyError =
          StateError('boom');

      await pickImportStep(tester, '合并', confirm: '合并');

      expect(find.textContaining('导入失败'), findsOneWidget);
    });

    testWidgets('export passes tile anchor rect and reports file name', (
      tester,
    ) async {
      final service = await pumpPage(tester);
      await tapSettle(tester, find.text('导出备份'));

      expect(service.exportCalls, 1);
      expect(service.lastShareOrigin, isNotNull);
      expect(find.textContaining('backup.json'), findsOneWidget);
    });

    testWidgets('busy guard blocks re-entrancy across picker and export', (
      tester,
    ) async {
      final pickGate = Completer<List<int>?>();
      final exportGate = Completer<void>();
      var pickCalls = 0;
      final service = await pumpPage(
        tester,
        picker: () {
          pickCalls++;
          return pickGate.future;
        },
      );
      service.exportGate = exportGate.future;

      await tester.tap(find.text('导入备份'));
      await tester.pump();
      expect(find.byType(ParfaitSpinner), findsOneWidget);
      await tester.tap(find.text('导入备份'));
      await tester.tap(find.text('导出备份'));
      await tester.pump();
      expect(pickCalls, 1);
      expect(service.exportCalls, 0);

      pickGate.complete(null);
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitSpinner), findsNothing);

      await tester.tap(find.text('导出备份'));
      await tester.pump();
      expect(find.byType(ParfaitSpinner), findsOneWidget);
      await tester.tap(find.text('导出备份'));
      await tester.tap(find.text('导入备份'));
      await tester.pump();
      expect(service.exportCalls, 1);
      expect(pickCalls, 1);

      exportGate.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitSpinner), findsNothing);
    });
  });
}

class _FailingDataWorker implements DataWorker {
  const _FailingDataWorker();

  @override
  Future<R> run<I, R>(
    R Function(I input) task,
    I input, {
    required String label,
  }) => Future<R>.error(StateError('data worker exited'));

  @override
  Future<void> close() async {}
}

class _FakeBackupShareExporter implements BackupShareExporter {
  bool nextResult = true;
  String? lastPath;
  Rect? lastOrigin;

  @override
  Future<bool> shareFile({
    required String path,
    required String fileName,
    required String mimeType,
    Rect? sharePositionOrigin,
  }) async {
    lastPath = path;
    lastOrigin = sharePositionOrigin;
    return nextResult;
  }
}

/// Test double at the page/service boundary — the envelope, merge and
/// overwrite semantics themselves are covered by the real-service tests
/// above, so here only the call contract is faked.
class _FakeBackupService implements BackupService {
  var exportCalls = 0;
  Rect? lastShareOrigin;
  BackupExportResult? exportResult = (
    uri: 'content://backup/1',
    fileName: 'backup.json',
  );
  BackupImportResult applyResult = const BackupImportResult(
    tagsChanged: 1,
    usersChanged: 2,
    workMutesChanged: 3,
    historyRows: 4,
  );
  Object? applyError;
  Future<void>? exportGate;
  BackupImportStrategy? lastStrategy;
  BackupEnvelope? lastEnvelope;

  @override
  Future<BackupExportResult?> export({Rect? sharePositionOrigin}) async {
    exportCalls++;
    lastShareOrigin = sharePositionOrigin;
    await exportGate;
    return exportResult;
  }

  @override
  Future<BackupImportResult> apply(
    BackupEnvelope envelope,
    BackupImportStrategy strategy,
  ) async {
    lastEnvelope = envelope;
    lastStrategy = strategy;
    if (applyError != null) throw applyError!;
    return applyResult;
  }
}
