import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parfait/core/download/download_transport.dart';
import 'package:parfait/core/network/compat/auto_image_source.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/pixiv_network_factory.dart';
import 'package:parfait/core/network/compat/policy_download_transport.dart';
import 'package:parfait/core/settings/image_mirror.dart';
import 'package:parfait_native/parfait_native.dart' as native;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';

import 'helpers/restricted_compat_support.dart';
import 'helpers/test_preferences.dart';

PixivPolicyHttpClient _imageClient(
  NetworkAccessPolicy policy, {
  Uri Function(Uri)? urlRewriter,
}) => PixivPolicyHttpClient(
  policy: policy,
  purpose: PixivDestinationPurpose.image,
  urlRewriter: urlRewriter,
);

NetworkAccessPolicy _policy({
  PixivDestinationRegistry? registry,
  required PolicyTransportOverride transportOverride,
}) {
  final policy = NetworkAccessPolicy(
    registry: registry,
    transportOverride: transportOverride,
  );
  addTearDown(policy.dispose);
  return policy;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('image mirror integration', () {
    test('extra image hosts gain image trust and nothing else', () {
      final registry = PixivDestinationRegistry(
        extraImageHosts: {'i.pixiv.cat', 's.pixiv.cat'},
      );

      expect(
        registry
            .require(
              Uri.parse('https://i.pixiv.cat/img-original/img/1_p0.jpg'),
              PixivDestinationPurpose.image,
            )
            .canonicalHost,
        'i.pixiv.cat',
      );
      for (final purpose in [
        PixivDestinationPurpose.appApi,
        PixivDestinationPurpose.oauth,
        PixivDestinationPurpose.accountsWeb,
        PixivDestinationPurpose.pixivWeb,
      ]) {
        expect(
          () =>
              registry.require(Uri.parse('https://i.pixiv.cat/v1/x'), purpose),
          throwsA(isA<PixivDestinationException>()),
          reason: 'a mirror host must never become a $purpose target',
        );
      }
      expect(
        () => registry.require(
          Uri.parse('https://unregistered.example.com/a.jpg'),
          PixivDestinationPurpose.image,
        ),
        throwsA(isA<PixivDestinationException>()),
      );
    });

    test('the factory only rewrites image-purpose requests', () async {
      final mirror = ImageMirror.of('i.pixiv.cat');
      final backend = FakeClient(body: '{}');
      final policy = _policy(
        registry: PixivDestinationRegistry(extraImageHosts: mirror.extraHosts),
        transportOverride: PolicyTransportOverride.client(backend),
      );
      final factory = PixivNetworkFactory(
        policy,
        imageUrlRewriter: mirror.rewrite,
      );

      await factory.apiClient.get(
        Uri.parse('https://app-api.pixiv.net/v1/illust/recommended'),
      );
      expect(backend.requests.single.url.host, 'app-api.pixiv.net');

      await factory
          .client(PixivDestinationPurpose.image)
          .get(Uri.parse('https://s.pximg.net/avatar/u/1.jpg'));
      expect(backend.requests.last.url.host, 's.pixiv.cat');
    });

    test('a rewritten host missing from the registry fails loudly', () async {
      final client = _imageClient(
        _policy(
          transportOverride: PolicyTransportOverride.client(FakeClient()),
        ),
        urlRewriter: ImageMirror.of('i.pixiv.cat').rewrite,
      );

      await expectLater(
        client.get(Uri.parse('https://i.pximg.net/a.jpg')),
        throwsA(isA<PixivDestinationException>()),
      );
    });

    test(
      'downloads follow the mirror and keep the rewritten prefix path',
      () async {
        final mirror = ImageMirror.of('https://proxy.example.com/pixiv');
        final backend = FakeClient(body: 'bytes');
        final policy = _policy(
          registry: PixivDestinationRegistry(
            extraImageHosts: mirror.extraHosts,
          ),
          transportOverride: PolicyTransportOverride.client(backend),
        );
        final transport = PolicyDownloadTransport(
          policy: policy,
          imageMirror: mirror,
        );
        addTearDown(transport.dispose);

        final response = await transport.open(
          Uri.parse('https://i.pximg.net/img-original/img/2_p0.jpg'),
          headers: const {},
          cancelToken: DownloadCancelToken(),
        );
        await response.stream.drain<void>();
        await response.close();

        final sent = backend.requests.single;
        expect(sent.url.host, 'proxy.example.com');
        expect(sent.url.path, '/pixiv/img-original/img/2_p0.jpg');
      },
    );
  });

  group('auto image source', () {
    NetworkAccessPolicy autoPolicy(
      http.Client Function(String host) clientFor,
    ) => _policy(
      registry: PixivDestinationRegistry(
        extraImageHosts: Set<String>.of(ImageMirror.autoCandidates),
      ),
      transportOverride: PolicyTransportOverride.delegate(
        (destination, request) =>
            clientFor(destination.canonicalHost).send(request),
      ),
    );

    test('the winner persists scoped to the network identity', () async {
      final source = AutoImageSource(preferences: SharedPreferencesAsync());
      final at = DateTime(2026, 11, 6, 12);
      await source.remember('wifi', 'i.pixiv.re', measuredAt: at);

      expect(await source.winnerFor('wifi'), (
        host: 'i.pixiv.re',
        measuredAt: at,
      ));
      expect(await source.winnerFor('cellular'), isNull);
      final reloaded = AutoImageSource(preferences: SharedPreferencesAsync());
      expect((await reloaded.winnerFor('wifi'))?.host, 'i.pixiv.re');
    });

    test('the next winner replaces a damaged record', () async {
      final preferences = SharedPreferencesAsync();
      await preferences.setString(AutoImageSource.storageKey, '{not json');
      final source = AutoImageSource(preferences: preferences);

      await source.remember('wifi', 'i.pixiv.re', measuredAt: DateTime(2026));

      expect((await source.winnerFor('wifi'))?.host, 'i.pixiv.re');
    });

    group('selection', () {
      var races = <Map<String, double>>[];
      var raced = 0;
      String? applied;
      AutoSourceSelector selector() => AutoSourceSelector(
        store: AutoImageSource(preferences: SharedPreferencesAsync()),
        race: () async {
          raced++;
          final answered = races.removeAt(0);
          final best = answered.entries.reduce(
            (a, b) => b.value > a.value ? b : a,
          );
          return AutoSourceRace(
            host: best.key,
            bps: best.value,
            answered: answered,
          );
        },
        enabled: () => true,
        current: () => applied,
        apply: (host) => applied = host,
      );
      void remembered(String identity, Object record) => unawaited(
        SharedPreferencesAsync().setString(
          AutoImageSource.storageKey,
          jsonEncode({identity: record}),
        ),
      );

      setUp(() {
        installPreferencesForTest(InMemorySharedPreferencesAsync.empty());
        raced = 0;
        applied = null;
      });

      test('no winner remembered: the race runs at once and applies; an '
          'exhausted winner races again after the throttle', () {
        fakeAsync((async) {
          races = [
            {'i.pximg.net': 50, 'i.pixiv.re': 100},
            {'i.pximg.net': 50},
          ];
          final selection = selector()..networkSeen('wifi');
          async.flushMicrotasks();
          expect((applied, raced), ('i.pixiv.re', 1));
          selection.winnerExhausted('i.pixiv.re');
          async.elapse(const Duration(seconds: 29));
          expect((applied, raced), (null, 1));
          async.elapse(const Duration(seconds: 1));
          expect((applied, raced), ('i.pximg.net', 2), reason: 'not dropped');
        });
      });

      test('a stale winner applies at once, races after the deferral and '
          'stays within 15 %', () {
        fakeAsync((async) {
          races = [
            {'i.pximg.net': 100, 'i.pixiv.re': 110},
          ];
          remembered('wifi', 'i.pximg.net');
          selector()
            ..networkSeen('wifi')
            ..networkSeen('cellular')
            ..networkSeen('wifi');
          async.elapse(const Duration(seconds: 29));
          expect((applied, raced), ('i.pximg.net', 0));
          async.elapse(const Duration(seconds: 1));
          expect((applied, raced), ('i.pximg.net', 1), reason: 'not 15 %');
          selector().networkSeen('wifi');
          async.elapse(const Duration(minutes: 5));
          expect(raced, 1);
        });
      });

      test('a race replaces a winner it beats by 15 % or that failed', () {
        for (final answered in [
          {'i.pximg.net': 100.0, 'i.pixiv.re': 118.0},
          {'i.pixiv.re': 50.0},
        ]) {
          fakeAsync((async) {
            races = [answered];
            remembered('wifi', 'i.pximg.net');
            selector().networkSeen('wifi');
            async.elapse(AutoSourceSelector.deferral);
            expect(applied, 'i.pixiv.re', reason: '$answered');
          });
        }
      });

      test('a network change drops the old network\'s pending race; a '
          'winner measured within a day applies with no race', () {
        fakeAsync((async) {
          remembered('wifi', 'i.pximg.net');
          final selection = selector()..networkSeen('wifi');
          async.flushMicrotasks();
          remembered('cellular', {
            'host': 'i.pixiv.re',
            'at': clock.hoursAgo(23).millisecondsSinceEpoch,
          });
          selection.networkSeen('cellular');
          async.elapse(const Duration(minutes: 5));
          expect((applied, raced), ('i.pixiv.re', 0));
        });
      });
    });

    test('race picks the fastest transfer, not the first response', () async {
      final big = List.filled(32 * 1024, 7);
      final policy = autoPolicy(
        (host) => switch (host) {
          'i.pximg.net' => DelayedClient(
            FakeClient(body: utf8.decode(big)),
            const Duration(milliseconds: 300),
          ),
          'i.pixiv.re' => FakeClient(body: utf8.decode(big)),
          _ => refusedClient('refused'),
        },
      );

      final result = await AutoImageSource.race(policy);
      expect(result?.host, 'i.pixiv.re');
      expect(result?.bps, isNotNull);
    });

    test(
      'race falls back to the first reachable host without a body',
      () async {
        final policy = autoPolicy(
          (host) => switch (host) {
            'i.pixiv.re' => FakeClient(body: '{}'),
            _ => refusedClient('refused'),
          },
        );

        final result = await AutoImageSource.race(policy);
        expect(result?.host, 'i.pixiv.re');
        expect(result?.bps, isNull);
      },
    );

    test('race returns null when every candidate fails', () async {
      final policy = autoPolicy((_) => refusedClient('refused'));

      expect(await AutoImageSource.race(policy), isNull);
    });

    test('a body cut off by the deadline ranks on what it delivered', () async {
      final policy = autoPolicy(
        (host) => switch (host) {
          'i.pximg.net' => StallClient(40 * 1024),
          'i.pixiv.re' => StallClient(1024),
          _ => refusedClient('refused'),
        },
      );

      final result = await AutoImageSource.race(
        policy,
        timeout: const Duration(milliseconds: 300),
      );
      expect(result?.host, 'i.pximg.net');
      expect(result?.bps, isNotNull);
    });

    test('a probe cut off below the measurable minimum loses', () async {
      final policy = autoPolicy(
        (host) =>
            host == 'i.pixiv.re' ? StallClient(1024) : refusedClient('refused'),
      );

      expect(
        await AutoImageSource.race(
          policy,
          timeout: const Duration(milliseconds: 300),
        ),
        isNull,
        reason: 'headers alone do not make a usable source',
      );
    });

    test('only a mirror host exhausting its ladder reports '
        'onImageHostExhausted', () async {
      final exhausted = <String>[];
      final policy = autoPolicy((_) => refusedClient('refused'))
        ..onImageHostExhausted = exhausted.add;
      final client = _imageClient(policy);

      for (final host in ['i.pximg.net', 'i.pixiv.re']) {
        await expectLater(
          client.get(Uri.parse('https://$host/img/a.jpg')),
          throwsA(anything),
        );
      }
      expect(exhausted, ['i.pixiv.re']);
    });
  });

  test('effectiveRouteSnapshot reports settled per-host kinds', () async {
    final policy = _policy(
      transportOverride: PolicyTransportOverride.client(FakeClient(body: '{}')),
    );
    expect(policy.effectiveRouteSnapshot(), isEmpty);

    final client = PixivPolicyHttpClient(
      policy: policy,
      purpose: PixivDestinationPurpose.appApi,
    );
    await client.get(apiUri);

    final snapshot = policy.effectiveRouteSnapshot();
    expect(snapshot.keys, contains(apiUri.host));
    expect(snapshot[apiUri.host], isNotNull);
  });

  test(
    'ParfaitPolicyHttp stream cancel after Head before listen frees native handles without unhandled errors',
    () async {
      final nativePolicy = native.policyNewWithSystem(
        configJson: jsonEncode({
          'mode': 'automatic',
          'revisionValue': 0,
          'networkIdentity': 'test',
          'echFrontHost': 'cloudflare-ech.com',
          'bootstrapNoSniEnabled': false,
          'maxDiagnosticEvents': 8,
          'imageHeadersTimeoutMs': 5000,
          'imageIdleTimeoutMs': 5000,
          'imageHeadersStallMs': 5000,
          'imageBodyStallMs': 5000,
        }),
      );
      addTearDown(() => native.policyDispose(policy: nativePolicy));
      final uncaught = <Object>[];

      await runZonedGuarded(() async {
        // 1. Cancel fires after Head arrives while body.stream has no listener.
        var sourceCancelled = false;
        var drained = 0;
        native.NativeCancelToken? capturedToken;
        final cancel = Completer<void>();
        final events = StreamController<native.PolicyStreamEventDto>(
          onCancel: () => sourceCancelled = true,
        );
        addTearDown(() {
          if (!events.isClosed) unawaited(events.close());
        });
        final responseFuture =
            native.ParfaitPolicyHttp.openPolicyStreamForTesting(
              policy: nativePolicy,
              fallbackUrl: Uri.parse('https://i.pximg.net/a.jpg'),
              isCancelled: false,
              whenCancel: cancel.future,
              onSideEffectsJson: (_) => drained++,
              mapError: (e) => StateError('mapped:${e.failureKind?.name}'),
              openEvents: (token) {
                capturedToken = token;
                return events.stream;
              },
            );
        events.add(
          const native.PolicyStreamEventDto(
            kind: native.PolicyStreamEventKindDto.head,
            statusCode: 200,
          ),
        );
        final response = await responseFuture;
        expect(response.statusCode, 200);
        expect(events.isPaused, isTrue);
        expect(sourceCancelled, isFalse);
        expect(capturedToken!.isDisposed, isFalse);

        // Cancel without ever attaching a listener to response.stream.
        cancel.complete();
        await Future<void>.delayed(Duration.zero);
        expect(sourceCancelled, isTrue);
        expect(capturedToken!.isDisposed, isTrue);
        expect(drained, 1);

        // 2. Cancel fires before Head arrives: Head never pauses or leaks.
        var preHeadCancelled = false;
        var preHeadDrained = 0;
        native.NativeCancelToken? preHeadToken;
        final preCancel = Completer<void>();
        final preEvents = StreamController<native.PolicyStreamEventDto>(
          onCancel: () => preHeadCancelled = true,
        );
        addTearDown(() {
          if (!preEvents.isClosed) unawaited(preEvents.close());
        });
        final preFuture = native.ParfaitPolicyHttp.openPolicyStreamForTesting(
          policy: nativePolicy,
          fallbackUrl: Uri.parse('https://i.pximg.net/b.jpg'),
          isCancelled: false,
          whenCancel: preCancel.future,
          onSideEffectsJson: (_) => preHeadDrained++,
          mapError: (e) => StateError('mapped:${e.failureKind?.name}'),
          openEvents: (token) {
            preHeadToken = token;
            return preEvents.stream;
          },
        );
        preCancel.complete();
        await Future<void>.delayed(Duration.zero);
        preEvents.add(
          const native.PolicyStreamEventDto(
            kind: native.PolicyStreamEventKindDto.head,
            statusCode: 200,
          ),
        );
        await expectLater(preFuture, throwsA(isA<StateError>()));
        await Future<void>.delayed(Duration.zero);
        expect(preHeadCancelled, isTrue);
        expect(preHeadToken!.isDisposed, isTrue);
        expect(preHeadDrained, 1);
      }, (error, _) => uncaught.add(error));
      expect(uncaught, isEmpty);
    },
  );
}
