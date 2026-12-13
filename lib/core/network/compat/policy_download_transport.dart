import 'dart:async';

import 'package:parfait_native/parfait_native.dart' as native;

import '../../download/download_transport.dart';
import '../../download/pixiv_download_transport.dart';
import '../../settings/image_mirror.dart';
import 'network_contracts.dart';
import 'network_policy.dart';

/// Streaming Pixiv media transport backed directly by the single shared Rust
/// `ParfaitNetworkPolicy` pool (`NET-11`, `NET-12`, `NET-15`, `NET-16`).
///
/// Both [DownloadManager] and [UgoiraRepository] run over Rust
/// `policyExecuteContinuedFetch`, sharing warmed connections and streaming
/// chunks incrementally over FRB `StreamSink` to disk/SAF/MediaStore sinks
/// (avoiding Dart-side full-body buffering before handing to the sink, while
/// `StreamSubscription.pause` buffers on the Dart side until resumed or
/// cancelled).
class PolicyDownloadTransport
    implements
        DownloadTransport,
        ResumableDownloadTransport,
        DisposableDownloadTransport {
  PolicyDownloadTransport({
    required this.policy,
    this.imageMirror = ImageMirror.direct,
    ImageMirror Function()? readImageMirror,
  }) : _readImageMirror = readImageMirror;

  static final _rangeStart = RegExp(r'^bytes=(\d+)-$');

  final NetworkAccessPolicy policy;

  /// Downloads follow the same image-source mirror as on-screen loading.
  final ImageMirror imageMirror;
  final ImageMirror Function()? _readImageMirror;

  ImageMirror get _activeMirror => _readImageMirror?.call() ?? imageMirror;

  @override
  Future<DownloadResponse> open(
    Uri url, {
    required Map<String, String> headers,
    required DownloadCancelToken cancelToken,
  }) {
    final rawRange = headers['Range'] ?? headers['range'];
    final match = rawRange == null
        ? null
        : _rangeStart.firstMatch(rawRange.trim());
    final resumeOffset = match == null ? 0 : int.parse(match.group(1)!);
    return openContinued(
      url,
      headers: headers,
      resumeOffset: resumeOffset,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<DownloadResponse> openContinued(
    Uri url, {
    required Map<String, String> headers,
    required int resumeOffset,
    required DownloadCancelToken cancelToken,
  }) async {
    if (cancelToken.isCancelled) {
      throw const DownloadCancelledException();
    }
    final mirror = _activeMirror;
    final destination = policy.registry.require(
      mirror.rewrite(url),
      PixivDestinationPurpose.image,
    );
    final native.PolicyContinuedFetchResponse response;
    try {
      response = await policy.executeContinuedFetch(
        destination: destination,
        headers: headers,
        resumeOffset: resumeOffset,
        cancelSignal: cancelToken,
      );
    } on NetworkFailureException catch (error) {
      if (cancelToken.isCancelled ||
          error.kind == NetworkFailureKind.cancelled) {
        throw const DownloadCancelledException();
      }
      rethrow;
    }
    if (cancelToken.isCancelled) {
      await response.close();
      throw const DownloadCancelledException();
    }
    // Rust reports `total_bytes` on a matched 206 `Continued` response;
    // `DownloadTransferRunner` adds `resumeOffset + contentLength` to compute
    // total size, while `UgoiraRepository` opens at `resumeOffset == 0` and
    // sees `total_bytes` directly for its `maxArchiveCompressedBytes` guard.
    final remainingLength =
        response.statusCode == 206 &&
            response.contentLength != null &&
            resumeOffset > 0
        ? (response.contentLength! >= resumeOffset
              ? response.contentLength! - resumeOffset
              : 0)
        : response.contentLength;
    return _PolicyDownloadResponse(
      response,
      contentLength: remainingLength,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> dispose() => Future<void>.value();
}

final class _PolicyDownloadResponse
    implements DownloadResponse, DownloadResponseMetadata {
  _PolicyDownloadResponse(
    this._inner, {
    required this.contentLength,
    required DownloadCancelToken cancelToken,
  }) : stream = _inner.stream.handleError((Object error, StackTrace stack) {
         if (cancelToken.isCancelled ||
             (error is NetworkFailureException &&
                 error.kind == NetworkFailureKind.cancelled)) {
           throw const DownloadCancelledException();
         }
         Error.throwWithStackTrace(error, stack);
       });

  final native.PolicyContinuedFetchResponse _inner;

  @override
  int get statusCode => _inner.statusCode;

  @override
  final int? contentLength;

  @override
  Map<String, String> get headers => _inner.headers;

  @override
  final Stream<List<int>> stream;

  @override
  Future<void> close() => _inner.close();
}
