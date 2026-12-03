/// Signed release checks, app-private APK download, and install orchestration.
/// [UpdateService] owns the updater workflow; Android channels own installer
/// capabilities. See `backend/release.md`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'update_download.dart';
import 'update_manifest.dart';
import 'update_manifest_transport.dart';
import 'update_mirror.dart';
import 'update_models.dart';
import 'update_platform.dart';

export 'update_manifest_transport.dart';
export 'update_mirror.dart';
export 'update_models.dart';
export 'update_platform.dart';

abstract interface class UpdateSignatureVerifier {
  Future<UpdateManifestVerification> verify({
    required List<int> message,
    required List<int> signature,
  });
}

class _PlatformUpdateSignatureVerifier implements UpdateSignatureVerifier {
  const _PlatformUpdateSignatureVerifier(this.platform);

  final UpdatePlatform platform;

  @override
  Future<UpdateManifestVerification> verify({
    required List<int> message,
    required List<int> signature,
  }) =>
      platform.verifyManifestSignature(message: message, signature: signature);
}

class UpdateService {
  UpdateService({
    required UpdateManifestTransport manifestTransport,
    UpdatePlatform? platform,
    UpdateSignatureVerifier? signatureVerifier,
    UpdateApkDownloader? downloader,
    Uri? manifestUri,
    Uri? signatureUri,
    String Function()? readUpdateSource,
    void Function(String? proxyPrefix)? onEffectiveProxyChanged,
    Duration autoDirectTimeout = const Duration(seconds: 4),
    Duration autoMirrorTimeout = const Duration(seconds: 6),
  }) : _manifestTransport = manifestTransport,
       _platform = platform ?? MethodChannelUpdatePlatform(),
       _signatureVerifier =
           signatureVerifier ??
           _PlatformUpdateSignatureVerifier(
             platform ?? MethodChannelUpdatePlatform(),
           ),
       _downloader = downloader,
       manifestUri = manifestUri ?? defaultUpdateManifestUri,
       signatureUri = signatureUri ?? defaultUpdateSignatureUri,
       _readUpdateSource = readUpdateSource ?? _directSource,
       _onEffectiveProxyChanged = onEffectiveProxyChanged,
       _autoDirectTimeout = autoDirectTimeout,
       _autoMirrorTimeout = autoMirrorTimeout;

  static String _directSource() => UpdateMirror.directValue;

  final UpdateManifestTransport _manifestTransport;
  final UpdatePlatform _platform;
  final UpdateSignatureVerifier _signatureVerifier;
  final UpdateApkDownloader? _downloader;
  final Uri manifestUri;
  final Uri signatureUri;
  final String Function() _readUpdateSource;
  final void Function(String? proxyPrefix)? _onEffectiveProxyChanged;
  final Duration _autoDirectTimeout;
  final Duration _autoMirrorTimeout;
  Future<UpdateCheckResult>? _checkInFlight;
  UpdateCheckResult? _lastCheck;
  Future<UpdateApplyResult>? _applyInFlight;
  UpdateApplyResult? _lastApplyResult;
  String? _resolvedAutoSource;
  final Set<void Function()> _statusListeners = <void Function()>{};

  UpdateCheckResult? get lastCheck => _lastCheck;
  bool get isChecking => _checkInFlight != null;
  bool get isApplying => _applyInFlight != null;
  UpdateApplyResult? get lastApplyResult => _lastApplyResult;

  /// The source that most recently succeeded in `'auto'` mode (`'direct'` or a
  /// built-in mirror prefix), or `null` before any auto check succeeds.
  String? get resolvedAutoSource => _resolvedAutoSource;

  void _setResolvedAutoSource(String? source) {
    final prefix = source == null || source == UpdateMirror.directValue
        ? null
        : source;
    _onEffectiveProxyChanged?.call(prefix);
    if (_resolvedAutoSource != source) {
      _resolvedAutoSource = source;
      _notifyStatus();
    }
  }

  void addStatusListener(void Function() listener) {
    _statusListeners.add(listener);
  }

  void removeStatusListener(void Function() listener) {
    _statusListeners.remove(listener);
  }

  void _notifyStatus() {
    for (final listener in List<void Function()>.of(_statusListeners)) {
      listener();
    }
  }

  /// Downloads and hands a verified APK to the platform installer only after
  /// an explicit user confirmation.
  Future<UpdateApplyResult> apply(
    UpdateRelease release, {
    bool confirmed = false,
  }) {
    final inFlight = _applyInFlight;
    if (inFlight != null) return inFlight;
    _lastApplyResult = null;
    late final Future<UpdateApplyResult> tracked;
    tracked = _runApply(release, confirmed: confirmed).whenComplete(() {
      if (identical(_applyInFlight, tracked)) {
        _applyInFlight = null;
        _notifyStatus();
      }
    });
    _applyInFlight = tracked;
    _notifyStatus();
    return tracked;
  }

