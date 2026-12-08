import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/actionqueue/action_bootstrap.dart';
import 'package:parfait/core/actionqueue/action_models.dart';
import 'package:parfait/core/actionqueue/action_store.dart';

import 'json_response.dart';

/// Shared scripted HTTP fixture for offline-queue / mutation replay tests:
/// records every request, injects per-key transport failures or HTTP statuses,
/// and optionally holds responses behind [hold] or answers GET via [getBody].
class QueuedMutationApi {
  QueuedMutationApi(this._keyOf, {this.getBody});

  final String Function(Uri url) _keyOf;
  Map<String, dynamic> Function()? getBody;

  final requests = <http.Request>[];
  final failures = <String, Object>{};
  final statuses = <String, int>{};
  Completer<void>? hold;

  http.Client build() => MockClient((request) async {
    requests.add(request);
    await hold?.future;
    final key = _keyOf(request.url);
    if (failures[key] case final failure?) throw failure;
    final status = statuses[key] ?? 200;
    if (request.method == 'GET' && getBody != null) {
      return jsonResponse(getBody!(), status);
    }
    return jsonResponse({'is_success': status == 200}, status);
  });
}

/// Drains [owner]'s queued actions across `maxAttempts` retries so permanent
/// rejection paths run through to drop/rollback.
Future<void> exhaustReplayAttempts(
  ProviderContainer container,
  ActionStore store, {
  String owner = '100',
}) async {
  final queue = container.read(actionQueueProvider);
  for (var i = 0; i < queue.maxAttempts; i++) {
    for (final row in await store.listFor(owner)) {
      if (row.status == ActionStatus.pending) {
        await store.markPending(row.id, attempt: row.attempt);
      }
    }
    await queue.drain(owner);
  }
}

/// The in-memory action store behind a database that misbehaves: with
/// [busyOnce] its first recovery fails, as a locked database did in the
/// field; while [claimGate] is set, a claim waits for it, holding a replay
/// between its row and its request.
final class FaultyActionStore implements ActionStore {
  FaultyActionStore(this._inner, {bool busyOnce = false}) : _busy = busyOnce;

  final InMemoryActionStore _inner;
  bool _busy;
  Completer<void>? claimGate;

  @override
  Future<({int reset, int dropped})> recoverInterrupted() async {
    if (!_busy) return _inner.recoverInterrupted();
    _busy = false;
    throw StateError('database is locked');
  }

  @override
  Future<bool> markRunning(int id) async {
    await claimGate?.future;
    return _inner.markRunning(id);
  }

  @override
  Future<int> enqueue(StoredAction draft) => _inner.enqueue(draft);
  @override
  Future<StoredAction?> nextReady(String owner, int nowMs) =>
      _inner.nextReady(owner, nowMs);
  @override
  Future<void> markPending(int id, {int? attempt, int? nextAttemptAtMs}) =>
      _inner.markPending(
        id,
        attempt: attempt,
        nextAttemptAtMs: nextAttemptAtMs,
      );
  @override
  Future<void> markFailed(int id) => _inner.markFailed(id);
  @override
  Future<void> delete(int id) => _inner.delete(id);
  @override
  Future<bool> deletePending(String owner, String dedupeKey) =>
      _inner.deletePending(owner, dedupeKey);
  @override
  Future<int?> nextPendingAt(String owner) => _inner.nextPendingAt(owner);
  @override
  Future<List<StoredAction>> listFor(String owner) => _inner.listFor(owner);
  @override
  Future<int> countPending(String owner) => _inner.countPending(owner);
  @override
  Future<int> clearNonRunning(String owner) => _inner.clearNonRunning(owner);
  @override
  Future<void> clearAccount(String owner) => _inner.clearAccount(owner);
}
