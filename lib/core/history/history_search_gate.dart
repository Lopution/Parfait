/// Single-flight gate for interactive local history searches.
library;

import 'dart:async';

import 'history_models.dart';

/// Keeps at most one active SQLite search scan and one latest pending scan per
/// account, resolving superseded unstarted callers with the latest result.
final class HistorySearchGate {
  bool _running = false;
  Future<HistoryPageResult> Function()? _pendingRun;
  final List<Completer<HistoryPageResult>> _pendingCompleters = [];

  Future<HistoryPageResult> run(
    Future<HistoryPageResult> Function() task, {
    required void Function() onIdle,
  }) {
    final completer = Completer<HistoryPageResult>();
    if (!_running) {
      _running = true;
      unawaited(_execute(task, [completer], onIdle));
      return completer.future;
    }
    _pendingRun = task;
    _pendingCompleters.add(completer);
    return completer.future;
  }

  Future<void> _execute(
    Future<HistoryPageResult> Function() task,
    List<Completer<HistoryPageResult>> completers,
    void Function() onIdle,
  ) async {
    try {
      final result = await task();
      for (final c in completers) {
        c.complete(result);
      }
    } on Object catch (error, stackTrace) {
      for (final c in completers) {
        c.completeError(error, stackTrace);
      }
    }
    final nextRun = _pendingRun;
    if (nextRun != null) {
      final nextCompleters = List<Completer<HistoryPageResult>>.of(
        _pendingCompleters,
      );
      _pendingRun = null;
      _pendingCompleters.clear();
      unawaited(_execute(nextRun, nextCompleters, onIdle));
    } else {
      _running = false;
      onIdle();
    }
  }
}