  Future<UpdateApplyResult> _runApply(
    UpdateRelease release, {
    required bool confirmed,
  }) async {
    try {
      final result = await _applyOnce(release, confirmed: confirmed);
      _lastApplyResult = result;
      return result;
    } on Object {
      _lastApplyResult = const UpdateApplyResult(
        status: UpdateApplyStatus.failed,
        errorCode: 'apply_failed',
      );
      rethrow;
    }
  }

  Future<UpdateApplyResult> _applyOnce(
    UpdateRelease release, {
    required bool confirmed,
  }) async {
    if (!confirmed) {
      return const UpdateApplyResult(
        status: UpdateApplyStatus.requiresConfirmation,
        errorCode: 'user_confirmation_required',
      );
    }
    final UpdateCapability capability;
    try {
      capability = await _platform.capability();
    } on UpdatePlatformException catch (error) {
      return UpdateApplyResult(
        status: UpdateApplyStatus.failed,
        errorCode: error.code,
      );
    }
    if (!capability.enabled || capability.flavor != UpdateFlavor.github) {
      return const UpdateApplyResult(status: UpdateApplyStatus.disabled);
    }
    final downloader = _downloader;
    if (downloader == null) {
      return const UpdateApplyResult(
        status: UpdateApplyStatus.failed,
        errorCode: 'downloader_unavailable',
      );
    }
    UpdateApplyResult downloaded;
    try {
      final recovered = await downloader.recover(release);
      downloaded = _shouldFallbackToFreshDownload(recovered)
          ? await _downloadWithAutoFallback(downloader, release)
          : recovered;
    } on Object catch (error) {
      return UpdateApplyResult(
        status: UpdateApplyStatus.failed,
        errorCode: error is UpdatePlatformException
            ? error.code
            : 'download_failed',
      );
    }
    if (downloaded.status != UpdateApplyStatus.downloaded ||
        downloaded.path == null) {
      return downloaded;
    }
    final installPath = downloaded.path!;
    final UpdateInstallResult install;
    try {
      install = await _platform.installApk(installPath);
    } on Object catch (error) {
      await downloader.cleanup(installPath);
      return UpdateApplyResult(
        status: UpdateApplyStatus.failed,
        path: installPath,
        errorCode: error is UpdatePlatformException
            ? error.code
            : 'install_failed',
      );
    }
    if (install.status == UpdateApplyStatus.canceled ||
        install.status == UpdateApplyStatus.failed) {
      await downloader.cleanup(installPath);
    }
    return UpdateApplyResult(
      status: install.status,
      path: installPath,
      errorCode: install.errorCode,
    );
  }

  /// Stale or corrupted local recovery state already cleaned by [recover]
  /// should fall through cleanly to a fresh download on the first tap.
  static bool _shouldFallbackToFreshDownload(UpdateApplyResult recovered) {
    if (recovered.status != UpdateApplyStatus.failed) return false;
    return const <String>{
      'no_recoverable_update',
      'recovery_identity_mismatch',
      'apk_missing',
      'apk_size_mismatch',
      'apk_hash_mismatch',
      'apk_read_failed',
      'apk_hash_unavailable',
    }.contains(recovered.errorCode);
  }

  Future<UpdateApplyResult> _downloadWithAutoFallback(
    UpdateApkDownloader downloader,
    UpdateRelease release,
  ) async {
    final configured = _readUpdateSource();
    if (configured != UpdateMirror.autoValue) {
      final prefix = configured == UpdateMirror.directValue
          ? null
          : UpdateMirror.normalizePrefix(configured);
      if (configured != UpdateMirror.directValue && prefix == null) {
        return const UpdateApplyResult(
          status: UpdateApplyStatus.failed,
          errorCode: 'mirror_invalid',
        );
      }
      _onEffectiveProxyChanged?.call(prefix);
      return downloader.download(release);
    }
    final candidates = _autoCandidatePrefixes().take(3).toList(growable: false);
    UpdateApplyResult last = const UpdateApplyResult(
      status: UpdateApplyStatus.failed,
      errorCode: 'download_failed',
    );
    for (final prefix in candidates) {
      _onEffectiveProxyChanged?.call(prefix);
      last = await downloader.download(release);
      if (last.status == UpdateApplyStatus.downloaded) {
        _setResolvedAutoSource(prefix ?? UpdateMirror.directValue);
        return last;
      }
      if (last.status == UpdateApplyStatus.canceled) return last;
    }
    return last;
  }

