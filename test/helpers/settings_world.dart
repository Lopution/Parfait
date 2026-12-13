import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:parfait/core/network/compat/network_contracts.dart'
    show PixivDestinationRegistry;
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/platform/saf_tree.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/translation/translation_credentials.dart';
import 'package:parfait/core/translation/translation_transport.dart';

import 'restricted_compat_support.dart' show FakeResolver;

export 'fake_settings.dart';

class FakeSafTreePicker implements SafTreePicker {
  FakeSafTreePicker([this.answers = const []]);

  final List<String?> answers;
  var calls = 0;

  @override
  Future<String?> pickTree() async {
    final index = calls++;
    if (index < answers.length) return answers[index];
    return null;
  }
}

/// A translation engine that records each source text and answers
/// [answer] of it (the text itself by default).
class RecordingTranslationEngine
    with SequentialBatchTranslation
    implements TranslationTransport {
  RecordingTranslationEngine([this.answer = _echo]);

  final String Function(String text) answer;
  final sources = <String>[];

  static String _echo(String text) => text;

  @override
  Future<String> translate(
    String text, {
    required String targetLanguage,
  }) async {
    sources.add(text);
    return answer(text);
  }
}

/// In-memory credential store — the root-page summary only exercises the
/// `hasX()` existence probes, but the full surface is implemented so the
/// fake stays usable if more assertions appear.
class FakeTranslationStore implements TranslationCredentialStore {
  BaiduTranslationCredentials? baidu;
  LlmTranslationCredentials? llm;

  @override
  Future<BaiduTranslationCredentials?> readBaidu() async => baidu;

  @override
  Future<void> writeBaidu(BaiduTranslationCredentials credentials) async {
    baidu = credentials;
  }

  @override
  Future<LlmTranslationCredentials?> readLlm() async => llm;

  @override
  Future<void> writeLlm(LlmTranslationCredentials credentials) async {
    llm = credentials;
  }

  @override
  Future<bool> hasBaidu() async => baidu != null;

  @override
  Future<bool> hasLlm() async => llm != null;

  @override
  Future<void> deleteBaidu() async => baidu = null;

  @override
  Future<void> deleteLlm() async => llm = null;

  @override
  Future<void> deleteAll() async {
    baidu = null;
    llm = null;
  }

  @override
  Future<void> retireLegacyWebSession() async {}
}

/// Settings past onboarding with a fixed language, theme and image source.
AppSettings baseTestSettings({String languageTag = 'en-US'}) => AppSettings(
  guideCompleted: true,
  languageTag: languageTag,
  themeCode: AppSettings.lightTheme,
  imageSource: AppSettings.normalImageSource,
);

/// Records requests and answers `{}` (or throws [failure]).
class RecordingClient extends http.BaseClient {
  final requests = <http.BaseRequest>[];
  Object? failure;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final failure = this.failure;
    if (failure != null) throw failure;
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode('{}')),
      200,
      request: request,
    );
  }
}

/// A network policy whose every route resolves and answers locally: for
/// pages that read network state without exercising it.
NetworkAccessPolicy stubNetworkPolicy() => NetworkAccessPolicy(
  registry: PixivDestinationRegistry(),
  resolver: FakeResolver([InternetAddress('93.184.216.34')]),
  transportOverride: PolicyTransportOverride.client(RecordingClient()),
);
