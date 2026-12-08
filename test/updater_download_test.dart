import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:parfait/core/download/download_manager.dart';
import 'package:parfait/core/download/download_recovery.dart';
import 'package:parfait/core/download/download_request.dart';
import 'package:parfait/core/download/download_task.dart';
import 'package:parfait/core/download/download_transport.dart';
import 'package:parfait/core/download/pixiv_download_transport.dart';
import 'package:parfait/core/updater/update_download.dart';
import 'package:parfait/core/updater/update_manifest.dart';
import 'package:parfait/core/updater/update_service.dart';
import 'helpers/updater_fakes.dart';
import 'helpers/download_world.dart';
import 'helpers/waits.dart';

const _certSha =
    'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789';

FakeTransport _bytesTransport(List<int> bytes) => FakeTransport()
  ..responses.add(
    ScriptedResponse(contentLength: bytes.length, chunks: [bytes]),
  );

void main() {
  late Directory directory;

  setUp(() => directory = testTempDir('pixiv-updater-test-'));

  // A coordinator downloading through [transport] into the test directory.
  UpdateDownloadCoordinator coordinatorOver(
    DownloadTransport transport, {
    FakeUpdatePlatform? platform,
    UpdateDownloadStateStore? stateStore,
  }) {
    final manager = DownloadManager(
      transport: transport,
      sinkFactory: UpdateFileSinkFactory(directory),
    );
    addTearDown(manager.dispose);
    return UpdateDownloadCoordinator(
      manager: manager,
      platform: platform ?? FakeUpdatePlatform(),
      directory: directory,
      stateStore: stateStore ?? MemoryUpdateDownloadStateStore(),
    );
  }

  // A coordinator after a restart that cut [release]'s APK download short:
  // the task came back retryable and the saved state points at it.
  Future<(UpdateDownloadCoordinator, DownloadManager)> recoveredOver(
    DownloadTransport transport,
    UpdateRelease release,
    UpdateDownloadStateStore stateStore,
  ) async {
    const context = DownloadSubmissionContext(accountId: 'updater');
    final asset = release.manifest.asset;
    final request = DownloadRequest(
      illustId: release.manifest.versionCode,
      pageIndex: 0,
      url: asset.url,
      target: DownloadTarget.updaterApk,
    );
    final records = MemoryDownloadRecoveryStore();
    await records.upsert(
      DownloadRecoveryRecord(
        jobId: 'job-1',
        dedupeKey: request.dedupeKey,
        snapshot: DownloadSubmissionSnapshot(
          snapshotId: 'submission-1',
          jobId: 'job-1',
          groupId: null,
          request: request,
          accountId: context.accountId,
          submittedAt: DateTime.utc(2026, 10, 26),
        ),
        owner: const DownloadOutputOwner(
          ownerId: 'output-job-1',
          jobId: 'job-1',
          accountId: 'updater',
        ),
        status: DownloadStatus.running,
      ),
    );
    final manager = DownloadManager(
      transport: transport,
      sinkFactory: UpdateFileSinkFactory(directory),
      recoveryStore: records,
      submissionContext: () => context,
    );
    addTearDown(manager.dispose);
    await manager.recover();
    await stateStore.write(
      UpdateDownloadState(
        downloadId: 'job-1',
        version: release.manifest.version.toString(),
        versionCode: release.manifest.versionCode,
        assetUrl: asset.url.toString(),
        exactSize: asset.exactSize,
        sha256: asset.sha256,
        packageName: asset.packageName,
        signingCertificateSha256: asset.signingCertificateSha256,
        path: p.join(directory.path, request.displayName),
      ),
    );
    final coordinator = UpdateDownloadCoordinator(
      manager: manager,
      platform: FakeUpdatePlatform(),
      directory: directory,
      stateStore: stateStore,
    );
    return (coordinator, manager);
  }

  test(
    'streams APK to an owned file and verifies exact size/hash/signer',
    () async {
      const bytes = <int>[1, 2, 3, 4];
      final platform = FakeUpdatePlatform();
      final coordinator = coordinatorOver(
        _bytesTransport(bytes),
        platform: platform,
      );

      final result = await coordinator.download(_release(bytes));

      expect(result.status, UpdateApplyStatus.downloaded);
      expect(result.path, isNotNull);
      expect(File(result.path!).readAsBytesSync(), bytes);
      expect(platform.verifyCalls, 1);
    },
  );

  test('hash or exact-size mismatch fails closed and cleans the APK', () async {
    final release = _release(const [
      1,
      2,
      3,
      4,
    ], expectedHash: List.filled(64, '0').join());
    final result = await coordinatorOver(
      _bytesTransport(const [1, 2, 3, 4]),
    ).download(release);

    expect(result.status, UpdateApplyStatus.failed);
    expect(result.errorCode, 'apk_hash_mismatch');
    expect(directory.listSync(), isEmpty);
  });

  test(
    'cancel stops the active updater download and removes its APK',
    () async {
      final transport = _BlockingTransport();
      final coordinator = coordinatorOver(transport);
      final download = coordinator.download(_release(const [1, 2, 3, 4]));

      await transport.opened.future;
      await coordinator.cancel();

      expect((await download).status, UpdateApplyStatus.canceled);
      expect(directory.listSync(), isEmpty);
    },
  );

  test('cancel stops a recovered updater download too', () async {
    const bytes = <int>[1, 2, 3, 4];
    final release = _release(bytes);
    final transport = _BlockingTransport(bytes);
    final (coordinator, _) = await recoveredOver(
      transport,
      release,
      MemoryUpdateDownloadStateStore(),
    );
    final recovering = coordinator.recover(release);

    await transport.opened.future;
    await coordinator.cancel();
    transport.release();

    expect((await recovering).status, UpdateApplyStatus.canceled);
    expect(directory.listSync(), isEmpty);
  });

  test('a recovered download that ends before its state is saved', () async {
    const bytes = <int>[1, 2, 3, 4];
    final release = _release(bytes);
    final store = _HeldStateStore();
    final (coordinator, manager) = await recoveredOver(
      _bytesTransport(bytes),
      release,
      store,
    );
    store.hold = manager.events.first;

    final result = await coordinator.recover(release);
    expect(result.status, UpdateApplyStatus.downloaded);
    expect(File(result.path!).readAsBytesSync(), bytes);
  });

  test('apply requires explicit confirmation and never silently installs; '
      'confirmed, it reuses a verified recovery before any download', () async {
    final release = _release(<int>[1, 2, 3, 4]);
    final platform = FakeUpdatePlatform();
    final downloader = _downloaded();
    final service = _service(downloader, platform);

    final unconfirmed = await service.apply(release);
    expect(unconfirmed.status, UpdateApplyStatus.requiresConfirmation);
    expect(platform.installCalls, 0);
    expect(downloader.recoverCalls, 0);
    expect(downloader.calls, 0);

    final confirmed = await service.apply(release, confirmed: true);
    expect(confirmed.status, UpdateApplyStatus.installStarted);
    expect(downloader.recoverCalls, 1);
    expect(downloader.calls, 0);
    expect(platform.installCalls, 1);
  });

  test('cancel delegates to the downloader task boundary', () async {
    final downloader = _FakeDownloader(
      const UpdateApplyResult(status: UpdateApplyStatus.failed),
    );
    final service = _service(downloader);

    await service.cancel();

    expect(downloader.cancelCalls, 1);
  });

  test('installer exception fails and cleans the verified APK', () async {
    final release = _release(<int>[1, 2, 3, 4]);
    final platform = FakeUpdatePlatform(
      installError: const UpdatePlatformException('installer_unavailable'),
    );
    final downloader = _downloaded();
    final service = _service(downloader, platform);

    final result = await service.apply(release, confirmed: true);

    expect(result.status, UpdateApplyStatus.failed);
    expect(result.errorCode, 'installer_unavailable');
    expect(downloader.cleanupCalls, 1);
  });

  test('state parser rejects unknown fields before recovery trusts it', () {
    final value = <String, Object?>{
      'downloadId': 'download_1',
      'version': '0.1.1',
      'versionCode': 2,
      'assetUrl':
          'https://github.com/Lopution/Parfait/releases/download/v0.1.1/app.apk',
      'exactSize': 4,
      'sha256':
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      'packageName': updatePackageName,
      'signingCertificateSha256':
          'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
      'path': '/owned/update.apk',
      'unexpected': true,
    };

    expect(
      () => UpdateDownloadState.parse(value),
      throwsA(isA<FormatException>()),
    );
  });

  test(
    'strict updater transport rejects a redirect to a non-APK URL',
    () async {
      final transport = _ScriptedUpdaterTransport([
        ScriptedHop(
          contentLength: 0,
          statusCode: 302,
          location: 'https://github.com/Lopution/Parfait/releases/latest/notes',
        ),
      ]);
      addTearDown(transport.dispose);

      expect(_openApk(transport), throwsA(isA<DownloadTransportException>()));
    },
  );

  for (final (name, location) in [
    (
      'the GitHub CDN opaque asset path',
      'https://objects.githubusercontent.com/github-production-release-asset-2e65be/opaque-token',
    ),
    // The chain measured on 2026-09-07: github.com 302 -> one hop to
    // release-assets.githubusercontent.com whose path has no .apk suffix.
    (
      'the measured release-assets CDN hop',
      'https://release-assets.githubusercontent.com/github-production-release-asset/1347042509/0f4d2c1e-0000-4000-8000-000000000000',
    ),
    ('a GitHub release redirect hop', _apkUrl),
  ]) {
    test('strict updater transport accepts $name', () async {
      final transport = _ScriptedUpdaterTransport([
        ScriptedHop(contentLength: 0, statusCode: 302, location: location),
        ScriptedHop(contentLength: 0, statusCode: 200),
      ]);
      addTearDown(transport.dispose);

      expect((await _openApk(transport)).statusCode, 200);
    });
  }

  UpdateDownloadState seedPrior(
    String fileName,
    List<int> bytes, {
    required String version,
    required int versionCode,
    required String assetUrl,
  }) {
    final file = File(p.join(directory.path, fileName))
      ..writeAsBytesSync(bytes);
    return UpdateDownloadState(
      downloadId: 'old-job',
      version: version,
      versionCode: versionCode,
      assetUrl: assetUrl,
      exactSize: bytes.length,
      sha256: sha256.convert(bytes).toString(),
      packageName: updatePackageName,
      signingCertificateSha256: _certSha,
      path: file.path,
    );
  }

  test(
    'first apply after a prior release cleans stale state and downloads on tap 1',
    () async {
      final prior = seedPrior(
        '1_p0.apk',
        const [9, 9, 9],
        version: '0.1.0',
        versionCode: 1,
        assetUrl:
            'https://github.com/Lopution/Parfait/releases/download/v0.1.0/parfait-v0.1.0-github-arm64-v8a.apk',
      );
      final store = MemoryUpdateDownloadStateStore()..value = prior;
      const bytes = <int>[1, 2, 3, 4];
      final platform = FakeUpdatePlatform();
      final coordinator = coordinatorOver(
        _bytesTransport(bytes),
        platform: platform,
        stateStore: store,
      );
      final result = await _service(
        coordinator,
        platform,
      ).apply(_release(bytes), confirmed: true);

      expect(result.status, UpdateApplyStatus.installStarted);
      expect(File(prior.path).existsSync(), isFalse);
      expect(platform.installCalls, 1);
      expect((await store.read())?.version, '0.1.1');
    },
  );

  test(
    'pruneInstalled deletes a leftover APK once that version is installed',
    () async {
      final prior = seedPrior(
        '2_p0.apk',
        const [1, 2, 3, 4],
        version: '0.1.1',
        versionCode: 2,
        assetUrl: _apkUrl,
      );
      final store = MemoryUpdateDownloadStateStore()..value = prior;
      await coordinatorOver(
        _bytesTransport(const [1, 2, 3, 4]),
        stateStore: store,
      ).pruneInstalled(2);

      expect(File(prior.path).existsSync(), isFalse);
      expect(await store.read(), isNull);
    },
  );

  test(
    'strict updater transport with mirror prefix accepts wrapped CDN hops and rejects escape redirects',
    () async {
      const proxy = 'https://gh-proxy.org';
      Future<DownloadResponse> openMirrored(List<ScriptedHop> hops) {
        final transport = _ScriptedUpdaterTransport(hops, proxyPrefix: proxy);
        addTearDown(transport.dispose);
        return _openApk(transport);
      }

      expect(
        (await openMirrored([
          ScriptedHop(
            contentLength: 0,
            statusCode: 302,
            location:
                '$proxy/https://release-assets.githubusercontent.com/github-production-release-asset/1/2?sig=abc',
          ),
          ScriptedHop(contentLength: 0, statusCode: 200),
        ])).statusCode,
        200,
      );

      for (final badLocation in const [
        'https://evil.example/app.apk',
        '$proxy/https://evil.example/app.apk',
      ]) {
        expect(
          openMirrored([
            ScriptedHop(
              contentLength: 0,
              statusCode: 302,
              location: badLocation,
            ),
          ]),
          throwsA(isA<DownloadTransportException>()),
        );
      }
    },
  );
}