  /// Ordered candidate proxy prefixes (`null` = direct GitHub) for `'auto'`
  /// mode, starting from the last working source in this session if known.
  List<String?> _autoCandidatePrefixes() {
    final result = <String?>[];
    void addUnique(String? prefix) {
      if (!result.contains(prefix)) result.add(prefix);
    }

    final resolved = _resolvedAutoSource;
    if (resolved != null) {
      addUnique(resolved == UpdateMirror.directValue ? null : resolved);
    }
    addUnique(null);
    for (final prefix in UpdateMirror.builtInPrefixes) {
      addUnique(prefix);
    }
    return result;
  }

  /// Probes one update source (`'direct'` or a normalized mirror prefix) by
  /// fetching the tiny signed manifest signature (`update-manifest.sig`).
  Future<UpdateSourceProbeResult> probeSource(
    String source, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final String? prefix;
    if (source == UpdateMirror.directValue) {
      prefix = null;
    } else {
      prefix = UpdateMirror.normalizePrefix(source);
      if (prefix == null) {
        return UpdateSourceProbeResult(
          source: source,
          reachable: false,
          errorCode: 'mirror_invalid',
        );
      }
    }
    final watch = Stopwatch()..start();
    try {
      final response = await _fetchManifest(
        signatureUri,
        proxyPrefix: prefix,
        timeout: timeout,
      );
      watch.stop();
      if (response.statusCode != 200) {
        return UpdateSourceProbeResult(
          source: source,
          reachable: false,
          latencyMs: watch.elapsedMilliseconds,
          statusCode: response.statusCode,
          errorCode: response.statusCode == 429
              ? 'rate_limited'
              : 'http_${response.statusCode}',
        );
      }
      if (_decodeBase64Signature(response.body) == null) {
        return UpdateSourceProbeResult(
          source: source,
          reachable: false,
          latencyMs: watch.elapsedMilliseconds,
          statusCode: response.statusCode,
          errorCode: 'invalid_response',
        );
      }
      return UpdateSourceProbeResult(
        source: source,
        reachable: true,
        latencyMs: watch.elapsedMilliseconds,
        statusCode: response.statusCode,
      );
    } on TimeoutException {
      watch.stop();
      return UpdateSourceProbeResult(
        source: source,
        reachable: false,
        latencyMs: watch.elapsedMilliseconds,
        errorCode: 'timeout',
      );
    } on SocketException {
      watch.stop();
      return UpdateSourceProbeResult(
        source: source,
        reachable: false,
        latencyMs: watch.elapsedMilliseconds,
        errorCode: 'network',
      );
    } on UpdateTransportException catch (error) {
      watch.stop();
      return UpdateSourceProbeResult(
        source: source,
        reachable: false,
        latencyMs: watch.elapsedMilliseconds,
        statusCode: error.statusCode,
        errorCode: error.code,
      );
    } on Object {
      watch.stop();
      return UpdateSourceProbeResult(
        source: source,
        reachable: false,
        latencyMs: watch.elapsedMilliseconds,
        errorCode: 'probe_failed',
      );
    }
  }

  Future<UpdateHttpResponse> _fetchManifest(
    Uri uri, {
    required String? proxyPrefix,
    required Duration timeout,
  }) {
    final transport = _manifestTransport;
    if (transport is UpdateProxyManifestTransport) {
      return transport.fetchWithOptions(
        uri,
        proxyPrefix: proxyPrefix,
        timeout: timeout,
      );
    }
    return transport.fetch(UpdateMirror.wrap(uri, proxyPrefix));
  }

  /// Reads the compile-time distribution capability without contacting the
  /// update manifest endpoint. F-Droid uses this to render a store-managed
  /// explanation instead of an inert check button.
  Future<UpdateCapability> capability() => _platform.capability();

  /// Requests cancellation of the active streamed download. The downloader
  /// owns the task identity and therefore remains the only layer allowed to
  /// cancel it.
  Future<void> cancel() async {
    final downloader = _downloader;
    if (downloader != null) await downloader.cancel();
  }

  Future<UpdateCheckResult> check({
    UpdateChannel channel = UpdateChannel.stable,
  }) {
    final inFlight = _checkInFlight;
    if (inFlight != null) return inFlight;
    _lastApplyResult = null;
    late final Future<UpdateCheckResult> tracked;
    tracked = _checkOnce(channel).whenComplete(() {
      if (identical(_checkInFlight, tracked)) {
        _checkInFlight = null;
        _notifyStatus();
      }
    });
    _checkInFlight = tracked;
    _notifyStatus();
    return tracked;
  }

