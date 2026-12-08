import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:parfait/core/actionqueue/action_bootstrap.dart';
import 'package:parfait/core/actionqueue/action_database.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/auth/credential_store.dart';
import 'package:parfait/core/debug/dev_isolated_stores.dart';
import 'package:parfait/core/debug/dev_redaction.dart';
import 'package:parfait/core/download/download_providers.dart';
import 'package:parfait/core/download/download_request.dart';
import 'package:parfait/core/history/history_database.dart';
import 'package:parfait/core/history/history_repository.dart';
import 'package:parfait/core/localnovel/local_novel_database.dart';
import 'package:parfait/core/localnovel/local_novel_repository.dart';
import 'package:parfait/core/paging/feed_database.dart';
import 'package:parfait/core/paging/feed_snapshot_store.dart';
import 'package:parfait/core/platform/app_storage_paths.dart';
import 'package:parfait/core/platform/dev_webview_environment.dart';
import 'package:parfait/core/platform/platform_caps.dart';
import 'package:parfait/core/translation/legacy_translation_cleanup.dart';
import 'package:parfait/core/translation/translation_credentials.dart';
import 'package:parfait/core/translation/translation_service.dart';
import 'package:parfait/core/watchlater/watch_later_database.dart';
import 'package:parfait/core/watchlater/watch_later_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_webview.dart';
import '../../helpers/test_preferences.dart';
import '../../helpers/waits.dart';

