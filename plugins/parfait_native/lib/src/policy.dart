import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'rust/api/policy.dart';
import 'rust/api/transport.dart';

/// Ergonomic `package:http` and JSON control bridge over Rust's
/// `parfait-net::policy` endpoints.
abstract final class ParfaitPolicyHttp {
  static const _drainSideEffectsJson = '{"op":"drain_side_effects"}';

  /// Executes a JSON-encoded synchronous control command on [policy].
  static Object? control(
    NativeNetworkPolicy policy,
    String op, [
    Map<String, Object?>? args,
  ]) => jsonDecode(
    policyControlSync(
      policy: policy,
      requestJson: jsonEncode({'op': op, ...?args}),
    ),
  );

  /// Executes a JSON-encoded synchronous control command on [resolver].
  static Object? dohControl(
    NativeDohResolver resolver,
    String op, [
    Map<String, Object?>? args,
  ]) => jsonDecode(
    policyDohControlSync(
      resolver: resolver,
      requestJson: jsonEncode({'op': op, ...?args}),
    ),
  );

  /// Allocates a native cancellation token wired to [whenCancel] and returns a
  /// safe [release] callback so late cancels never touch a disposed opaque.
  static ({NativeCancelToken token, void Function() release}) bindCancel({
    required bool isCancelled,
    Future<void>? whenCancel,
  }) {
    final token = transportCancelTokenNew();
    var released = false;
    if (isCancelled) {
      transportCancelTokenCancel(token: token);
    } else if (whenCancel != null) {
      unawaited(
        whenCancel.then(
          (_) {
            if (!released) transportCancelTokenCancel(token: token);
          },
          onError: (_) {},
        ),
      );
    }
    return (
      token: token,
      release: () {
        if (released) return;
        released = true;
        token.dispose();
      },
    );
  }

  /// Executes a buffered native policy request (API/OAuth/web) and wraps the
  /// response as an [http.StreamedResponse].
  static Future<http.StreamedResponse> executeBuffered({
    required NativeNetworkPolicy policy,
    required http.Request request,
    required PolicyHttpRequestDto requestDto,
    required bool isCancelled,
    Future<void>? whenCancel,
    required void Function(String sideEffectsJson) onSideEffectsJson,
    required Object Function(PolicyFfiError error) mapError,
  }) async {
    final cancel = bindCancel(isCancelled: isCancelled, whenCancel: whenCancel);
    try {
      final res = await policyExecuteBuffered(
        policy: policy,
        request: requestDto,
        cancelToken: cancel.token,
      );
      onSideEffectsJson(res.sideEffectsJson);
      onSideEffectsJson(
        policyControlSync(policy: policy, requestJson: _drainSideEffectsJson),
      );
      final headers = foldHeaders(res.headers);
      return http.StreamedResponse(
        http.ByteStream.fromBytes(res.body),
        res.statusCode,
        contentLength:
            int.tryParse(headers['content-length'] ?? '') ?? res.body.length,
        request: request,
        headers: headers,
        isRedirect: false,
        persistentConnection: true,
      );
    } on PolicyFfiError catch (error) {
      onSideEffectsJson(
        policyControlSync(policy: policy, requestJson: _drainSideEffectsJson),
      );
      throw mapError(error);
    } finally {
      cancel.release();
    }
  }

