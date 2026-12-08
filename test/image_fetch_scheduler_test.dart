import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/image/image_fetch_scheduler.dart';
import 'package:parfait/core/image/lane_permit_gate.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';

/// A scheduler whose `execute` is an in-memory gate: every admitted URL
/// gets a completer the test resolves explicitly, so "streaming" fetches
/// stay open exactly as long as the test wants.
class _Harness {
  _Harness({int foreground = 8, int background = 2}) {
    scheduler = ImageFetchScheduler<String>(
      foregroundSlots: foreground,
      backgroundSlots: background,
      abortable: (url) => url.startsWith('original'),
      execute: (url, flight) {
        started.add(url);
        final completer = Completer<String>();
        pending[url] = completer;
        flights.add(flight);
        return completer.future;
      },
    );
  }

  late final ImageFetchScheduler<String> scheduler;
  final started = <String>[];
  final pending = <String, Completer<String>>{};
  final flights = <ImageFlight>[];
  List<NetworkCancelSignal> get cancels => flights;

  _Capture<String> fg(int id, String url) => _Capture(
    scheduler.submit(id, url, priority: ImageFetchPriority.foreground),
  );

  _Capture<String> bg(int id, String url) => _Capture(
    scheduler.submit(id, url, priority: ImageFetchPriority.background),
  );

  void finish(String url, [String result = 'ok']) =>
      pending.remove(url)!.complete(result);

  void fail(String url, Object error) =>
      pending.remove(url)!.completeError(error);
}

/// Synchronous capture of a future's outcome. Async matchers like
/// `throwsA`/`completion` must not be used inside `fakeAsync` — the
/// framework keeps waiting on them after the zone stops pumping
/// microtasks, which hangs the test.
class _Capture<T> {
  _Capture(Future<T> future) {
    unawaited(
      future.then(
        (result) {
          value = result;
          done = true;
        },
        onError: (Object e) {
          error = e;
          done = true;
        },
      ),
    );
  }

  T? value;
  Object? error;
  var done = false;
}