void main() {
  test(
    'dev storage surfaces stay completely isolated from prod sentinels',
    () async {
      final sandbox = testTempDir('parfait_iso_');
      final prodRoot = Directory(p.join(sandbox.path, 'prod'));
      final devRoot = Directory(p.join(sandbox.path, 'dev'));

      final sentinels = {
        for (final entry in const {
          'shared_preferences.json': '{"prod":true}',
          'credentials/999.json': '{"accessToken":"prod_secret"}',
          'credentials/translation.json': '{"baidu":{"appId":"p"}}',
          'databases/feeds.db': 'prod-feed-sentinel',
          'databases/actions.db': 'prod-action-sentinel',
          'databases/history.db': 'prod-hist-sentinel',
          'databases/watchlater.db': 'prod-wl-sentinel',
          'databases/local_novels.db': 'prod-ln-sentinel',
          'support/app.log': 'prod log',
          'temp/image_cache.bin': 'prod temp',
          'downloads/Parfait/keep.png': 'prod img',
        }.entries)
          p.joinAll([prodRoot.path, ...entry.key.split('/')]): utf8.encode(
            entry.value,
          ),
      };
      final initialMtimes = <String, DateTime>{};
      for (final entry in sentinels.entries) {
        final f = File(entry.key)..parent.createSync(recursive: true);
        f.writeAsBytesSync(entry.value, flush: true);
        initialMtimes[entry.key] = f.lastModifiedSync();
      }

      final previous = AppStoragePaths.active;
      final paths = AppStoragePaths.dev(devRoot, profileName: 'sentinel');
      await paths.ensureCreated();
      AppStoragePaths.setActive(paths);
      addTearDown(() => AppStoragePaths.setActive(previous));

      installPreferencesForTest(
        DevFileSharedPreferencesAsyncPlatform(paths.preferencesFile!),
      );

      final container = ProviderContainer.test(
        overrides: [
          platformCapsProvider.overrideWithValue(
            const PlatformCaps(isLinux: true),
          ),
          appStoragePathsProvider.overrideWithValue(paths),
          credentialStoreProvider.overrideWithValue(
            DevFileCredentialStore(paths.credentialsDir!),
          ),
          translationCredentialStoreProvider.overrideWithValue(
            DevFileTranslationCredentialStore(paths.credentialsDir!),
          ),
        ],
      );
      final feedDb = container.read(feedDatabaseProvider);
      final actionDb = container.read(actionDatabaseProvider);
      final historyDb = container.read(historyDatabaseProvider);
      final watchDb = container.read(watchLaterDatabaseProvider);
      final novelDb = container.read(localNovelDatabaseProvider);
      addTearDown(() async {
        for (final close in [
          feedDb.close,
          actionDb.close,
          historyDb.close,
          watchDb.close,
          novelDb.close,
        ]) {
          await close();
        }
      });

      // 1. Preferences (including mutable getStringList copy)
      final prefs = SharedPreferencesAsync();
      await prefs.setString('dev_marker', 'isolated_value');
      expect(await prefs.getString('dev_marker'), 'isolated_value');
      await prefs.setStringList('dev_tags', ['a', 'b']);
      final tags = await prefs.getStringList('dev_tags');
      expect(tags, ['a', 'b']);
      tags!.add('c');
      expect(await prefs.getStringList('dev_tags'), ['a', 'b']);
      expect(paths.preferencesFile!.existsSync(), isTrue);
      expect(p.isWithin(devRoot.path, paths.preferencesFile!.path), isTrue);

      // 2. Credentials & legacy translation session cleanup
      final credStore = container.read(credentialStoreProvider);
      await credStore.write(
        '900001',
        const Credential(accessToken: 'dev_tok', refreshToken: 'dev_ref'),
      );
      final loadedCred = await credStore.read('900001');
      expect(loadedCred?.accessToken, 'dev_tok');

      final trStore = container.read(translationCredentialStoreProvider);
      await trStore.writeBaidu(
        const BaiduTranslationCredentials(
          appId: 'dev_app',
          secret: 'dev_secret',
        ),
      );
      await trStore.retireLegacyWebSession();
      expect((await trStore.readBaidu())?.appId, 'dev_app');

      // 3. All 5 SQLite databases + support dir
      final dbPaths = [
        paths.databasePath(FeedDatabase.databaseName)!,
        paths.databasePath(ActionDatabase.databaseName)!,
        paths.databasePath(HistoryDatabase.databaseName)!,
        paths.databasePath(WatchLaterDatabase.databaseName)!,
        paths.databasePath(LocalNovelDatabase.databaseName)!,
      ];
      final historyRepo = container.read(historyRepositoryProvider);
      await feedDb.database;
      await actionDb.database;
      await watchDb.database;
      await novelDb.database;
      expect(await historyRepo.count(accountId: '900001'), 0);
      for (final dbPath in dbPaths) {
        expect(
          File(dbPath).existsSync(),
          isTrue,
          reason: 'missing dev db: $dbPath',
        );
      }

      final supportDir = await paths.resolveSupportDir();
      File(p.join(supportDir.path, 'dev.log')).writeAsStringSync('isolated');
      expect(supportDir.path, paths.supportDir!.path);

      // 4. Temp dir
      final tempDir = await paths.resolveTempDir();
      File(p.join(tempDir.path, 'img.bin')).writeAsStringSync('cache');
      expect(tempDir.path, paths.tempDir!.path);

      // 5. Downloads dir via real downloadSinkFactoryProvider
      final factory = container.read(downloadSinkFactoryProvider);
      final req = DownloadRequest(
        illustId: 900001,
        pageIndex: 0,
        url: Uri.parse('https://i.pximg.net/img-original/img/900001_p0.png'),
        target: DownloadTarget.illustPage,
      );
      final sink = await factory.begin(req, '900001_p0.png');
      await sink.write([137, 80, 78, 71]);
      final outUri = Uri.parse(await sink.finalize());
      expect(p.isWithin(paths.downloadsDir!.path, outUri.toFilePath()), isTrue);
      expect(p.isWithin(devRoot.path, outUri.toFilePath()), isTrue);
      expect(p.isWithin(prodRoot.path, outUri.toFilePath()), isFalse);

      // Android keeps MediaStore even when downloadsDir is set; prod desktop
      // (downloadsDir == null) keeps default non-dev sink factory.
      final androidContainer = ProviderContainer.test(
        overrides: [
          platformCapsProvider.overrideWithValue(
            const PlatformCaps(isAndroid: true),
          ),
          appStoragePathsProvider.overrideWithValue(paths),
        ],
      );
      final prodDesktopContainer = ProviderContainer.test(
        overrides: [
          platformCapsProvider.overrideWithValue(
            const PlatformCaps(isLinux: true),
          ),
          appStoragePathsProvider.overrideWithValue(
            const AppStoragePaths.production(),
          ),
        ],
      );
      expect(androidContainer.read(downloadSinkFactoryProvider), isNotNull);
      expect(prodDesktopContainer.read(downloadSinkFactoryProvider), isNotNull);

      // Sentinel verification: prod files are byte-for-byte & timestamp identical.
      for (final entry in sentinels.entries) {
        final f = File(entry.key);
        expect(f.existsSync(), isTrue);
        expect(
          f.readAsBytesSync(),
          entry.value,
          reason: 'mutated sentinel: ${entry.key}',
        );
        expect(
          f.lastModifiedSync(),
          initialMtimes[entry.key],
          reason: 'mtime changed: ${entry.key}',
        );
      }
    },
  );

  test(
    'redactDevText and redactDevMap mask tokens, cookies, headers, params, and envelopes',
    () {
      const envelopeB64 =
          'eyJ2ZXJzaW9uIjoyLCJwYXlsb2FkVHlwZSI6InBpeGl2LWFjY291bnQtdHJhbnNmZXIiLCJwYXlsb2FkIjp7fX0=';
      const raw =
          'GET https://app-api.pixiv.net/cb?code=secret_code&client_secret=cs_123&oauth_token=ot_456&baidu_secret=bs_789&status_code=200 '
          'Authorization: Basic dXNlcjpwYXNz X-Api-Key: sk_secret_key '
          'Cookie: a=1; PHPSESSID=secretcookie_val; theme=dark '
          'env=$envelopeB64';
      final redacted = redactDevText(raw);
      for (final secret in [
        'secret_code',
        'cs_123',
        'ot_456',
        'bs_789',
        'dXNlcjpwYXNz',
        'sk_secret_key',
        'secretcookie_val',
        envelopeB64,
      ]) {
        expect(redacted, isNot(contains(secret)));
      }
      expect(redacted, contains('status_code=200'));
      expect(redacted, contains(kRedactedPlaceholder));

      final setCookieRedacted = redactDevText(
        'Set-Cookie: PHPSESSID=setcookie_val; Path=/; HttpOnly',
      );
      expect(setCookieRedacted, isNot(contains('setcookie_val')));
      expect(setCookieRedacted, contains(kRedactedPlaceholder));

      final mapLogRedacted = redactDevText(
        '{refresh_token: rt_secret, api-key=ak_secret, code-verifier=cv_secret, ok: true}',
      );
      for (final secret in const ['rt_secret', 'ak_secret', 'cv_secret']) {
        expect(mapLogRedacted, isNot(contains(secret)));
      }
      expect(mapLogRedacted, contains('ok: true'));

      final map = redactDevMap({
        'accessToken': 'abc',
        'refreshToken': 'def',
        'code_verifier': 'pkce_secret',
        'code': 'oauth_code_secret',
        'PHPSESSID': 'sess_secret',
        'cookie': 'PHPSESSID=xyz',
        'Set-Cookie': 'a=b',
        'transferEnvelope': {'cipher': 'secret'},
        'nested': [
          {'x-parfait-workbench-token': 'wb123', 'route': '/recommended'},
        ],
      });
      final encoded = jsonEncode(map);
      for (final secret in [
        'abc',
        'def',
        'pkce_secret',
        'oauth_code_secret',
        'sess_secret',
        'PHPSESSID=xyz',
        'a=b',
        'secret',
        'wb123',
      ]) {
        expect(encoded, isNot(contains(secret)));
      }
      expect(encoded, contains('/recommended'));
    },
  );

  test(
    'resolveDesktopDevRootFromEnv resolves desktop roots without creating prod dirs',
    () async {
      final sandbox = testTempDir('parfait_env_root_');

      final winRoot = AppStoragePaths.resolveDesktopDevRootFromEnv(
        {'APPDATA': r'C:\Users\dev\AppData\Roaming'},
        isWindows: true,
        isLinux: false,
        isMacOS: false,
      );
      expect(
        winRoot?.path,
        r'C:\Users\dev\AppData\Roaming\io.github.lopution\parfait-dev\profiles',
      );

      final linuxProdDir = Directory(
        p.join(sandbox.path, 'io.github.lopution.parfait'),
      );
      final linuxRoot = AppStoragePaths.resolveDesktopDevRootFromEnv(
        {'XDG_DATA_HOME': sandbox.path},
        isWindows: false,
        isLinux: true,
        isMacOS: false,
      );
      expect(linuxRoot?.path, p.join(sandbox.path, 'parfait-dev', 'profiles'));
      expect(linuxProdDir.existsSync(), isFalse);

      final macRoot = AppStoragePaths.resolveDesktopDevRootFromEnv(
        {'HOME': '/Users/dev'},
        isWindows: false,
        isLinux: false,
        isMacOS: true,
      );
      expect(
        macRoot?.path,
        '/Users/dev/Library/Application Support/parfait-dev/profiles',
      );
    },
  );

  test(
    'corrupt dev credential files fail without leaking plaintext tokens (ERR-06)',
    () async {
      final sandbox = testTempDir('parfait_corrupt_cred_');

      final credDir = Directory(p.join(sandbox.path, 'credentials'));
      final pixivDir = Directory(p.join(credDir.path, 'pixiv'))
        ..createSync(recursive: true);
      final encoded = base64UrlEncode(
        utf8.encode('900001'),
      ).replaceAll('=', '');
      File(
        p.join(pixivDir.path, '$encoded.json'),
      ).writeAsStringSync('{"accessToken":"leaked_secret_token", broken');
      File(
        p.join(credDir.path, 'translation.json'),
      ).writeAsStringSync('{"baiduSecret":"leaked_baidu_secret", broken');

      final credStore = DevFileCredentialStore(credDir);
      await expectLater(
        credStore.read('900001'),
        throwsA(
          isA<CredentialStoreException>().having(
            (e) => e.cause.toString(),
            'cause',
            isNot(contains('leaked_secret_token')),
          ),
        ),
      );

      final trStore = DevFileTranslationCredentialStore(credDir);
      await expectLater(
        trStore.readBaidu(),
        throwsA(
          isA<TranslationCredentialsStoreException>().having(
            (e) => e.cause.toString(),
            'cause',
            isNot(contains('leaked_baidu_secret')),
          ),
        ),
      );
    },
  );

  test(
    'dev Windows WebView2 blocks CookieManager and WebView resolution when uninitialized',
    () async {
      final sandbox = testTempDir('parfait_wv_block_');
      final previous = AppStoragePaths.active;
      final paths = AppStoragePaths.dev(sandbox, profileName: 'wv');
      AppStoragePaths.setActive(paths);
      DevWebViewEnvironmentHolder.resetForTest();
      addTearDown(() {
        DevWebViewEnvironmentHolder.resetForTest();
        AppStoragePaths.setActive(previous);
      });

      await expectLater(
        DevWebViewEnvironmentHolder.prewarm(
          paths,
          (_) async => throw StateError('WebView2 missing'),
          true,
        ),
        throwsStateError,
      );
      expect(DevWebViewEnvironmentHolder.initError, isA<StateError>());
      expect(
        DevWebViewEnvironmentHolder.isUnavailableInDevWindows(
          isWindowsOverride: true,
        ),
        isTrue,
      );
      expect(
        () => DevWebViewEnvironmentHolder.resolveForWebView(
          isWindowsOverride: true,
        ),
        throwsStateError,
      );

      final trStore = DevFileTranslationCredentialStore(paths.credentialsDir!);
      await expectLater(
        retireLegacyTranslationData(trStore, isWindowsOverride: true),
        throwsStateError,
      );

      // Retry after failure succeeds, populates current/resolveForWebView,
      // and passes the isolated dev webview2 userDataFolder.
      String? capturedFolder;
      final fakeEnv = WebViewEnvironment.fromPlatform(
        platform: FakeInAppWebViewPlatform()
            .createPlatformWebViewEnvironmentStatic(),
      );
      final resolved = await DevWebViewEnvironmentHolder.prewarm(paths, (
        settings,
      ) async {
        capturedFolder = settings.userDataFolder;
        return fakeEnv;
      }, true);
      expect(identical(resolved, fakeEnv), isTrue);
      expect(identical(DevWebViewEnvironmentHolder.current, fakeEnv), isTrue);
      expect(DevWebViewEnvironmentHolder.initError, isNull);
      expect(
        DevWebViewEnvironmentHolder.isUnavailableInDevWindows(
          isWindowsOverride: true,
        ),
        isFalse,
      );
      expect(
        identical(
          DevWebViewEnvironmentHolder.resolveForWebView(
            isWindowsOverride: true,
          ),
          fakeEnv,
        ),
        isTrue,
      );
      expect(capturedFolder, paths.webViewUserDataDir!.path);
    },
  );
}
