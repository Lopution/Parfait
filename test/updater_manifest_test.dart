import 'dart:io';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/updater/update_manifest.dart';
import 'package:parfait/core/updater/update_service.dart';
import 'helpers/updater_fakes.dart';

/// Checks for an update over [transport] on [platform] (GitHub builds by
/// default), with a signature that verifies unless [signed] is false.
Future<UpdateCheckResult> _check(
  UpdateManifestTransport transport, {
  FakeUpdatePlatform? platform,
  bool signed = true,
}) => UpdateService(
  platform: platform ?? FakeUpdatePlatform(),
  manifestTransport: transport,
  signatureVerifier: FakeUpdateSignatureVerifier(valid: signed),
).check();

void main() {
  group('UpdateManifest', () {
    test('rejects schema 1 and each malformed field with its code', () {
      Map<String, Object?> withAsset(int index, Map<String, Object?> patch) {
        final value = _manifestValue();
        final assets = _assetsOf(value);
        assets[index] = {...assets[index], ...patch};
        return value..['assets'] = assets;
      }

      const upper =
          'ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789';
      for (final (value, code) in [
        // An unknown schema is refused before release fields are trusted.
        (_manifestValue()..['schema'] = 99, 'schema'),
        (_schema1ManifestValue(), 'schema'),
        // An asset URL outside the signed host policy.
        (withAsset(0, {'url': 'https://evil.example/update.apk'}), null),
        (_manifestValue()..['notes'] = 'x', 'manifest_keys'),
        (withAsset(0, {'mirror': 'x'}), 'asset_keys'),
        (withAsset(1, {'abi': 'arm64-v8a'}), 'asset_abi'),
        (_manifestValue()..['assets'] = <Object?>[], 'assets'),
        (withAsset(0, {'size': updateAssetMaxBytes + 1}), 'asset_size'),
        (_manifestValue()..['signingCertificateSha256'] = upper, 'hex'),
        (withAsset(0, {'sha256': upper}), 'hex'),
      ]) {
        expect(
          () => UpdateManifest.parse(jsonEncode(value)),
          throwsA(
            code == null
                ? isA<UpdateManifestFormatException>()
                : _formatError(code),
          ),
          reason: '$code',
        );
      }
    });

    test('parses a strict stable release and semver prerelease', () {
      final manifest = UpdateManifest.parse(jsonEncode(_manifestValue()));

      expect(manifest.repository, 'Lopution/Parfait');
      expect(manifest.version.toString(), '0.1.1');
      expect(manifest.channel, UpdateChannel.stable);
      expect(manifest.assets, hasLength(2));
      expect(manifest.asset.exactSize, 4);
      expect(manifest.asset.sha256, hasLength(64));
      expect(manifest.asset.packageName, updatePackageName);
    });
  });

  group('UpdateService.check', () {
    test('F-Droid capability never fetches a manifest or signature', () async {
      final transport = _FakeManifestTransport();
      final result = await _check(
        transport,
        platform: FakeUpdatePlatform(capability: UpdateCapability.fdroid()),
      );

      expect(result.status, UpdateCheckStatus.disabled);
      expect(transport.requested, isEmpty);
    });

    test('a failed check reports its status and code and offers no '
        'release', () async {
      List<int> body([Map<String, Object?>? value]) =>
          utf8.encode(jsonEncode(value ?? _manifestValue()));
      final signature = base64Encode(List<int>.filled(64, 1)).codeUnits;
      Future<void> fails(
        String name,
        _FakeManifestTransport transport,
        UpdateCheckStatus status, {
        String? code,
        int? requests,
        int? verified,
        bool signed = true,
        List<String>? abis,
      }) async {
        final verifier = FakeUpdateSignatureVerifier(valid: signed);
        final result = await UpdateService(
          platform: abis == null
              ? FakeUpdatePlatform()
              : FakeUpdatePlatform(
                  capability: UpdateCapability.github(),
                  supportedAbis: abis,
                ),
          manifestTransport: transport,
          signatureVerifier: verifier,
        ).check();
        expect(result.status, status, reason: name);
        expect(result.release, isNull, reason: name);
        if (code != null) expect(result.errorCode, code, reason: name);
        if (requests != null) {
          expect(transport.requested, hasLength(requests), reason: name);
        }
        if (verified != null) expect(verifier.calls, verified, reason: name);
      }

      await fails(
        'a signature that does not verify',
        _FakeManifestTransport(body: body(), signature: signature),
        UpdateCheckStatus.invalid,
        signed: false,
      );
      await fails(
        'an unsupported ABI is invalid, never up_to_date',
        _FakeManifestTransport(body: body(), signature: signature),
        UpdateCheckStatus.invalid,
        code: 'abi_unsupported',
        abis: const ['x86_64'],
      );
      await fails(
        'a rate-limited manifest, before parsing release data',
        _FakeManifestTransport(body: body(), manifestStatus: 429),
        UpdateCheckStatus.rateLimited,
        requests: 1,
      );
      await fails(
        'a rate-limited signature',
        _FakeManifestTransport(
          body: body(),
          signature: signature,
          signatureStatus: 429,
        ),
        UpdateCheckStatus.rateLimited,
        code: 'signature_rate_limited',
        requests: 2,
      );
      await fails(
        'an offline manifest fetch',
        _FakeManifestTransport(manifestError: const SocketException('x')),
        UpdateCheckStatus.offline,
        code: 'network',
      );
      await fails(
        'an offline signature fetch',
        _FakeManifestTransport(
          body: body(),
          signatureError: const SocketException('x'),
        ),
        UpdateCheckStatus.offline,
        code: 'network',
      );
      await fails(
        'a malformed signature, before verification',
        _FakeManifestTransport(
          body: body(),
          signature: utf8.encode('not-base64'),
        ),
        UpdateCheckStatus.invalid,
        code: 'signature_format',
        verified: 0,
      );
      await fails(
        'a prerelease on the stable channel is not installable',
        _FakeManifestTransport(
          body: body(
            _manifestValue()
              ..['version'] = '0.1.1-beta.1'
              ..['tag'] = 'v0.1.1-beta.1'
              ..['channel'] = 'beta',
          ),
          signature: signature,
        ),
        UpdateCheckStatus.prerelease,
      );
      // No signature is fetched for an absent manifest.
      await fails(
        'no published manifest is no update, not a failure',
        _FakeManifestTransport(manifestStatus: 404),
        UpdateCheckStatus.noUpdate,
        code: 'manifest_not_published',
        requests: 1,
      );
      await fails(
        'an unknown channel, after verification',
        _FakeManifestTransport(
          body: body(_manifestValue()..['channel'] = 'canary'),
          signature: signature,
        ),
        UpdateCheckStatus.invalid,
        code: 'channel',
        verified: 1,
      );
      await fails(
        'an oversize manifest, before verification',
        _FakeManifestTransport(
          body: List<int>.filled(updateManifestMaxBytes + 1, 0x78),
          signature: signature,
        ),
        UpdateCheckStatus.invalid,
        code: 'manifest_http',
        verified: 0,
      );
      await fails(
        'an asset signer that is not the installed one',
        _FakeManifestTransport(
          body: body(
            _manifestValue()
              ..['signingCertificateSha256'] =
                  '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff',
          ),
          signature: signature,
        ),
        UpdateCheckStatus.invalid,
        code: 'asset_identity_mismatch',
      );
    });

    test('valid signature is required before a release is available', () async {
      final transport = _FakeManifestTransport(
        body: utf8.encode(jsonEncode(_manifestValue())),
        signature: base64Encode(List<int>.filled(64, 2)).codeUnits,
      );
      final service = UpdateService(
        platform: FakeUpdatePlatform(capability: UpdateCapability.github()),
        manifestTransport: transport,
        signatureVerifier: FakeUpdateSignatureVerifier(valid: true),
      );

      final result = await service.check();

      expect(result.status, UpdateCheckStatus.available);
      // The service remembers the outcome — About renders lastCheck
      // without a fresh check.
      expect(service.lastCheck, same(result));
      expect(
        result.release!.manifest.asset.packageName,
        'io.github.lopution.parfait',
      );
    });

    test(
      'ABI selection picks the first supported ABI present in assets',
      () async {
        final transport = _FakeManifestTransport(
          body: utf8.encode(jsonEncode(_manifestValue())),
          signature: base64Encode(List<int>.filled(64, 8)).codeUnits,
        );
        final result = await _check(
          transport,
          platform: FakeUpdatePlatform(
            capability: UpdateCapability.github(),
            supportedAbis: const ['armeabi-v7a', 'arm64-v8a'],
          ),
        );

        expect(result.status, UpdateCheckStatus.available);
        expect(
          result.release!.manifest.asset.url.toString(),
          _assetUrl('0.1.1', 'armeabi-v7a'),
        );
      },
    );

    test('installed 2001 is up to date against manifest base 1', () async {
      // Base 2 is newer than 2001's base 1 and is offered.
      for (final (base, status) in [
        (1, UpdateCheckStatus.noUpdate),
        (2, UpdateCheckStatus.available),
      ]) {
        final value = _manifestValue(version: '0.1.0', versionCode: base);
        final result = await _check(
          _FakeManifestTransport(
            body: utf8.encode(jsonEncode(value)),
            signature: base64Encode(List<int>.filled(64, 9 + base)).codeUnits,
          ),
          platform: FakeUpdatePlatform(
            capability: UpdateCapability.github(),
            version: '0.1.0',
            versionCode: 2001,
          ),
        );
        expect(result.status, status, reason: 'base $base');
        if (base == 1) expect(result.errorCode, 'up_to_date');
      }
    });
  });

  group('MethodChannelUpdatePlatform.info', () {
    const channel = MethodChannel('parfait/updater');

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    Future<void> expectMalformed(Object? supportedAbis) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return <String, Object?>{
              'packageName': updatePackageName,
              'version': '0.1.0',
              'versionCode': 1,
              'signingCertificateSha256':
                  'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
              if (supportedAbis != _missingAbis) 'supportedAbis': supportedAbis,
            };
          });

      await expectLater(
        MethodChannelUpdatePlatform(channel).info(),
        throwsA(
          isA<UpdatePlatformException>().having(
            (error) => error.code,
            'code',
            'platform_info_malformed',
          ),
        ),
      );
    }

    test('supportedAbis missing, not a list or not all strings is '
        'platform_info_malformed', () async {
      for (final abis in [
        _missingAbis,
        'arm64-v8a',
        <Object?>['arm64-v8a', 64],
      ]) {
        await expectMalformed(abis);
      }
    });
  });

  group('Android updater flavor contract', () {
    final root = Directory.current.path;
    String read(String relativePath) =>
        File('$root/$relativePath').readAsStringSync();

    test('Android declares compile-time github and fdroid updater flavors', () {
      final gradle = read('android/app/build.gradle.kts');

      expect(gradle, contains('flavorDimensions += "distribution"'));
      expect(gradle, contains('create("github")'));
      expect(gradle, contains('create("fdroid")'));
      expect(gradle, contains('UPDATE_SELF_UPDATER_ENABLED'));
      expect(gradle, contains('UPDATE_PUBLIC_KEY_DER_B64'));
    });

    test('only the github manifest requests package installation', () {
      final baseManifest = read('android/app/src/main/AndroidManifest.xml');
      final githubManifest = read('android/app/src/github/AndroidManifest.xml');
      final fdroidManifest = read('android/app/src/fdroid/AndroidManifest.xml');

      expect(baseManifest, isNot(contains('REQUEST_INSTALL_PACKAGES')));
      expect(githubManifest, contains('REQUEST_INSTALL_PACKAGES'));
      expect(fdroidManifest, isNot(contains('REQUEST_INSTALL_PACKAGES')));
    });

    test('each flavor owns the same updater channel with different capability', () {
      final github = read(
        'android/app/src/github/kotlin/io/github/lopution/parfait/DistributionUpdaterChannel.kt',
      );
      final fdroid = read(
        'android/app/src/fdroid/kotlin/io/github/lopution/parfait/DistributionUpdaterChannel.kt',
      );

      expect(github, contains('object DistributionUpdaterChannel'));
      expect(github, contains('UPDATE_SELF_UPDATER_ENABLED'));
      expect(github, contains('parfait/updater'));
      expect(github, contains('UpdaterPlatformInfo.platformInfo'));
      expect(github, contains('"SHA256withECDSA"'));
      for (final code in const [
        'public_key_missing',
        'algorithm_unavailable',
        'signature_mismatch',
        'message_missing',
        'signature_missing',
      ]) {
        expect(github, contains('"$code"'), reason: code);
      }
      expect(fdroid, contains('object DistributionUpdaterChannel'));
      expect(fdroid, contains('storeManaged'));
      expect(fdroid, contains('UpdaterPlatformInfo.platformInfo'));
      expect(fdroid, isNot(contains('HttpURLConnection')));
      expect(fdroid, isNot(contains('github.com')));

      final shared = read(
        'android/app/src/main/kotlin/io/github/lopution/parfait/updater/UpdaterPlatformInfo.kt',
      );
      expect(
        shared,
        contains('"supportedAbis" to Build.SUPPORTED_ABIS.toList()'),
      );
    });

    test('the installer is limited to the app-private updates path', () {
      final paths = read(
        'android/app/src/main/res/xml/file_provider_paths.xml',
      );
      final activity = read(
        'android/app/src/main/kotlin/io/github/lopution/parfait/MainActivity.kt',
      );

      expect(paths, contains('name="updates"'));
      expect(activity, contains('DistributionUpdaterChannel.configure'));
    });
  });

  group('UpdateMirror and auto failover', () {
    test('normalizes valid HTTPS prefixes and rejects unsafe inputs', () {
      expect(
        UpdateMirror.normalizePrefix('gh-proxy.org/'),
        'https://gh-proxy.org',
      );
      expect(
        UpdateMirror.normalizePrefix('https://mirror.example.com/gh///'),
        'https://mirror.example.com/gh',
      );
      for (final bad in [
        '',
        'http://gh-proxy.org',
        'https://localhost',
        'https://127.0.0.1',
        'https://1.1.1.1',
        'https://github.com',
        'https://user:pass@mirror.example.com',
        'https://mirror.example.com:8443',
        'https://mirror.example.com?a=1',
      ]) {
        expect(UpdateMirror.normalizePrefix(bad), isNull, reason: bad);
      }
    });

    test(
      'auto mode falls over from unreachable direct GitHub and skips hijacked mirrors',
      () async {
        final rawManifest = utf8.encode(jsonEncode(_manifestValue()));
        final validSig = utf8.encode(base64Encode(List.filled(64, 7)));
        final transport = _RoutingManifestTransport((uri, proxy, _) async {
          if (proxy == null) throw const SocketException('blocked');
          if (proxy == UpdateMirror.builtInPrefixes[0]) {
            return UpdateHttpResponse(
              statusCode: 200,
              body: utf8.encode('<html>parked page</html>'),
            );
          }
          return UpdateHttpResponse(
            statusCode: 200,
            body: uri.path.endsWith('.sig') ? validSig : rawManifest,
          );
        });
        String? effectiveProxy;
        final service = UpdateService(
          manifestTransport: transport,
          platform: FakeUpdatePlatform(),
          signatureVerifier: FakeUpdateSignatureVerifier(valid: true),
          readUpdateSource: () => UpdateMirror.autoValue,
          onEffectiveProxyChanged: (prefix) => effectiveProxy = prefix,
        );

        final result = await service.check();

        expect(result.status, UpdateCheckStatus.available);
        expect(service.resolvedAutoSource, UpdateMirror.builtInPrefixes[1]);
        expect(effectiveProxy, UpdateMirror.builtInPrefixes[1]);
      },
    );

    test(
      'probeSource marks valid signatures reachable and rejects HTML 200 pages',
      () async {
        final validSig = utf8.encode(base64Encode(List.filled(64, 9)));
        final transport = _RoutingManifestTransport((uri, proxy, _) async {
          if (proxy == null) {
            return UpdateHttpResponse(
              statusCode: 200,
              body: utf8.encode('<html>not a signature</html>'),
            );
          }
          return UpdateHttpResponse(statusCode: 200, body: validSig);
        });
        final service = UpdateService(
          manifestTransport: transport,
          platform: FakeUpdatePlatform(),
        );

        final bad = await service.probeSource(UpdateMirror.directValue);
        final ok = await service.probeSource(UpdateMirror.builtInPrefixes[0]);

        expect(bad.reachable, isFalse);
        expect(bad.errorCode, 'invalid_response');
        expect(ok.reachable, isTrue);
        expect(ok.latencyMs, isNotNull);
      },
    );
  });
}

