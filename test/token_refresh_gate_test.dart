import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/auth/token_refresh_gate.dart';

Future<RefreshOutcome> _refresh(
  TokenRefreshGate gate,
  Future<RefreshOutcome> Function() perform, {
  String accountId = '100',
  String stale = 'old',
  String? current,
}) => gate.refresh(
  accountId: accountId,
  staleToken: stale,
  currentToken: current ?? stale,
  perform: perform,
);

void main() {
  test('20 concurrent callers share exactly one refresh per account', () async {
    final gate = TokenRefreshGate();
    var performCalls = 0;
    final completer = Completer<void>();

    Future<RefreshOutcome> perform() async {
      performCalls += 1;
      await completer.future;
      return const Refreshed('new-token');
    }

    // The first caller starts the refresh; everyone else joins it.
    final futures = [
      for (var i = 0; i < 20; i++)
        i == 0
            ? _refresh(gate, perform, stale: 'old-token')
            : Future<void>.delayed(Duration.zero).then(
                (_) => _refresh(
                  gate,
                  () async => fail('must join the in-flight refresh'),
                  stale: 'old-token',
                ),
              ),
    ];

    await Future<void>.delayed(Duration.zero);
    completer.complete();
    final outcomes = await futures.wait;

    expect(performCalls, 1);
    for (final outcome in outcomes) {
      expect(outcome, isA<Refreshed>());
      expect((outcome as Refreshed).accessToken, 'new-token');
    }
  });

  test(
    'a caller whose token is already fresh never triggers a refresh',
    () async {
      final gate = TokenRefreshGate();
      final outcome = await _refresh(
        gate,
        () async => fail('must not refresh'),
        stale: 'stale-token',
        current: 'current-token',
      );
      expect(outcome, isA<AlreadyRefreshed>());
      expect((outcome as AlreadyRefreshed).accessToken, 'current-token');
    },
  );

  test('different accounts refresh independently', () async {
    final gate = TokenRefreshGate();
    final release = Completer<void>();
    var calls = 0;

    Future<RefreshOutcome> perform() async {
      final index = ++calls;
      await release.future;
      return Refreshed('new-$index');
    }

    final first = _refresh(gate, perform, accountId: '100', stale: 'old-1');
    final second = _refresh(gate, perform, accountId: '200', stale: 'old-2');

    await Future<void>.delayed(Duration.zero);
    expect(gate.isRefreshing, isTrue);
    release.complete();

    expect((await first as Refreshed).accessToken, 'new-1');
    expect((await second as Refreshed).accessToken, 'new-2');
    expect(calls, 2);
  });

  test('a failed refresh is shared by all waiting callers', () async {
    final gate = TokenRefreshGate();
    final error = Exception('invalid grant');
    final outcomes = await [
      for (var i = 0; i < 5; i++)
        _refresh(gate, () async => RefreshFailed(error)),
    ].wait;
    for (final outcome in outcomes) {
      expect((outcome as RefreshFailed).error, same(error));
    }
  });

  test('gate allows a new refresh after the previous one completed', () async {
    final gate = TokenRefreshGate();
    var calls = 0;
    Future<RefreshOutcome> perform() async => Refreshed('new-${++calls}');

    final first = await _refresh(gate, perform);
    final second = await _refresh(gate, perform);

    expect(calls, 2);
    expect((first as Refreshed).accessToken, 'new-1');
    expect((second as Refreshed).accessToken, 'new-2');
  });

  test('a throwing refresh reaches every caller and frees the slot', () async {
    final gate = TokenRefreshGate();
    final release = Completer<RefreshOutcome>();
    var calls = 0;
    Future<RefreshOutcome> perform() =>
        ++calls == 1 ? release.future : Future.value(const Refreshed('new'));

    final callers = [for (var i = 0; i < 3; i++) _refresh(gate, perform)];
    release.completeError(StateError('network down'));
    for (final caller in callers) {
      await expectLater(caller, throwsA(isA<StateError>()));
    }
    expect(gate.isRefreshing, isFalse);

    final retry = await _refresh(gate, perform);
    expect(calls, 2);
    expect((retry as Refreshed).accessToken, 'new');
  });
}