const _apkUrl =
    'https://github.com/Lopution/Parfait/releases/download/v0.1.1/app.apk';

Future<DownloadResponse> _openApk(DownloadTransport transport) =>
    transport.open(
      Uri.parse(_apkUrl),
      headers: const {},
      cancelToken: DownloadCancelToken(),
    );

UpdateService _service(
  UpdateApkDownloader downloader, [
  FakeUpdatePlatform? platform,
]) => UpdateService(
  manifestTransport: UnusedManifestTransport(),
  platform: platform ?? FakeUpdatePlatform(),
  signatureVerifier: FakeUpdateSignatureVerifier(valid: true),
  downloader: downloader,
);

_FakeDownloader _downloaded() => _FakeDownloader(
  const UpdateApplyResult(
    status: UpdateApplyStatus.downloaded,
    path: '/owned/update.apk',
  ),
);

UpdateRelease _release(List<int> bytes, {String? expectedHash}) {
  final hash = expectedHash ?? sha256.convert(bytes).toString();
  final value = <String, Object?>{
    'schema': 2,
    'repository': updateRepository,
    'tag': 'v0.1.1',
    'channel': 'stable',
    'version': '0.1.1',
    'versionCode': 2,
    'packageName': updatePackageName,
    'signingCertificateSha256': _certSha,
    'assets': <Map<String, Object?>>[
      for (final (abi, code) in const [
        ('arm64-v8a', 2002),
        ('armeabi-v7a', 1002),
      ])
        {
          'abi': abi,
          'url':
              'https://github.com/Lopution/Parfait/releases/download/v0.1.1/parfait-v0.1.1-github-$abi.apk',
          'size': bytes.length,
          'sha256': hash,
          'versionCode': code,
        },
    ],
  };
  final raw = jsonEncode(value).codeUnits;
  return UpdateRelease(
    manifest: UpdateManifest.parse(String.fromCharCodes(raw)),
    rawManifest: raw,
  );
}