  /// Executes a streaming native policy request (image/download), resolving
  /// once headers arrive and pausing the native stream until a consumer listens
  /// so an unlistened response cannot buffer chunks unboundedly.
  static Future<http.StreamedResponse> executeStream({
    required NativeNetworkPolicy policy,
    required http.Request request,
    required PolicyHttpRequestDto requestDto,
    required bool isCancelled,
    Future<void>? whenCancel,
    required void Function(String sideEffectsJson) onSideEffectsJson,
    required Object Function(PolicyFfiError error) mapError,
    void Function(String route)? onPinnedRoute,
    void Function(List<String> candidates)? onSentCandidates,
  }) {
    final cancel = bindCancel(isCancelled: isCancelled, whenCancel: whenCancel);
    final headCompleter = Completer<http.StreamedResponse>();
    var released = false;
    var bodyCancelled = false;
    void cancelNative() {
      if (!released) transportCancelTokenCancel(token: cancel.token);
    }

    void finish() {
      if (released) return;
      released = true;
      cancel.release();
      onSideEffectsJson(
        policyControlSync(policy: policy, requestJson: _drainSideEffectsJson),
      );
    }

    StreamSubscription<PolicyStreamEventDto>? sub;
    late final StreamController<List<int>> body;
    body = StreamController<List<int>>(
      onListen: () {
        if (sub?.isPaused ?? false) sub?.resume();
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () {
        bodyCancelled = true;
        cancelNative();
        final s = sub;
        if (s == null) {
          finish();
        } else {
          unawaited(s.cancel().catchError((Object _) {}).whenComplete(finish));
        }
      },
    );

    final events = policyExecuteStream(
      policy: policy,
      request: requestDto,
      cancelToken: cancel.token,
    );
    sub = events.listen(
      (event) {
        if (event.sideEffectsJson case final raw?) onSideEffectsJson(raw);
        switch (event.kind) {
          case PolicyStreamEventKindDto.head:
            if (event.pinnedRoute case final route?) onPinnedRoute?.call(route);
            if (event.sentCandidates case final sent?) {
              onSentCandidates?.call(sent);
            }
            final headers = foldHeaders(event.headers ?? const []);
            if (!headCompleter.isCompleted) {
              headCompleter.complete(
                http.StreamedResponse(
                  http.ByteStream(body.stream),
                  event.statusCode ?? 200,
                  contentLength: int.tryParse(headers['content-length'] ?? ''),
                  request: request,
                  headers: headers,
                  isRedirect: false,
                  persistentConnection: true,
                ),
              );
              if (!body.hasListener) sub?.pause();
            }
          case PolicyStreamEventKindDto.chunk:
            if (!bodyCancelled && !body.isClosed && event.chunk != null) {
              body.add(event.chunk!);
            }
          case PolicyStreamEventKindDto.done:
            finish();
            if (!headCompleter.isCompleted) {
              headCompleter.completeError(
                mapError(
                  const PolicyFfiError(
                    kind: PolicyErrorKindDto.transport,
                    failureKind: PolicyFailureKindDto.reset,
                    message: 'stream ended before response head',
                  ),
                ),
              );
            }
            if (!body.isClosed) unawaited(body.close());
          case PolicyStreamEventKindDto.error:
            finish();
            final mapped = mapError(
              event.error ??
                  const PolicyFfiError(
                    kind: PolicyErrorKindDto.transport,
                    failureKind: PolicyFailureKindDto.unknown,
                    message: 'unknown native policy stream error',
                  ),
            );
            if (!headCompleter.isCompleted) {
              headCompleter.completeError(mapped);
            } else if (!bodyCancelled && !body.isClosed) {
              body.addError(mapped);
              unawaited(body.close());
            }
        }
      },
      onError: (Object error, StackTrace stack) {
        finish();
        final mapped = error is PolicyFfiError ? mapError(error) : error;
        if (!headCompleter.isCompleted) {
          headCompleter.completeError(mapped, stack);
        } else if (!bodyCancelled && !body.isClosed) {
          body.addError(mapped, stack);
          unawaited(body.close());
        }
      },
      onDone: () {
        finish();
        if (!headCompleter.isCompleted) {
          headCompleter.completeError(
            mapError(
              const PolicyFfiError(
                kind: PolicyErrorKindDto.transport,
                failureKind: PolicyFailureKindDto.reset,
                message: 'stream closed before response head',
              ),
            ),
          );
        }
        if (!body.isClosed) unawaited(body.close());
      },
    );
    return headCompleter.future;
  }

  /// Folds multi-valued HTTP headers into a lowercase-keyed map.
  static Map<String, String> foldHeaders(List<TransportHeaderDto> raw) {
    final out = <String, String>{};
    for (final header in raw) {
      final lower = header.name.toLowerCase();
      final existing = out[lower];
      out[lower] = existing == null
          ? header.value
          : '$existing, ${header.value}';
    }
    return out;
  }
}