  Future<UpdateCheckResult> _checkOnce(UpdateChannel requestedChannel) async {
    UpdateCapability capability;
    try {
      capability = await _platform.capability();
    } on UpdatePlatformException catch (error) {
      return _remember(
        UpdateCheckResult(
          status: UpdateCheckStatus.failed,
          errorCode: error.code,
        ),
      );
    }
    if (!capability.enabled || capability.flavor != UpdateFlavor.github) {
      return _remember(const UpdateCheckResult.disabled());
    }

    final UpdatePlatformInfo info;
    try {
      info = await _platform.info();
    } on UpdatePlatformException catch (error) {
      return _remember(
        UpdateCheckResult(
          status: UpdateCheckStatus.failed,
          errorCode: error.code,
        ),
      );
    }
    if (info.packageName != updatePackageName ||
        info.versionCode <= 0 ||
        info.signingCertificateSha256.length != 64) {
      return _remember(
        const UpdateCheckResult(
          status: UpdateCheckStatus.invalid,
          errorCode: 'platform_info_invalid',
        ),
      );
    }

    final downloader = _downloader;
    if (downloader != null) {
      try {
        await downloader.pruneInstalled(info.versionCode % 1000);
      } on Object {
        // Legacy APK cleanup never blocks an update check.
      }
    }

    final configured = _readUpdateSource();
    if (configured == UpdateMirror.directValue) {
      return _remember(
        await _checkCandidate(
          info: info,
          requestedChannel: requestedChannel,
          proxyPrefix: null,
          timeout: const Duration(seconds: 20),
        ),
      );
    }
    if (configured == UpdateMirror.autoValue) {
      UpdateCheckResult? firstOffline;
      UpdateCheckResult? lastFailure;
      for (final prefix in _autoCandidatePrefixes()) {
        final timeout = prefix == null
            ? _autoDirectTimeout
            : _autoMirrorTimeout;
        final result = await _checkCandidate(
          info: info,
          requestedChannel: requestedChannel,
          proxyPrefix: prefix,
          timeout: timeout,
        );
        final authoritative =
            result.status == UpdateCheckStatus.available ||
            result.status == UpdateCheckStatus.prerelease ||
            (result.status == UpdateCheckStatus.noUpdate &&
                (prefix == null || result.errorCode == 'up_to_date'));
        if (authoritative) {
          _setResolvedAutoSource(prefix ?? UpdateMirror.directValue);
          return _remember(result);
        }
        if (result.status == UpdateCheckStatus.offline) {
          firstOffline ??= result;
        }
        lastFailure = result;
      }
      return _remember(
        firstOffline ??
            lastFailure ??
            const UpdateCheckResult(
              status: UpdateCheckStatus.offline,
              errorCode: 'network',
            ),
      );
    }

    final explicitPrefix = UpdateMirror.normalizePrefix(configured);
    if (explicitPrefix == null) {
      return _remember(
        const UpdateCheckResult(
          status: UpdateCheckStatus.failed,
          errorCode: 'mirror_invalid',
        ),
      );
    }
    return _remember(
      await _checkCandidate(
        info: info,
        requestedChannel: requestedChannel,
        proxyPrefix: explicitPrefix,
        timeout: const Duration(seconds: 20),
      ),
    );
  }