/// Holds the response until cancelled, or until [release] serves [bytes].
class _BlockingTransport implements DownloadTransport {
  _BlockingTransport([this.bytes]);

  final List<int>? bytes;
  final opened = Completer<void>();
  final _released = Completer<void>();

  void release() => _released.complete();

  @override
  Future<DownloadResponse> open(
    Uri url, {
    required Map<String, String> headers,
    required DownloadCancelToken cancelToken,
  }) async {
    opened.complete();
    await Future.any([cancelToken.whenCancel, _released.future]);
    if (cancelToken.isCancelled) throw const DownloadCancelledException();
    return _bytesTransport(
      bytes!,
    ).open(url, headers: headers, cancelToken: cancelToken);
  }
}

/// Writes wait for [hold].
class _HeldStateStore extends MemoryUpdateDownloadStateStore {
  Future<void>? hold;

  @override
  Future<void> write(UpdateDownloadState state) async {
    await hold;
    await super.write(state);
  }
}

class _FakeDownloader implements UpdateApkDownloader {
  _FakeDownloader(this.result);

  final UpdateApplyResult result;
  var calls = 0;
  var recoverCalls = 0;
  var cancelCalls = 0;
  var cleanupCalls = 0;

  @override
  Future<UpdateApplyResult> download(UpdateRelease release) async {
    calls++;
    return result;
  }

  @override
  Future<bool> cleanup(String path) async {
    cleanupCalls++;
    return true;
  }

  @override
  Future<UpdateApplyResult> recover(UpdateRelease release) async {
    recoverCalls++;
    return result;
  }

  @override
  Future<void> cancel() async => cancelCalls++;

  @override
  Future<void> pruneInstalled(int installedBaseVersionCode) async {}
}

class _ScriptedUpdaterTransport extends HttpDownloadTransport {
  _ScriptedUpdaterTransport(this.hops, {String? proxyPrefix})
    : super(
        allowedHosts: kUpdateDownloadHosts,
        strictUrlPolicy: true,
        updateProxyPrefixProvider: proxyPrefix == null
            ? null
            : () => proxyPrefix,
      );

  final List<ScriptedHop> hops;

  @override
  Future<RawHop> openHop(
    Uri url,
    Map<String, String> headers,
    DownloadCancelToken cancelToken,
  ) async => hops.removeAt(0);
}