const Object _missingAbis = Object();

String _assetUrl(String version, String abi) =>
    'https://github.com/Lopution/Parfait/releases/download/v$version/parfait-v$version-github-$abi.apk';

Map<String, Object?> _asset({
  required String version,
  required String abi,
  required int versionCode,
  int size = 4,
}) {
  return <String, Object?>{
    'abi': abi,
    'url': _assetUrl(version, abi),
    'size': size,
    'sha256':
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
    'versionCode': versionCode,
  };
}

TypeMatcher<UpdateManifestFormatException> _formatError(String code) =>
    isA<UpdateManifestFormatException>().having(
      (error) => error.code,
      'code',
      code,
    );

List<Map<String, Object?>> _assetsOf(Map<String, Object?> value) =>
    List<Map<String, Object?>>.from(
      (value['assets']! as List).cast<Map<String, Object?>>(),
    );

Map<String, Object?> _manifestValue({
  String version = '0.1.1',
  int versionCode = 2,
}) => <String, Object?>{
  'schema': 2,
  'repository': 'Lopution/Parfait',
  'tag': 'v$version',
  'channel': 'stable',
  'version': version,
  'versionCode': versionCode,
  'packageName': 'io.github.lopution.parfait',
  'signingCertificateSha256':
      'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
  'assets': <Map<String, Object?>>[
    _asset(version: version, abi: 'arm64-v8a', versionCode: 2000 + versionCode),
    _asset(
      version: version,
      abi: 'armeabi-v7a',
      versionCode: 1000 + versionCode,
    ),
  ],
};

