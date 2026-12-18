import 'dart:convert';

import 'policy.dart';
import 'rust/api/image_pipeline.dart';
import 'rust/api/policy.dart';

/// Ergonomic JSON-control and async-fetch helpers over Rust's
/// `parfait-net::image_pipeline` FFI endpoints.
abstract final class ParfaitImagePipelineBridge {
  /// Creates a native image pipeline sharing [policy]'s underlying
  /// `Arc<ParfaitNetworkPolicy>`.
  static NativeImagePipeline create({
    required NativeNetworkPolicy policy,
    required Map<String, Object?> config,
  }) => imagePipelineNew(policy: policy, configJson: jsonEncode(config));

  /// Rebuilds a native image pipeline onto [policy] while reusing [old]'s
  /// shared `DiskImageCache`.
  static NativeImagePipeline rebuildWithPolicy({
    required NativeImagePipeline old,
    required NativeNetworkPolicy policy,
    required Map<String, Object?> config,
  }) => imagePipelineRebuildWithPolicy(
    old: old,
    policy: policy,
    configJson: jsonEncode(config),
  );

  /// Executes a JSON-encoded synchronous control command on [pipeline].
  static Map<String, dynamic> controlSync(
    NativeImagePipeline pipeline,
    String op, [
    Map<String, Object?>? args,
  ]) =>
      jsonDecode(
            imagePipelineControlSync(
              pipeline: pipeline,
              requestJson: jsonEncode({'op': op, ...?args}),
            ),
          )
          as Map<String, dynamic>;

  /// Executes a JSON-encoded asynchronous control command on [pipeline].
  static Future<Map<String, dynamic>> controlAsync(
    NativeImagePipeline pipeline,
    String op, [
    Map<String, Object?>? args,
  ]) async {
    final raw = await imagePipelineControlAsync(
      pipeline: pipeline,
      requestJson: jsonEncode({'op': op, ...?args}),
    );
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  /// Fetches [url] through [pipeline] with cooperative cancellation.
  static Future<ImageFetchOutcomeDto> fetch({
    required NativeImagePipeline pipeline,
    required String url,
    required bool foreground,
    bool isCancelled = false,
    Future<void>? whenCancel,
  }) async {
    final cancel = ParfaitPolicyHttp.bindCancel(
      isCancelled: isCancelled,
      whenCancel: whenCancel,
    );
    try {
      return await imagePipelineFetch(
        pipeline: pipeline,
        url: url,
        foreground: foreground,
        cancelToken: cancel.token,
      );
    } finally {
      cancel.release();
    }
  }
}
