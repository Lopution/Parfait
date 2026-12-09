import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parfait/core/image/image_worker.dart';
import 'package:parfait/core/network/compat/image_route_discovery.dart';
import 'package:parfait/core/network/compat/image_route_score_store.dart';
import 'package:parfait/core/network/compat/image_route_scores.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_fast_route_store.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/pixiv_network_factory.dart';
import 'package:parfait/core/network/compat/proven_origins.dart';
import 'package:parfait_native/parfait_native.dart' as native;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';

import 'helpers/image_network.dart';
import 'helpers/restricted_compat_support.dart';
import 'helpers/test_preferences.dart';
import 'helpers/waits.dart';

/// An origin whose image answers 200 and then breaks off mid-body.
class _BrokenBody extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(_body(), 200);

  static Stream<List<int>> _body() async* {
    yield Uint8List(1024);
    throw const SocketException('reset');
  }
}

/// An origin that answers [statuses] in turn, then 503.
class _Statuses extends http.BaseClient {
  _Statuses(this.statuses);

  final List<int> statuses;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        Stream.value(utf8.encode('jpg')),
        statuses.isEmpty ? 503 : statuses.removeAt(0),
      );
}

final _lax1 = InternetAddress('104.18.10.118');
final _lax2 = InternetAddress('104.18.11.118');
final _seed = ImageRouteDiscovery.seedFront;
final _thumbnail = Uri.parse('https://i.pximg.net/c/250x250/img-master/a.jpg');

ImageRouteScore _score(double cost, {double weight = 3, double failed = 0}) =>
    ImageRouteScore(
      cost: cost,
      weight: weight,
      failureShare: failed,
      at: DateTime(2026, 11, 4),
    );

native.NativeImagePipeline _openPipeline() =>
    openTestNativePipeline(testTempDir('parfait-disc-')).$2;

List<InternetAddress> _samplePrefixes(
  native.NativeImagePipeline pipeline,
  int seed,
  int count, {
  Set<String> exclude = const {},
}) => [
  for (final raw
      in (pipelineSync(pipeline, 'sample_cloudflare_prefixes', {
                'seed': seed,
                'count': count,
                'exclude': exclude.toList(),
              })['addresses']!
              as List)
          .cast<String>())
    InternetAddress(raw),
];

Map<String, Object?> _scoresJson(Map<String, ImageRouteScore> scores) => {
  for (final MapEntry(:key, :value) in scores.entries) key: value.toJson(),
};

Future<PixivFastRouteStore> _seededOriginStore(ProvenOrigins origins) async {
  installPreferencesForTest(InMemorySharedPreferencesAsync.empty());
  final store = PixivFastRouteStore(preferences: SharedPreferencesAsync());
  store.proveOrigins(origins);
  await pumpEventQueue();
  return PixivFastRouteStore(preferences: SharedPreferencesAsync());
}

