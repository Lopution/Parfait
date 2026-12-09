import 'dart:async';

import 'package:meta/meta.dart';

/// Forwarding `StreamSubscription<List<int>>` base without a `StreamController`
/// pass-through (which stalls under `testWidgets` FakeAsync loops). Holds its
/// own listener handlers so `asFuture`/`onError` attached after `listen` still
/// see synthetic errors (idle timeouts, superseding hedges).
abstract class ForwardingByteSubscription
    implements StreamSubscription<List<int>> {
  ForwardingByteSubscription({
    required void Function(List<int> event)? onData,
    required Function? onError,
    required void Function()? onDone,
    required this.cancelOnError,
  }) : _onData = onData,
       _onError = onError,
       _onDone = onDone;

  final Zone _zone = Zone.current;
  final bool cancelOnError;
  @protected
  late final StreamSubscription<List<int>> source;
  void Function(List<int> event)? _onData;
  Function? _onError;
  void Function()? _onDone;

  @protected
  void attach(Stream<List<int>> stream) {
    source = stream.listen(
      handleData,
      onError: handleSourceError,
      onDone: handleDone,
    );
  }

  @protected
  void handleData(List<int> event);
  @protected
  void handleSourceError(Object error, StackTrace stack);
  @protected
  void handleDone();

  @protected
  void emitData(List<int> event) => _onData?.call(event);
  @protected
  void emitDone() => _onDone?.call();

  /// Like any subscription, an error without a handler is the zone's.
  @protected
  void emitError(Object error, StackTrace stack) {
    final handler = _onError;
    if (handler is void Function(Object, StackTrace)) {
      handler(error, stack);
    } else if (handler is void Function(Object)) {
      handler(error);
    } else {
      _zone.handleUncaughtError(error, stack);
    }
  }

  @override
  void onData(void Function(List<int> event)? handleData) =>
      _onData = handleData;

  @override
  void onError(Function? handleError) => _onError = handleError;

  @override
  void onDone(void Function()? handleDone) => _onDone = handleDone;

  @override
  void pause([Future<void>? resumeSignal]) => source.pause(resumeSignal);

  @override
  void resume() => source.resume();

  @override
  bool get isPaused => source.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) {
    final result = Completer<E>();
    _onDone = () {
      if (!result.isCompleted) result.complete(futureValue as E);
    };
    _onError = (Object error, StackTrace stack) {
      cancel().ignore();
      if (!result.isCompleted) result.completeError(error, stack);
    };
    return result.future;
  }
}
