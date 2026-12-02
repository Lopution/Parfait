import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/mute/mute_predicate.dart';
import 'package:parfait/core/mute/mute_repository.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/network/api_error.dart';
import 'package:parfait/core/novel/novel_entity.dart';
import 'package:parfait/core/settings/local_block_filter.dart';
import 'package:parfait/core/settings/preference_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/test_preferences.dart';
import 'helpers/waits.dart';

/// Read-only `/v1/mute/list` transport; fails loudly if anything ever calls
/// `/v1/mute/edit`.
class _MuteListApiFixture {
  int listCalls = 0;
  int listStatus = 200;
  Map<String, dynamic>? rawPayload;
  List<Map<String, dynamic>> listTags = const [];
  List<Map<String, dynamic>> listUsers = const [];
  Completer<void>? listGate;

  http.Client build() {
    return MockClient((request) async {
      if (request.method == 'GET' &&
          request.url.path.endsWith('/v1/mute/list')) {
        listCalls++;
        await listGate?.future;
        return jsonResponse(
          rawPayload ??
              {
                'muted_tags': listTags,
                'muted_users': listUsers,
                'mute_limit_count': 1,
              },
          listStatus,
        );
      }
      fail('unexpected ${request.method} ${request.url}');
    });
  }
}

typedef World = (
  ProviderContainer,
  _MuteListApiFixture,
  SharedPreferencesAsync,
);

Future<World> _makeWorld({
  List<Map<String, dynamic>> listTags = const [],
  List<Map<String, dynamic>> listUsers = const [],
  Map<String, dynamic>? rawPayload,
  Map<String, Object> prefsData = const {},
  int listStatus = 200,
  Completer<void>? listGate,
}) async {
  installMemoryPreferences(prefsData);
  final prefs = SharedPreferencesAsync();
  final fixture = _MuteListApiFixture()
    ..listTags = listTags
    ..listUsers = listUsers
    ..rawPayload = rawPayload
    ..listStatus = listStatus
    ..listGate = listGate;
  final container = await signedInApiContainer(fixture.build());
  return (container, fixture, prefs);
}