Map<String, Object?> _schema1ManifestValue() => <String, Object?>{
  'schema': 1,
  'repository': 'Lopution/Parfait',
  'tag': 'v0.1.1',
  'channel': 'stable',
  'version': '0.1.1',
  'versionCode': 2,
  'asset': <String, Object?>{
    'url':
        'https://github.com/Lopution/Parfait/releases/download/v0.1.1/app.apk',
    'size': 4,
    'sha256':
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
    'packageName': 'io.github.lopution.parfait',
    'signingCertificateSha256':
        'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
  },
};

class _FakeManifestTransport implements UpdateManifestTransport {
  _FakeManifestTransport({
    this.body = const [],
    this.signature = const [],
    this.manifestStatus = 200,
    this.signatureStatus = 200,
    this.manifestError,
    this.signatureError,
  });

  final List<int> body;
  final List<int> signature;
  final int manifestStatus;
  final int signatureStatus;
  final Object? manifestError;
  final Object? signatureError;
  final requested = <Uri>[];

  @override
  Future<UpdateHttpResponse> fetch(Uri uri) async {
    requested.add(uri);
    final isManifest = requested.length == 1;
    final error = isManifest ? manifestError : signatureError;
    if (error != null) throw error;
    return UpdateHttpResponse(
      statusCode: isManifest ? manifestStatus : signatureStatus,
      body: isManifest ? body : signature,
    );
  }
}

class _RoutingManifestTransport implements UpdateProxyManifestTransport {
  _RoutingManifestTransport(this._handler);

  final Future<UpdateHttpResponse> Function(
    Uri uri,
    String? proxyPrefix,
    Duration timeout,
  )
  _handler;

  @override
  Future<UpdateHttpResponse> fetch(Uri uri) => fetchWithOptions(uri);

  @override
  Future<UpdateHttpResponse> fetchWithOptions(
    Uri uri, {
    String? proxyPrefix,
    Duration timeout = const Duration(seconds: 20),
  }) => _handler(uri, proxyPrefix, timeout);
}
