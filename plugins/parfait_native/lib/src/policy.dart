import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'rust/api/policy.dart';
import 'rust/api/transport.dart';

/// Streaming head + body returned by [ParfaitPolicyHttp.executeContinuedFetch].
class PolicyContinuedFetchResponse {
  const PolicyContinuedFetchResponse({
    required this.statusCode,
    required this.headers,
    required this.contentLength,
    required this.resumed,
    required this.finalUrl,
    required this.pinnedRoute,
    required this.stream,
    required this.close,
  });

  final int statusCode;
  final Map<String, String> headers;

  /// Total file size (`total_bytes`) on a matched 206 `Continued` response, or
  /// `Content-Length` on a `Plain` response.
  final int? contentLength;
  final bool resumed;
  final Uri finalUrl;
  final String? pinnedRoute;
  final Stream<List<int>> stream;
  final Future<void> Function() close;
}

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
        whenCancel.then((_) {
          if (!released) transportCancelTokenCancel(token: token);
        }, onError: (_) {}),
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
    required http.BaseRequest request,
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
  /// once headers arrive and streaming chunks incrementally over FRB
  /// `StreamSink` (avoiding Dart-side full-body buffering before handing to a
  /// consumer, while `StreamSubscription.pause` buffers on the Dart side until
  /// a consumer listens, resumes, or cancels).
  static Future<http.StreamedResponse> executeStream({
    required NativeNetworkPolicy policy,
    required http.BaseRequest request,
    required PolicyHttpRequestDto requestDto,
    required bool isCancelled,
    Future<void>? whenCancel,
    required void Function(String sideEffectsJson) onSideEffectsJson,
    required Object Function(PolicyFfiError error) mapError,
    void Function(String route)? onPinnedRoute,
    void Function(List<String> candidates)? onSentCandidates,
  }) async {
    final res = await _openPolicyStream(
      policy: policy,
      fallbackUrl: request.url,
      isCancelled: isCancelled,
      whenCancel: whenCancel,
      onSideEffectsJson: onSideEffectsJson,
      mapError: mapError,
      onPinnedRoute: onPinnedRoute,
      onSentCandidates: onSentCandidates,
      openEvents: (token) => policyExecuteStream(
        policy: policy,
        request: requestDto,
        cancelToken: token,
      ),
    );
    return http.StreamedResponse(
      http.ByteStream(res.stream),
      res.statusCode,
      contentLength:
          res.contentLength ??
          int.tryParse(res.headers['content-length'] ?? ''),
      request: request,
      headers: res.headers,
      isRedirect: false,
      persistentConnection: true,
    );
  }

  /// Executes a resumable, range-continued streaming transfer inside Rust
  /// `parfait-net::policy`.
  static Future<PolicyContinuedFetchResponse> executeContinuedFetch({
    required NativeNetworkPolicy policy,
    required PolicyHttpRequestDto requestDto,
    required Uri fallbackUrl,
    required int resumeOffset,
    int? idleTimeoutMs,
    required bool isCancelled,
    Future<void>? whenCancel,
    required void Function(String sideEffectsJson) onSideEffectsJson,
    required Object Function(PolicyFfiError error) mapError,
  }) => _openPolicyStream(
    policy: policy,
    fallbackUrl: fallbackUrl,
    isCancelled: isCancelled,
    whenCancel: whenCancel,
    onSideEffectsJson: onSideEffectsJson,
    mapError: mapError,
    openEvents: (token) => policyExecuteContinuedFetch(
      policy: policy,
      request: requestDto,
      resumeOffset: BigInt.from(resumeOffset < 0 ? 0 : resumeOffset),
      idleTimeoutMs: idleTimeoutMs == null ? null : BigInt.from(idleTimeoutMs),
      cancelToken: token,
    ),
  );

  /// Executes an isolated single-route diagnostic probe without ladder fallback
  /// or mutating `PolicyState`.
  static Future<PolicyProbeResultDto> probeRoute({
    required NativeNetworkPolicy policy,
    required PolicyDestinationPurposeDto purpose,
    required String routeKind,
    required String url,
    required List<TransportHeaderDto> headers,
    required int timeoutMs,
    String? address,
    Uint8List? echConfig,
    required bool isCancelled,
    Future<void>? whenCancel,
    required Object Function(PolicyFfiError error) mapError,
  }) async {
    final cancel = bindCancel(isCancelled: isCancelled, whenCancel: whenCancel);
    try {
      return await policyProbeRoute(
        policy: policy,
        purpose: purpose,
        routeKind: routeKind,
        url: url,
        headers: headers,
        timeoutMs: BigInt.from(timeoutMs < 1 ? 1 : timeoutMs),
        address: address,
        echConfig: echConfig,
        cancelToken: cancel.token,
      );
    } on PolicyFfiError catch (error) {
      throw mapError(error);
    } finally {
      cancel.release();
    }
  }

  /// Exposes [_openPolicyStream] for deterministic unit testing of cancel and
  /// pause lifecycle edges without real network I/O.
  @visibleForTesting
  static Future<PolicyContinuedFetchResponse> openPolicyStreamForTesting({
    required NativeNetworkPolicy policy,
    required Uri fallbackUrl,
    required bool isCancelled,
    Future<void>? whenCancel,
    required void Function(String sideEffectsJson) onSideEffectsJson,
    required Object Function(PolicyFfiError error) mapError,
    required Stream<PolicyStreamEventDto> Function(NativeCancelToken token)
    openEvents,
    void Function(String route)? onPinnedRoute,
    void Function(List<String> candidates)? onSentCandidates,
  }) => _openPolicyStream(
    policy: policy,
    fallbackUrl: fallbackUrl,
    isCancelled: isCancelled,
    whenCancel: whenCancel,
    onSideEffectsJson: onSideEffectsJson,
    mapError: mapError,
    openEvents: openEvents,
    onPinnedRoute: onPinnedRoute,
    onSentCandidates: onSentCandidates,
  );

  static Future<PolicyContinuedFetchResponse> _openPolicyStream({
    required NativeNetworkPolicy policy,
    required Uri fallbackUrl,
    required bool isCancelled,
    Future<void>? whenCancel,
    required void Function(String sideEffectsJson) onSideEffectsJson,
    required Object Function(PolicyFfiError error) mapError,
    required Stream<PolicyStreamEventDto> Function(NativeCancelToken token)
    openEvents,
    void Function(String route)? onPinnedRoute,
    void Function(List<String> candidates)? onSentCandidates,
  }) {
    final cancel = bindCancel(isCancelled: isCancelled, whenCancel: whenCancel);
    final headCompleter = Completer<PolicyContinuedFetchResponse>();
    var released = false;
    var bodyCancelled = false;
    var cancelSignalled = isCancelled;

    Object cancelledError() => mapError(
      const PolicyFfiError(
        kind: PolicyErrorKindDto.transport,
        failureKind: PolicyFailureKindDto.cancelled,
        message: 'request cancelled',
      ),
    );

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

    void cancelSubAndFinish() {
      final s = sub;
      if (s == null) {
        finish();
      } else {
        unawaited(s.cancel().catchError((Object _) {}).whenComplete(finish));
      }
    }

    void abortUnlistened() {
      if (!headCompleter.isCompleted ||
          body.hasListener ||
          bodyCancelled ||
          body.isClosed ||
          released) {
        return;
      }
      bodyCancelled = true;
      cancelNative();
      cancelSubAndFinish();
      if (!body.isClosed) {
        body.addError(cancelledError());
        unawaited(body.close());
      }
    }

    if (!cancelSignalled && whenCancel != null) {
      unawaited(
        whenCancel.then((_) {
          cancelSignalled = true;
          abortUnlistened();
        }, onError: (_) {}),
      );
    }

    Future<void> closeResponse() async {
      if (bodyCancelled) return;
      bodyCancelled = true;
      cancelNative();
      final s = sub;
      if (s != null) {
        await s.cancel().catchError((Object _) {});
      }
      finish();
      if (!body.isClosed) unawaited(body.close());
    }

    body = StreamController<List<int>>(
      onListen: () {
        if (!bodyCancelled && (sub?.isPaused ?? false)) sub?.resume();
      },
      onPause: () {
        if (!bodyCancelled) sub?.pause();
      },
      onResume: () {
        if (!bodyCancelled) sub?.resume();
      },
      onCancel: () {
        if (bodyCancelled) return;
        bodyCancelled = true;
        cancelNative();
        cancelSubAndFinish();
      },
    );

    final events = openEvents(cancel.token);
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
              if (cancelSignalled) {
                bodyCancelled = true;
                cancelNative();
                cancelSubAndFinish();
                headCompleter.completeError(cancelledError());
                if (!body.isClosed) unawaited(body.close());
                return;
              }
              headCompleter.complete(
                PolicyContinuedFetchResponse(
                  statusCode: event.statusCode ?? 200,
                  headers: headers,
                  contentLength:
                      event.contentLength?.toInt() ??
                      int.tryParse(headers['content-length'] ?? ''),
                  resumed: event.resumed ?? false,
                  finalUrl: event.finalUrl == null
                      ? fallbackUrl
                      : (Uri.tryParse(event.finalUrl!) ?? fallbackUrl),
                  pinnedRoute: event.pinnedRoute,
                  stream: body.stream,
                  close: closeResponse,
                ),
              );
              if (!body.hasListener && !bodyCancelled) sub?.pause();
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