void main() {
  test('requests for the same URL share one flight and one result', () {
    fakeAsync((async) {
      final h = _Harness();
      final a = h.bg(1, 'a');
      final b = h.bg(2, 'a');
      async.flushMicrotasks();
      expect(h.started, ['a']);

      h.finish('a', 'bytes');
      async.flushMicrotasks();
      expect(a.value, 'bytes');
      expect(b.value, 'bytes');
    });
  });

  test('lane caps hold; a finished transfer admits the next waiter', () {
    fakeAsync((async) {
      final h = _Harness(foreground: 2, background: 1);
      h
        ..fg(1, 'f1')
        ..fg(2, 'f2')
        ..fg(3, 'f3')
        ..bg(4, 'b1')
        ..bg(5, 'b2');
      async.flushMicrotasks();
      expect(h.started, containsAllInOrder(['f1', 'f2', 'b1']));
      expect(h.scheduler.inFlight, 3);
      expect(h.scheduler.queued, 2);

      h.finish('b1');
      async.flushMicrotasks();
      expect(h.started.last, 'b2');
      h.finish('f1');
      async.flushMicrotasks();
      expect(h.started.last, 'f3');
    });
  });

  test('a foreground interest promotes a queued background fetch', () {
    fakeAsync((async) {
      final h = _Harness(foreground: 1, background: 1);
      h
        ..bg(1, 'bg')
        ..fg(2, 'fg');
      final queued = h.bg(3, 'warm');
      async.flushMicrotasks();
      expect(h.started, isNot(contains('warm')));

      // A visible request for the same URL promotes it onto the
      // foreground lane — it overtakes other background waiters.
      h.bg(4, 'bg2');
      final visible = h.fg(5, 'warm');
      async.flushMicrotasks();
      expect(h.started, isNot(contains('warm')));

      h.finish('fg');
      async.flushMicrotasks();
      expect(h.started.last, 'warm');
      h.finish('warm');
      async.flushMicrotasks();
      expect(queued.done && visible.done, isTrue);
      // The promoted fetch is done; 'bg2' still waits behind 'bg' on the
      // background lane — it only runs once 'bg' finishes.
      h.finish('bg');
      async.flushMicrotasks();
      expect(h.started.last, 'bg2');
    });
  });

  test('a cancelled queued request drops after the grace window', () {
    fakeAsync((async) {
      final h = _Harness(foreground: 1, background: 1);
      h
        ..fg(1, 'fg')
        ..bg(2, 'bg');
      final dead = h.bg(3, 'warm');
      async.flushMicrotasks();

      // The caller fails at once when cancelled, not after the grace.
      h.scheduler.cancel(3);
      async.flushMicrotasks();
      expect(dead.error, isA<ImageFetchDropped>());
      expect(h.scheduler.queued, 1); // still holding queue position

      async.elapse(const Duration(milliseconds: 500));
      async.flushMicrotasks();
      expect(h.scheduler.queued, 0);
      expect(h.started, isNot(contains('warm')));

      // The freed queue position admits the next waiter once a lane slot
      // opens — the drop leaked nothing.
      h.bg(4, 'next');
      async.flushMicrotasks();
      expect(h.scheduler.queued, 1);
      h.finish('bg');
      async.flushMicrotasks();
      expect(h.started.last, 'next');
    });
  });

  test('a request re-submitted inside the grace keeps its place', () {
    fakeAsync((async) {
      final h = _Harness(foreground: 0, background: 1);
      h.bg(1, 'bg');
      final gone = h.bg(2, 'warm');
      async.flushMicrotasks();
      h.scheduler.cancel(2);
      async.flushMicrotasks();
      expect(gone.error, isA<ImageFetchDropped>());

      // A new interest for the same URL lands within the grace window:
      // the queued fetch lives on instead of dropping to the queue tail.
      final reborn = h.bg(3, 'warm');
      async.elapse(const Duration(milliseconds: 500));
      async.flushMicrotasks();
      expect(h.scheduler.queued, 1);

      h.finish('bg');
      async.flushMicrotasks();
      expect(h.started.last, 'warm');
      h.finish('warm');
      async.flushMicrotasks();
      expect(reborn.value, 'ok');
    });
  });

  test('a transfer already streaming is never interrupted by a cancel', () {
    fakeAsync((async) {
      final h = _Harness(foreground: 1, background: 1);
      final streaming = h.fg(1, 'fg');
      async.flushMicrotasks();
      expect(h.started, ['fg']);

      h.scheduler.cancel(1);
      async.flushMicrotasks();
      expect(streaming.error, isA<ImageFetchDropped>());
      async.elapse(const Duration(seconds: 1));
      // The flight continues to completion for the disk cache — the gate
      // is released only when the transfer ends.
      expect(h.scheduler.inFlight, 1);
      expect(h.cancels.single.isCancelled, isFalse);
      h.finish('fg');
      async.flushMicrotasks();
      expect(h.scheduler.inFlight, 0);
    });
  });

  for (final (name, leaveFirst) in [
    ('stalls, then nobody wants it', false),
    ('loses its last interest, then stalls', true),
  ]) {
    test('a streaming transfer that $name stops and admits the next '
        'waiter', () {
      fakeAsync((async) {
        final h = _Harness(foreground: 1);
        h
          ..fg(1, 'a')
          ..fg(2, 'b');
        async.flushMicrotasks();
        final flight = h.flights.single;

        if (leaveFirst) {
          h.scheduler.cancel(1);
          expect(flight.isCancelled, isFalse);
          flight.stalled(true);
        } else {
          flight.stalled(true);
          expect(flight.isCancelled, isFalse);
          h.scheduler.cancel(1);
        }
        expect(flight.isCancelled, isTrue);
        // Asked again: a fresh flight, not the ending one.
        h.fg(3, 'a');
        h.fail('a', StateError('aborted'));
        async.flushMicrotasks();
        expect(h.started, ['a', 'b']);
        h.finish('b');
        async.flushMicrotasks();
        expect(h.started, ['a', 'b', 'a']);
      });
    });
  }

  test('a stall that moved on again lets the transfer run on', () {
    fakeAsync((async) {
      final h = _Harness();
      h.fg(1, 'a');
      async.flushMicrotasks();
      final flight = h.flights.single
        ..stalled(true)
        ..stalled(false);

      h.scheduler.cancel(1);
      expect(flight.isCancelled, isFalse);
    });
  });

  test('a foreground request joining a streaming flight is seen by it', () {
    fakeAsync((async) {
      final h = _Harness();
      h.bg(1, 'a');
      async.flushMicrotasks();
      final flight = h.flights.single;
      var seen = 0;
      flight.onSeen = () => seen++;
      expect((flight.background, flight.seen), (true, false));

      h.fg(2, 'a');
      expect((seen, flight.seen), (1, true));
      h.scheduler.cancel(2);
      expect(flight.seen, isFalse);
    });
  });

  test('an original nobody wants stops; one still shared runs on', () {
    fakeAsync((async) {
      final h = _Harness();
      h
        ..fg(1, 'original')
        ..fg(2, 'original');
      async.flushMicrotasks();
      final first = h.cancels.single;

      h.scheduler.cancel(1);
      expect(first.isCancelled, isFalse);
      h.scheduler.cancel(2);
      expect(first.isCancelled, isTrue);

      // Swiped back at once: a fresh flight, not the ending one.
      final back = h.fg(3, 'original');
      h.fail('original', StateError('aborted'));
      async.flushMicrotasks();
      expect(h.started, ['original', 'original']);
      expect(h.cancels.last.isCancelled, isFalse);
      h.finish('original');
      async.flushMicrotasks();
      expect(back.value, 'ok');
      expect(h.scheduler.inFlight, 0);
    });
  });

  test('a cancel after the result is a no-op', () {
    fakeAsync((async) {
      final h = _Harness();
      final done = h.fg(1, 'a');
      async.flushMicrotasks();
      h.finish('a', 'bytes');
      async.flushMicrotasks();
      expect(done.value, 'bytes');

      // The provider cancels when its listener leaves, which may be after
      // the worker answered; the settled id must not complete twice.
      h.scheduler.cancel(1);
      async.flushMicrotasks();
      expect(done.error, isNull);

      // A later request for the URL starts a fresh flight.
      h.fg(2, 'a');
      async.flushMicrotasks();
      expect(h.started, ['a', 'a']);
    });
  });

  test('an execute error reaches every interest on the flight', () {
    fakeAsync((async) {
      final h = _Harness();
      final a = h.fg(1, 'x');
      final b = h.fg(2, 'x');
      async.flushMicrotasks();
      h.fail('x', StateError('boom'));
      async.flushMicrotasks();
      expect(a.error, isA<StateError>());
      expect(b.error, isA<StateError>());
      expect(h.scheduler.inFlight, 0);
    });
  });

  test('a queued fetch nobody wants is dropped at its turn', () {
    fakeAsync((async) {
      final h = _Harness(foreground: 0, background: 1);
      h.bg(1, 'bg');
      final dead = h.bg(2, 'warm');
      async.flushMicrotasks();
      // The caller already left; the gate must not hand it the freed slot.
      h.scheduler.cancel(2);
      async.flushMicrotasks();
      expect(dead.error, isA<ImageFetchDropped>());
      h.finish('bg');
      async.flushMicrotasks();
      expect(h.started, isNot(contains('warm')));

      h.bg(3, 'next');
      async.flushMicrotasks();
      expect(h.started.last, 'next');
    });
  });
}
