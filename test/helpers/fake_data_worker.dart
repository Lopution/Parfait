import 'package:parfait/core/network/data_worker.dart';

/// Configurable [DataWorker] test double for gating or failing off-isolate
/// tasks without duplicating private stubs across test files.
class CallbackDataWorker implements DataWorker {
  CallbackDataWorker(this._handler);

  factory CallbackDataWorker.failing(Object error) =>
      CallbackDataWorker((_, _) => Future<Object?>.error(error));

  final Future<Object?> Function(Object? Function(Object?) task, Object? input)
  _handler;

  @override
  Future<R> run<I, R>(
    R Function(I input) task,
    I input, {
    required String label,
  }) async => (await _handler((value) => task(value as I), input)) as R;

  @override
  Future<void> close() async {}
}