void main() {
  test('the sample spreads over Cloudflare\'s prefixes by size', () {
    final pipeline = _openPipeline();
    final allPrefixes =
        (native.ParfaitImagePipelineBridge.controlSync(
                  pipeline,
                  'cloudflare_prefixes',
                )['all']!
                as List)
            .cast<String>();
    final prefixes = [
      for (final prefix in allPrefixes)
        (
          ByteData.sublistView(
            InternetAddress(prefix.split('/').first).rawAddress,
          ).getUint32(0),
          1 << (32 - int.parse(prefix.split('/').last)),
        ),
    ];
    int prefixOf(InternetAddress address) {
      final value = ByteData.sublistView(address.rawAddress).getUint32(0);
      return prefixes.indexWhere(
        (prefix) => value > prefix.$1 && value < prefix.$1 + prefix.$2 - 1,
      );
    }

    final eight = _samplePrefixes(pipeline, 1, 8, exclude: {_seed.address});
    expect(eight.map((a) => a.address).toSet(), hasLength(8));
    expect(eight.map(prefixOf), everyElement(isNonNegative));

    final many = _samplePrefixes(pipeline, 2, 3000);
    expect(many.map(prefixOf), everyElement(isNonNegative));
    // The two /13s are 69 % of the addresses.
    final inThirteens = many
        .where((a) => {11, 13}.contains(prefixOf(a)))
        .length;
    expect(inThirteens / many.length, inInclusiveRange(0.64, 0.74));

    final excluded = _samplePrefixes(pipeline, 1, 8).first;
    expect(
      _samplePrefixes(
        pipeline,
        1,
        8,
        exclude: {excluded.address},
      ).map((a) => a.address),
      isNot(contains(excluded.address)),
    );
  });

  group('a run is due', () {
    final at = DateTime(2026, 11, 4, 12);
    final ran = ImageRouteDiscovery.initial.copyWith(
      lastRunAt: at.subtract(const Duration(hours: 6)),
    );
    for (final (name, state, loads, scores, due) in [
      (
        'after 20 loads on a new network',
        ImageRouteDiscovery.initial,
        20,
        <String, ImageRouteScore>{},
        true,
      ),
      (
        'not after 19',
        ImageRouteDiscovery.initial,
        19,
        <String, ImageRouteScore>{},
        false,
      ),
      (
        'when Cloudflare costs 1.5 times the origin',
        ran,
        0,
        {'ech:1.1.1.1': _score(3), 'origin': _score(2)},
        true,
      ),
      (
        'not at 1.4 times',
        ran,
        0,
        {'ech:1.1.1.1': _score(2.8), 'origin': _score(2)},
        false,
      ),
      (
        'when one front is bad and another fails 40 %',
        ran,
        0,
        {
          'ech:1.1.1.1': _score(3),
          'ech:1.1.1.2': _score(1, failed: 0.4),
          'origin': _score(2),
        },
        true,
      ),
      (
        'not when the failing one has less than two loads',
        ran,
        0,
        {
          'ech:1.1.1.1': _score(3),
          'ech:1.1.1.2': _score(1, weight: 1.5, failed: 0.4),
          'origin': _score(2),
        },
        false,
      ),
      (
        'when Cloudflare fails before any run',
        ImageRouteDiscovery.initial,
        3,
        {'ech:1.1.1.1': _score(12, failed: 1)},
        true,
      ),
      (
        'not within 6 hours of the last run',
        ran.copyWith(lastRunAt: at.subtract(const Duration(hours: 5))),
        0,
        {'ech:1.1.1.1': _score(3), 'origin': _score(2)},
        false,
      ),
      (
        'not within 12 hours after a run that kept nothing',
        ran.copyWith(fruitless: 1),
        0,
        {'ech:1.1.1.1': _score(3), 'origin': _score(2)},
        false,
      ),
      (
        'not when Cloudflare has no sample',
        ran,
        0,
        {'origin': _score(2)},
        false,
      ),
    ]) {
      test(name, () {
        expect(
          pipelineSync(_openPipeline(), 'front_discovery_due', {
            'discovery': state.toJson(),
            'loads': loads,
            'scores': _scoresJson(scores),
            'nowMs': at.millisecondsSinceEpoch,
          })['due'],
          due,
        );
      });
    }
  });

  test('a front worse than the best other for a day is dropped; a better '
      'sample starts the day again', () {
    final pipeline = _openPipeline();
    List<ExtraFront>? judge(
      List<ExtraFront> fronts,
      Map<String, ImageRouteScore> scores,
      DateTime now,
    ) {
      final raw = pipelineSync(pipeline, 'front_discovery_judge', {
        'fronts': [for (final f in fronts) f.toJson()],
        'scores': _scoresJson(scores),
        'nowMs': now.millisecondsSinceEpoch,
      })['fronts'];
      return raw == null
          ? null
          : [for (final item in raw as List) ExtraFront.fromJson(item)!];
    }

    final start = DateTime(2026, 11, 4);
    final front = ExtraFront(_seed, at: DateTime(2026, 11, 1));
    final worse = {echCandidate(_seed): _score(3), 'origin': _score(2)};
    final better = {echCandidate(_seed): _score(2.5), 'origin': _score(2)};

    var fronts = judge([front], worse, start)!;
    expect(fronts.single.worseSince, start);
    final later = start.add(const Duration(hours: 23));
    expect(judge(fronts, worse, later), isNull);
    fronts = judge(fronts, better, later)!;
    expect(fronts.single.worseSince, isNull);
    fronts = judge(fronts, worse, later)!;
    expect(judge(fronts, worse, later.add(const Duration(days: 1))), isEmpty);
    // Without a sample, or alone, it stays.
    expect(judge([front], {'origin': _score(2)}, start), isNull);
    expect(judge([front], {echCandidate(_seed): _score(9)}, start), isNull);
  });

  test('a run keeps the two fronts that beat the hints or add a colo, '
      'rejects the 403, refused, colourless and slow ones, and only that '
      'network routes through them; labels are read again a day on', () async {
    final pipeline = _openPipeline();
    const probes = 8;
    final addresses = _samplePrefixes(
      pipeline,
      3,
      probes,
      exclude: {_seed.address},
    );
    final startMs = DateTime.utc(2026, 11, 4, 12).millisecondsSinceEpoch;
    final frontSpecs = <String, Object?>{
      _lax1.address: {'colo': 'LAX', 'status': 200, 'headersMs': 0},
      _lax2.address: {'colo': 'LAX', 'status': 200, 'headersMs': 0},
      _seed.address: {'colo': 'HKG', 'status': 200, 'headersMs': 0},
      // Beats the hints.
      addresses[0].address: {'colo': 'HKG', 'status': 200, 'headersMs': 0},
      // A new colo, a little slower than the best hint.
      addresses[1].address: {'colo': 'SJC', 'status': 200, 'headersMs': 8000},
      addresses[2].address: {'colo': 'HKG', 'status': 403, 'headersMs': 0},
      addresses[3].address: {'refused': true},
      // A colo the hints use, not a fifth better than best (~9.8).
      addresses[4].address: {'colo': 'LAX', 'status': 200, 'headersMs': 8000},
      addresses[5].address: {'colo': null, 'status': 200, 'headersMs': 0},
      addresses[6].address: {'colo': 'LAX', 'status': 200, 'headersMs': 9000},
      addresses[7].address: {'colo': 'NRT', 'timeout': true},
    };
    final initialScores = {
      echCandidate(_lax1): _score(9.8, weight: 4, failed: 0.8),
      echCandidate(_lax2): _score(12, weight: 3, failed: 1),
      echCandidate(_seed): _score(12, weight: 3, failed: 1),
    };

    // Busy: while a visible image is running, discovery does not probe.
    final busy = await native.ParfaitImagePipelineBridge.controlAsync(
      pipeline,
      'simulate_front_discovery',
      {
        'seed': 3,
        'identity': 'unicom',
        'probeUrl': _thumbnail.toString(),
        'nowMs': startMs,
        'namedFronts': [_lax1.address, _lax2.address],
        'fronts': frontSpecs,
        'scores': _scoresJson(initialScores),
        'steps': [
          {'kind': 'set_idle', 'idle': false},
          {'kind': 'sample', 'candidate': echCandidate(_lax1), 'failed': true},
          {'kind': 'settle'},
        ],
      },
    );
    final busyPaths = (busy['paths']! as Map).cast<String, Object?>();
    for (final address in addresses) {
      expect(busyPaths[address.address], isNull);
    }

    // Idle: runs discovery, keeps best two, rejects unfit four, re-reads colo
    // a day later, and isolates per network identity.
    final dayLaterMs = startMs + const Duration(days: 1).inMilliseconds;
    final run = await native.ParfaitImagePipelineBridge.controlAsync(
      pipeline,
      'simulate_front_discovery',
      {
        'seed': 3,
        'identity': 'unicom',
        'probeUrl': _thumbnail.toString(),
        'nowMs': startMs,
        'namedFronts': [_lax1.address, _lax2.address],
        'fronts': frontSpecs,
        'scores': _scoresJson(initialScores),
        'steps': [
          {'kind': 'set_idle', 'idle': true},
          {'kind': 'sample', 'candidate': echCandidate(_lax1), 'failed': true},
          {'kind': 'sample', 'candidate': echCandidate(_lax2), 'failed': true},
          {'kind': 'sample', 'candidate': echCandidate(_seed), 'failed': true},
          {'kind': 'settle'},
          {'kind': 'set_now', 'nowMs': dayLaterMs},
          {'kind': 'sample', 'candidate': echCandidate(_lax1), 'failed': true},
          {'kind': 'settle'},
          {'kind': 'set_identity', 'identity': 'telecom'},
        ],
      },
    );

    final paths = (run['paths']! as Map).cast<String, List<Object?>>();
    expect(paths[addresses[0].address], ['/cdn-cgi/trace', _thumbnail.path]);

    final updates = (run['updates']! as List).cast<Map<Object?, Object?>>();
    final stateUpdate = updates.firstWhere(
      (u) => (u['discovery']! as Map)['lastRunAt'] != null,
    );
    expect(stateUpdate['identity'], 'unicom');
    final state = ImageRouteDiscovery.fromJson(stateUpdate['discovery']);
    expect(state.fronts.map((f) => f.address.address), [
      addresses[0].address,
      addresses[1].address,
    ]);
    expect(state.rejected.keys.toSet(), {
      for (final i in [2, 3, 5, 7]) addresses[i].address,
    });
    expect(state.lastRunAt, isNotNull);
    expect(state.fruitless, 0);
    expect(
      {
        for (final MapEntry(:key, :value) in state.colos.entries)
          key: value.colo,
      },
      {
        _lax1.address: 'LAX',
        _lax2.address: 'LAX',
        _seed.address: 'HKG',
        addresses[0].address: 'HKG',
        addresses[1].address: 'SJC',
      },
    );

    // A day on, _lax1's colo label was read again.
    expect(
      paths[_lax1.address]!.where((p) => p == '/cdn-cgi/trace'),
      hasLength(2),
    );

    // Switching network identity resets discovery to the seed front.
    final telecomState = ImageRouteDiscovery.fromJson(run['discovery']);
    expect(telecomState.fronts.map((f) => f.address.address), [_seed.address]);

    // Seeding the discovered fronts onto a real policy surfaces their colos.
    installPreferencesForTest(InMemorySharedPreferencesAsync.empty());
    final store = ImageRouteScoreStore(preferences: SharedPreferencesAsync());
    store.discovered('unicom', state);
    await store.flush();
    final sent = <String>[];
    final probePolicy = NetworkAccessPolicy(
      revision: const NetworkRevision(0, networkIdentity: 'unicom'),
      imageRouteScoreStore: store,
      resolver: FakeEchResolver(
        [InternetAddress('1.2.3.80')],
        frontAddresses: [_lax1, _lax2],
      ),
      clientFactory: (route, _, _) => RouteLogClient(
        route,
        sent,
        route.address == addresses[0]
            ? FakeClient()
            : FakeClient(failure: const SocketException('refused')),
      ),
    );
    addTearDown(probePolicy.dispose);
    await pumpEventQueue();
    final resp = await PixivPolicyHttpClient(
      policy: probePolicy,
      purpose: PixivDestinationPurpose.image,
    ).send(ImageRequest('GET', _thumbnail));
    await resp.stream.drain<void>();
    expect(sent, contains(addresses[0].address));
    expect(
      probePolicy.imageRouteStandings().map((s) => s.colo),
      containsAll(['LAX', 'HKG']),
    );
  });

  test('the worker sends its discoveries home, and a config sent before '
      'the main isolate heard of one does not undo it', () async {
    installPreferencesForTest(InMemorySharedPreferencesAsync.empty());
    final store = ImageRouteScoreStore(preferences: SharedPreferencesAsync());
    final mine = ImageRouteDiscovery(
      fronts: [ExtraFront(InternetAddress('104.16.1.2'), at: DateTime(2026))],
      colos: {'104.16.1.2': FrontColo('HKG', at: DateTime(2026))},
    );
    final roundTripped = ImageRouteDiscovery.fromJson(
      jsonDecode(jsonEncode(mine.toJson())),
    );
    expect(roundTripped.fronts.single.address.address, '104.16.1.2');

    store.discovered('unicom', roundTripped);
    await store.flush();

    final (policy, pipeline) = openTestNativePipeline(
      testTempDir('parfait-reseed-'),
      mode: NetworkMode.automatic,
      config: ImageWorkerConfig(
        imageSource: 'i.pximg.net',
        mode: 'automatic',
        networkIdentity: 'unicom',
        echFrontHost: 'cloudflare-ech.com',
        deferredCacheScan: false,
        routeDiscovery: roundTripped,
      ),
    );
    native.ParfaitImagePipelineBridge.controlSync(
      pipeline,
      'reseed_discovery',
      {
        'networkIdentity': 'cafe',
        'discovery': ImageRouteDiscovery.initial.toJson(),
      },
    );
    expect(
      (await store.discoveryFor('unicom'))!.fronts.single.address.address,
      '104.16.1.2',
    );
    expect(await store.discoveryFor('cafe'), isNull);
    expect(policy.revision.networkIdentity, 'unicom');
  });

  test('a discovery survives a restart and seeds a new worker\'s '
      'candidates', () async {
    installPreferencesForTest(InMemorySharedPreferencesAsync.empty());
    final kept = InternetAddress('104.16.1.2');
    final store = ImageRouteScoreStore(preferences: SharedPreferencesAsync());
    store.discovered(
      'unicom',
      ImageRouteDiscovery(
        fronts: [ExtraFront(kept, at: DateTime(2026, 11, 4))],
        lastRunAt: DateTime(2026, 11, 4),
        colos: {kept.address: FrontColo('HKG', at: DateTime(2026, 11, 4))},
      ),
    );
    await store.flush();

    final restarted = ImageRouteScoreStore(
      preferences: SharedPreferencesAsync(),
    );
    final loadedDiscovery = await restarted.discoveryFor('unicom');
    final configJson = ImageWorkerConfig(
      imageSource: 'i.pximg.net',
      mode: 'automatic',
      networkIdentity: 'unicom',
      echFrontHost: 'cloudflare-ech.com',
      dohEndpoints: const [],
      bootstrapNoSniEnabled: false,
      routeDiscovery: loadedDiscovery,
    ).toNativeConfigJson('/tmp/cache');
    expect(
      ImageRouteDiscovery.fromJson(
        configJson['initialDiscovery'],
      ).fronts.single.address.address,
      kept.address,
    );
    expect(await restarted.discoveryFor('cafe'), isNull);

    final sent = <String>[];
    final policy = NetworkAccessPolicy(
      revision: const NetworkRevision(0, networkIdentity: 'unicom'),
      imageRouteScoreStore: restarted,
      resolver: FakeEchResolver(
        [InternetAddress('1.2.3.80')],
        frontAddresses: [_lax1, _lax2],
      ),
      clientFactory: (route, _, _) => RouteLogClient(
        route,
        sent,
        route.address == kept
            ? FakeClient()
            : FakeClient(failure: const SocketException('refused')),
      ),
    );
    addTearDown(policy.dispose);
    await pumpEventQueue();
    expect(policy.imageRouteDiscovery.lastRunAt, DateTime(2026, 11, 4));

    final response = await PixivPolicyHttpClient(
      policy: policy,
      purpose: PixivDestinationPurpose.image,
    ).send(ImageRequest('GET', _thumbnail));
    await response.stream.drain<void>();
    // The kept front took the seed's place.
    expect(sent, [_lax1.address, _lax2.address, kept.address]);
  });

  group('origin refresh', () {
    final served = InternetAddress('210.140.139.200');
    final refused = InternetAddress('210.140.139.201');
    final forbidden = InternetAddress('210.140.139.202');
    final builtIn = PixivFastRouteStore.originAddresses.first;
    final nowMs = DateTime.utc(2026, 11, 4, 12).millisecondsSinceEpoch;
    List<Map<String, Object?>> mkSteps(List<Object> raw) => [
      for (final s in raw)
        s is String ? {'kind': s} : s as Map<String, Object?>,
    ];
    Future<List<Map<Object?, Object?>>> runOriginSim(
      List<InternetAddress> resolved,
      List<InternetAddress> ok,
      List<Object> steps,
    ) async {
      final sim = await pipelineAsync(
        _openPipeline(),
        'simulate_origin_refresh',
        {
          'nowMs': nowMs,
          'resolved': [for (final a in resolved) a.address],
          'okIps': [for (final a in ok) a.address],
          'steps': mkSteps(steps),
        },
      );
      return (sim['snapshots']! as List).cast<Map<Object?, Object?>>();
    }

    test('it keeps the address DNS names that serves an image, ignores '
        'those that do not, and asks once a day', () async {
      installPreferencesForTest(InMemorySharedPreferencesAsync.empty());
      final store = PixivFastRouteStore(preferences: SharedPreferencesAsync());
      final snaps = await runOriginSim(
        [builtIn, served, refused, forbidden],
        [served],
        [
          {'kind': 'set_idle', 'idle': false},
          'note_sample',
          'settle',
          'snapshot',
          {'kind': 'set_idle', 'idle': true},
          'note_sample',
          'note_sample',
          'settle',
          'snapshot',
          'recreate',
          'note_sample',
          'settle',
          'snapshot',
        ],
      );
      expect(snaps[0]['resolveCalls'], 0, reason: 'a visible image waits');
      expect(snaps[1]['resolveCalls'], 1);
      expect(
        snaps[1]['probed'],
        [served, refused, forbidden].map((a) => a.address),
      );
      store.proveOrigins(ProvenOrigins.fromJson(snaps[1]['saved'])!);
      await pumpEventQueue();
      final restarted = PixivFastRouteStore(
        preferences: SharedPreferencesAsync(),
      );
      expect(
        (await restarted.provenOrigins())!.addresses.map((a) => a.address),
        [served.address],
      );
      expect(snaps[2]['resolveCalls'], 1);
    });

    test('a visible image arriving mid-refresh stops it before the next '
        'probe; the next idle sample probes the rest of the same DNS '
        'answer', () async {
      installPreferencesForTest(InMemorySharedPreferencesAsync.empty());
      final store = PixivFastRouteStore(preferences: SharedPreferencesAsync());
      final second = InternetAddress('210.140.139.203');
      final snaps = await runOriginSim([served, second], [served, second], [
        {'kind': 'set_idle', 'idle': true},
        {'kind': 'pause_after_probes', 'pauseAfterProbes': 1},
        'note_sample',
        'settle',
        'snapshot',
        {'kind': 'pause_after_probes', 'pauseAfterProbes': null},
        {'kind': 'set_idle', 'idle': true},
        'note_sample',
        'settle',
        'snapshot',
      ]);
      expect(snaps[0]['probed'], [served.address]);
      expect(
        ProvenOrigins.fromJson(
          snaps[0]['saved'],
        )!.addresses.map((a) => a.address),
        [served.address],
      );
      expect(snaps[1]['probed'], [served.address, second.address]);
      expect(snaps[1]['resolveCalls'], 1);
      store.proveOrigins(ProvenOrigins.fromJson(snaps[1]['saved'])!);
      await pumpEventQueue();
      final loaded = (await store.provenOrigins())!;
      expect(loaded.addresses.map((a) => a.address), [
        served.address,
        second.address,
      ]);
      expect(loaded.refreshedAt.year, isNot(1970));
    });

    for (final (failure, origin) in <(String, http.Client Function())>[
      ('is refused', () => FakeClient(failure: const SocketException('x'))),
      ('breaks off its body', _BrokenBody.new),
      ('answers 503', () => FakeClient(statusCode: 503, body: '')),
    ]) {
      test(
        'a proven address from a new worker\'s config is tried after the '
        'last served one, and is skipped once it $failure three loads in '
        'a row, even after an origin refresh; a built-in one never is',
        () async {
          final originsCfg = ProvenOrigins([
            served,
          ], refreshedAt: DateTime(2026, 11, 4));
          final nativeJson = ImageWorkerConfig(
            imageSource: 'i.pximg.net',
            mode: 'automatic',
            networkIdentity: 'unicom',
            echFrontHost: 'cloudflare-ech.com',
            dohEndpoints: const [],
            bootstrapNoSniEnabled: true,
            provenOrigins: originsCfg,
          ).toNativeConfigJson('/tmp/cache');
          final restoredOrigins = ProvenOrigins.fromJson(
            jsonDecode(jsonEncode(nativeJson['initialProvenOrigins'])),
          )!;
          final store = await _seededOriginStore(restoredOrigins);

          final sent = <String>[];
          final policy = NetworkAccessPolicy(
            resolver: FakeResolver([InternetAddress('1.2.3.4')]),
            bootstrapNoSniEnabled: true,
            fastRouteStore: store,
            clientFactory: (route, _, _) => RouteLogClient(
              route,
              sent,
              route.kind == NetworkRouteKind.bootstrapNoSni
                  ? origin()
                  : FakeClient(failure: const SocketException('refused')),
            ),
          );
          final client = PixivPolicyHttpClient(
            policy: policy,
            purpose: PixivDestinationPurpose.image,
          );
          addTearDown(policy.dispose);
          await pumpEventQueue();
          Future<void> load() async {
            final status = await client
                .get(_thumbnail)
                .then((r) => r.statusCode, onError: (Object _) => 0);
            expect(status, isNot(200));
          }

          final book = PixivFastRouteStore.originAddresses.length + 1;
          // Three turns of the book, then one without the skipped address.
          for (var i = 0; i < 4 * book - 1; i++) {
            await load();
          }
          final origins = sent.where((a) => a.startsWith('210.140.139.'));
          final bootstrap =
              PixivFastRouteStore.bootstrap['i.pximg.net']!.address;
          expect(origins.take(2), [bootstrap, served.address]);
          expect(origins.where((a) => a == served.address), hasLength(3));
          expect(origins.where((a) => a == bootstrap), hasLength(4));

          // An origin refresh that ends in the same addresses does not bring
          // the skipped one back.
          policy.rememberProvenOrigins(
            ProvenOrigins([served], refreshedAt: DateTime(2026, 11, 5)),
          );
          for (var i = 0; i < book; i++) {
            await load();
          }
          expect(sent.where((a) => a == served.address), hasLength(3));
        },
      );
    }

    test('a whole image from a proven address between its failures starts '
        'its count again', () async {
      final statuses = [503, 503, 200];
      final store = await _seededOriginStore(
        ProvenOrigins([served], refreshedAt: DateTime(2026, 11, 4)),
      );
      final sent = <String>[];
      final policy = NetworkAccessPolicy(
        resolver: FakeResolver([InternetAddress('1.2.3.4')]),
        bootstrapNoSniEnabled: true,
        fastRouteStore: store,
        clientFactory: (route, _, _) => RouteLogClient(
          route,
          sent,
          route.kind != NetworkRouteKind.bootstrapNoSni
              ? FakeClient(failure: const SocketException('refused'))
              : route.address == served
              ? _Statuses(statuses)
              : FakeClient(statusCode: 503, body: ''),
        ),
      );
      final client = PixivPolicyHttpClient(
        policy: policy,
        purpose: PixivDestinationPurpose.image,
      );
      addTearDown(policy.dispose);
      await pumpEventQueue();
      final book = PixivFastRouteStore.originAddresses.length + 1;
      for (var i = 0; i < 8 * book; i++) {
        await client.get(_thumbnail);
      }
      // Two failures, a whole image, then three more before the skip.
      expect(sent.where((a) => a == served.address), hasLength(6));
    });

    test('the worker sends its proven origins home, and a config sent '
        'before the main isolate heard of them does not undo them', () async {
      installPreferencesForTest(InMemorySharedPreferencesAsync.empty());
      final store = PixivFastRouteStore(preferences: SharedPreferencesAsync());
      final mine = ProvenOrigins([served], refreshedAt: DateTime(2026, 11, 4));
      final roundTripped = ProvenOrigins.fromJson(
        jsonDecode(jsonEncode(mine.toJson())),
      )!;
      store.proveOrigins(roundTripped);
      await pumpEventQueue();

      final pipeline = _openPipeline();
      native.ParfaitImagePipelineBridge.controlSync(
        pipeline,
        'reseed_proven_origins',
        {'origins': roundTripped.toJson()},
      );
      expect(roundTripped.addresses.single.address, served.address);
      expect((await store.provenOrigins())!.addresses.single, served);
    });
  });
}