  Future<UpdateCheckResult> _checkCandidate({
    required UpdatePlatformInfo info,
    required UpdateChannel requestedChannel,
    required String? proxyPrefix,
    required Duration timeout,
  }) async {
    final UpdateHttpResponse manifestResponse;
    final UpdateHttpResponse signatureResponse;
    try {
      manifestResponse = await _fetchManifest(
        manifestUri,
        proxyPrefix: proxyPrefix,
        timeout: timeout,
      );
      if (manifestResponse.statusCode == 429) {
        return const UpdateCheckResult(
          status: UpdateCheckStatus.rateLimited,
          errorCode: 'manifest_rate_limited',
        );
      }
      // releases/latest answers 404 while no published release exists yet —
      // that means "no update channel yet", not a broken check.
      if (manifestResponse.statusCode == 404) {
        return const UpdateCheckResult(
          status: UpdateCheckStatus.noUpdate,
          errorCode: 'manifest_not_published',
        );
      }
      if (manifestResponse.statusCode != 200 ||
          manifestResponse.body.length > updateManifestMaxBytes) {
        return const UpdateCheckResult(
          status: UpdateCheckStatus.invalid,
          errorCode: 'manifest_http',
        );
      }
      signatureResponse = await _fetchManifest(
        signatureUri,
        proxyPrefix: proxyPrefix,
        timeout: timeout,
      );
      if (signatureResponse.statusCode == 429) {
        return const UpdateCheckResult(
          status: UpdateCheckStatus.rateLimited,
          errorCode: 'signature_rate_limited',
        );
      }
      if (signatureResponse.statusCode != 200 ||
          signatureResponse.body.length > updateSignatureMaxBytes) {
        return const UpdateCheckResult(
          status: UpdateCheckStatus.invalid,
          errorCode: 'signature_http',
        );
      }
    } on SocketException {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.offline,
        errorCode: 'network',
      );
    } on TimeoutException {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.offline,
        errorCode: 'timeout',
      );
    } on UpdateTransportException catch (error) {
      return UpdateCheckResult(
        status: error.statusCode == 429
            ? UpdateCheckStatus.rateLimited
            : UpdateCheckStatus.failed,
        errorCode: error.code,
      );
    } on Object catch (error) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.failed,
        errorCode: error.runtimeType.toString(),
      );
    }

    return _evaluateManifest(
      manifestResponse: manifestResponse,
      signatureResponse: signatureResponse,
      info: info,
      requestedChannel: requestedChannel,
    );
  }

  static List<int>? _decodeBase64Signature(List<int> body) {
    try {
      final encoded = utf8.decode(body).trim();
      if (encoded.isEmpty || encoded.length > updateSignatureMaxBytes) {
        return null;
      }
      final signature = base64Decode(encoded);
      // ECDSA signatures are ASN.1 DER and therefore variable-length. Keep a
      // small structural bound without carrying over Ed25519's fixed 64-byte
      // assumption.
      if (signature.length < 8 ||
          signature.length > 128 ||
          base64Encode(signature) != encoded) {
        return null;
      }
      return signature;
    } on Object {
      return null;
    }
  }

  Future<UpdateCheckResult> _evaluateManifest({
    required UpdateHttpResponse manifestResponse,
    required UpdateHttpResponse signatureResponse,
    required UpdatePlatformInfo info,
    required UpdateChannel requestedChannel,
  }) async {
    final signature = _decodeBase64Signature(signatureResponse.body);
    if (signature == null) {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.invalid,
        errorCode: 'signature_format',
      );
    }

    final UpdateManifestVerification verification;
    try {
      verification = await _signatureVerifier.verify(
        message: manifestResponse.body,
        signature: signature,
      );
    } on Object catch (error) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.invalid,
        errorCode: error is UpdatePlatformException
            ? error.code
            : 'signature_unavailable',
      );
    }
    if (!verification.valid) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.invalid,
        errorCode: verification.errorCode ?? 'signature_invalid',
      );
    }

    final UpdateManifest manifest;
    try {
      manifest = UpdateManifest.parse(utf8.decode(manifestResponse.body));
    } on UpdateManifestFormatException catch (error) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.invalid,
        errorCode: error.code,
      );
    } on FormatException {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.invalid,
        errorCode: 'manifest_encoding',
      );
    }

    if (manifest.channel == UpdateChannel.beta &&
        requestedChannel == UpdateChannel.stable) {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.prerelease,
        errorCode: 'prerelease',
      );
    }
    final selected = manifest.selectForAbis(info.supportedAbis);
    if (selected == null) {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.invalid,
        errorCode: 'abi_unsupported',
      );
    }
    if (selected.asset.packageName != info.packageName ||
        selected.asset.signingCertificateSha256 !=
            info.signingCertificateSha256.toLowerCase()) {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.invalid,
        errorCode: 'asset_identity_mismatch',
      );
    }

    final UpdateVersion currentVersion;
    try {
      currentVersion = UpdateVersion.parse(info.version);
    } on UpdateManifestFormatException {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.invalid,
        errorCode: 'platform_version_invalid',
      );
    }
    final versionResult = selected.version.compareTo(currentVersion);
    if (versionResult < 0 ||
        (versionResult == 0 &&
            selected.versionCode <= info.versionCode % 1000)) {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.noUpdate,
        errorCode: 'up_to_date',
      );
    }
    return UpdateCheckResult(
      status: UpdateCheckStatus.available,
      release: UpdateRelease(
        manifest: selected,
        rawManifest: List.unmodifiable(manifestResponse.body),
      ),
    );
  }

  UpdateCheckResult _remember(UpdateCheckResult result) {
    _lastCheck = result;
    return result;
  }
}