void main() {
  test(
    'one-time migration parses nested /v1/mute/list and stops requesting on restart',
    () async {
      final (container, fixture, prefs) = await _makeWorld(
        listTags: [
          mutedTagJson('nsfw-tag'),
          mutedTagJson('premium-tag', isPremiumSlot: true),
        ],
        listUsers: [
          mutedUserJson(
            id: 42,
            name: 'muted-author',
            account: 'ma',
            profileImageUrl: 'https://i.pximg.net/u.jpg',
          ),
        ],
      );
      container.read(muteStoreProvider);
      await pollUntil(() => container.read(muteStoreProvider).serverMigrated);

      final state = container.read(muteStoreProvider);
      expect(state.tags, unorderedEquals(['nsfw-tag', 'premium-tag']));
      expect(
        state.users[42],
        const MutedUser(
          userId: 42,
          name: 'muted-author',
          account: 'ma',
          profileImageUrl: 'https://i.pximg.net/u.jpg',
        ),
      );
      expect(fixture.listCalls, 1);

      // Restart on the same persisted preferences: no second /v1/mute/list call.
      final restarted = await signedInApiContainer(fixture.build());
      restarted.read(muteStoreProvider);
      await restarted.read(muteStoreProvider.notifier).ensureHydrated();
      await restarted.pump();
      expect(
        restarted.read(muteStoreProvider).tags,
        unorderedEquals(['nsfw-tag', 'premium-tag']),
      );
      expect(restarted.read(muteStoreProvider).users[42]?.name, 'muted-author');
      expect(restarted.read(muteStoreProvider).serverMigrated, isTrue);
      expect(fixture.listCalls, 1);
      expect(
        await prefs.getString(PreferenceKeys.mutesForAccount('100')),
        isNotNull,
      );
    },
  );

  test(
    'effectiveMutesProvider ignores empty hydrate and pending sync flags',
    () async {
      final (container, _, _) = await _makeWorld();
      var effectiveUpdates = 0;
      container.listen(
        effectiveMutesProvider,
        (_, _) => effectiveUpdates++,
        fireImmediately: false,
      );
      container.read(muteStoreProvider);
      await pollUntil(() => container.read(muteStoreProvider).serverMigrated);
      expect(effectiveUpdates, 0);

      await container.read(muteStoreProvider.notifier).toggleTag('spam');
      await container.pump();
      expect(effectiveUpdates, 1);
      expect(container.read(effectiveMutesProvider).isTagMuted('spam'), isTrue);
      expect(container.read(muteStoreProvider).pending, isEmpty);
    },
  );

  test(
    'tags, users and works persist locally across restart with zero server writes',
    () async {
      final (container, fixture, _) = await _makeWorld();
      final store = container.read(muteStoreProvider.notifier);
      await pollUntil(() => container.read(muteStoreProvider).serverMigrated);

      // Multiple tags + authors + works succeed locally without any /v1/mute/edit.
      await store.toggleTag('tag-1');
      await store.toggleTag('tag-2');
      await store.toggleTag('tag-3');
      const user = MutedUser(
        userId: 42,
        name: 'author',
        account: 'a',
        profileImageUrl: 'https://i.pximg.net/a.jpg',
      );
      await store.toggleUser(user);
      await store.muteWork(const MutedWork(illustId: 7));
      await store.muteWork(
        const MutedWork(illustId: 9, title: 'nine', thumbnailUrl: 's9'),
      );
      await store.unmuteWork(7);

      // Simulate cold restart completely offline.
      final offline = await signedInApiContainer(
        MockClient((_) async => throw http.ClientException('offline')),
      );
      offline.read(muteStoreProvider);
      await offline.read(muteStoreProvider.notifier).ensureHydrated();
      final restored = offline.read(muteStoreProvider);
      expect(restored.tags, unorderedEquals(['tag-1', 'tag-2', 'tag-3']));
      expect(restored.users[42], user);
      expect(restored.works, {
        9: const MutedWork(illustId: 9, title: 'nine', thumbnailUrl: 's9'),
      });
      expect(fixture.listCalls, 1);
    },
  );

  test(
    'legacy blocked_tags migrate once without deleting source and do not resurrect',
    () async {
      final (container, _, prefs) = await _makeWorld(
        prefsData: {
          PreferenceKeys.blockedTags: ['legacy-a', 'legacy-b'],
        },
      );
      container.read(muteStoreProvider);
      await container.read(muteStoreProvider.notifier).ensureHydrated();
      await pollUntil(() => container.read(muteStoreProvider).serverMigrated);

      expect(
        container.read(muteStoreProvider).tags,
        unorderedEquals(['legacy-a', 'legacy-b']),
      );
      // Source pref stays intact for safe rollback (PREF-01).
      expect(await prefs.getStringList(PreferenceKeys.blockedTags), [
        'legacy-a',
        'legacy-b',
      ]);

      await container.read(muteStoreProvider.notifier).toggleTag('legacy-a');
      container.invalidate(muteStoreProvider);
      container.read(muteStoreProvider);
      await container.read(muteStoreProvider.notifier).ensureHydrated();
      expect(container.read(muteStoreProvider).tags, {'legacy-b'});
    },
  );

  test('work mutes stored as bare ids still load', () async {
    final (container, _, prefs) = await _makeWorld(
      prefsData: {
        PreferenceKeys.legacyMutedWorksForAccount('100'): jsonEncode([
          7,
          {'id': 9, 'title': 'nine'},
        ]),
      },
    );
    container.read(muteStoreProvider);
    await container.read(muteStoreProvider.notifier).ensureHydrated();

    final works = container.read(muteStoreProvider).works;
    expect(works.keys, unorderedEquals([7, 9]));
    expect(works[7]!.title, isNull);
    expect(works[9]!.title, 'nine');
    expect(works[9]!.thumbnailUrl, isNull);
    expect(
      await prefs.getString(PreferenceKeys.legacyMutedWorksForAccount('100')),
      isNotNull,
    );
  });

  test(
    'failed or malformed /v1/mute/list leaves local mutes working and retries next start',
    () async {
      final (container, _, _) = await _makeWorld(listStatus: 500);
      final store = container.read(muteStoreProvider.notifier);
      container.read(muteStoreProvider);
      await store.toggleTag('offline-tag');
      await store.muteWork(const MutedWork(illustId: 7));
      await container.pump();

      final state = container.read(muteStoreProvider);
      expect(state.serverMigrated, isFalse);
      expect(state.tags, {'offline-tag'});
      expect(state.works.keys, [7]);

      // Malformed legacy flat payload surfaces ApiParseError instead of silently passing.
      final (badContainer, _, _) = await _makeWorld(
        rawPayload: {
          'muted_tags': [
            {'tag': 'flat-wrong-shape'},
          ],
          'muted_users': <Object?>[],
          'mute_limit_count': 1,
        },
      );
      await expectLater(
        badContainer.read(muteRepositoryProvider).fetchList(),
        throwsA(isA<ApiParseError>()),
      );
      badContainer.read(muteStoreProvider);
      await badContainer.read(muteStoreProvider.notifier).ensureHydrated();
      await badContainer.pump();
      expect(badContainer.read(muteStoreProvider).serverMigrated, isFalse);
    },
  );

  test(
    'session unmute and account switch keep late migration from clobbering state',
    () async {
      final gate = Completer<void>();
      final (container, _, _) = await _makeWorld(
        listTags: [mutedTagJson('removed-now'), mutedTagJson('kept-remote')],
        listGate: gate,
        prefsData: {
          PreferenceKeys.mutesForAccount('100'): jsonEncode({
            'tags': ['removed-now'],
            'users': <Object?>[],
            'works': <Object?>[],
            'serverMigrated': false,
            'legacyTagsMigrated': true,
          }),
        },
      );
      container.read(muteStoreProvider);
      final store = container.read(muteStoreProvider.notifier);
      await store.ensureHydrated();
      // Unmute while /v1/mute/list is still in flight.
      await store.toggleTag('removed-now');
      expect(container.read(muteStoreProvider).tags, isEmpty);

      gate.complete();
      await pollUntil(() => container.read(muteStoreProvider).serverMigrated);
      expect(container.read(muteStoreProvider).tags, {'kept-remote'});

      // Account switch mid-migration isolates the new account.
      final gate2 = Completer<void>();
      final multiTransport = MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.path.endsWith('/v1/mute/list')) {
          final isFirst = request.headers['authorization'] == 'Bearer access-1';
          if (isFirst) await gate2.future;
          return jsonResponse(
            muteListJson(tags: isFirst ? const ['acct-a-only'] : const []),
          );
        }
        fail('unexpected ${request.method} ${request.url}');
      });
      installPreferencesForTest(memoryPreferences());
      final multi = await signedInApiContainer(
        multiTransport,
        account: stubAccountPair[0],
        others: [stubAccountPair[1]],
      );
      multi.read(muteStoreProvider);
      await multi.read(muteStoreProvider.notifier).ensureHydrated();
      await multi.read(accountStoreProvider.notifier).switchAccount('200');
      gate2.complete();
      await pollUntil(() => multi.read(muteStoreProvider).serverMigrated);
      expect(
        multi.read(muteStoreProvider).tags,
        isNot(contains('acct-a-only')),
      );
    },
  );

  test('failed local persistence rolls back state and rethrows', () async {
    final prefs = StringWriteFailingPreferences(failures: 0);
    installPreferencesForTest(prefs);
    final container = await signedInApiContainer(_MuteListApiFixture().build());
    container.read(muteStoreProvider);
    await pollUntil(() => container.read(muteStoreProvider).serverMigrated);

    prefs.failures = 1;
    await expectLater(
      container.read(muteStoreProvider.notifier).toggleTag('x'),
      throwsA(isA<StateError>()),
    );
    expect(container.read(muteStoreProvider).tags, isNot(contains('x')));
    expect(container.read(muteStoreProvider).pending, isEmpty);
  });

  group('muteHitFor', () {
    IllustEntity entity({int id = 1, int userId = 42, String tag = 'nsfw'}) {
      final json = illustJson(id)
        ..['user'] = {
          'id': userId,
          'name': 'author',
          'account': 'a',
          'profile_image_urls': <String, String>{},
        }
        ..['tags'] = [
          {'name': tag},
        ];
      return parseIllust(json);
    }

    test('work > user > tag precedence', () {
      const state = MuteState(
        tags: {'nsfw'},
        users: {42: MutedUser(userId: 42, name: 'author')},
        works: {1: MutedWork(illustId: 1)},
      );
      expect(muteHitFor(entity(), state)?.kind, MuteKind.work);
      expect(muteHitFor(entity(id: 2), state)?.kind, MuteKind.user);
      expect(muteHitFor(entity(id: 2, userId: 7), state)?.kind, MuteKind.tag);
      expect(muteHitFor(entity(id: 2, userId: 7, tag: 'ok'), state), isNull);
    });
  });

  test('C9 local block: R-18 (and R-18G) and AI switches, illusts and '
      'novels alike', () {
    for (final (xRestrict, ai, blockR18, blockAI, blocked) in [
      (1, 0, true, false, true),
      (2, 0, true, false, true),
      (1, 0, false, false, false),
      (0, 2, false, true, true),
      (0, 1, false, true, false),
      (1, 2, false, false, false),
      (0, 0, true, true, false),
    ]) {
      final illust = parseIllust(
        illustJson(1, xRestrict: xRestrict, aiType: ai),
      );
      final novel = NovelEntity.fromJson({
        ...novelJson(1),
        'x_restrict': xRestrict,
        'novel_ai_type': ai,
      });
      final reason = 'x_restrict $xRestrict, ai $ai, $blockR18/$blockAI';
      expect(
        isLocallyBlocked(illust, blockR18: blockR18, blockAI: blockAI),
        blocked,
        reason: reason,
      );
      expect(
        isNovelLocallyBlocked(novel, blockR18: blockR18, blockAI: blockAI),
        blocked,
        reason: reason,
      );
    }
  });
}
