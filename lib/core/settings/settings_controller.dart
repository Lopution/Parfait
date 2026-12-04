import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'shared_preferences.dart';

import '../bookmark/bookmark_models.dart';
import '../download/download_destination.dart';
import '../download/naming_rule.dart';
import '../errors/no_retry.dart';
import '../reverse_image/reverse_image_engine.dart';
import '../search/search_models.dart';
import 'app_settings.dart';
import 'arrangement.dart';
import 'network_endpoint_validation.dart';
import 'settings_repository.dart';

/// Error raised after a settings mutation failed to persist.
///
/// The controller leaves the previous [AppSettings] exposed, so callers can
/// show this error and the UI never claims a value that was not written.
class SettingsWriteException implements Exception {
  const SettingsWriteException(this.cause, this.stackTrace);

  final Object cause;
  final StackTrace stackTrace;

  @override
  String toString() => 'SettingsWriteException($cause)';
}

class SettingsController extends AsyncNotifier<AppSettings> {
  Future<void> _writeTail = Future<void>.value();
  AppSettings? _current;
  Future<AppSettings>? _loading;
  Completer<void>? _disposedSignal;

  @override
  Future<AppSettings> build() {
    final buildRef = ref;
    final repository = buildRef.watch(settingsRepositoryProvider);
    final disposed = _disposedSignal = Completer<void>();
    buildRef.onDispose(() {
      if (!disposed.isCompleted) disposed.complete();
    });
    _current = null;
    final load = _loadSettings(repository, buildRef);
    _loading = load;
    return load;
  }

  Future<AppSettings> _loadSettings(
    SettingsRepository repository,
    Ref buildRef,
  ) async {
    final settings = await repository.load();
    if (buildRef.mounted) {
      _current = settings;
    }
    return settings;
  }

  /// Re-hydrates settings after a visible read failure.
  Future<void> reload() async {
    final operationRef = ref;
    if (!operationRef.mounted) return;
    state = const AsyncLoading<AppSettings>();
    final next = await AsyncValue.guard(build);
    if (!operationRef.mounted) return;
    state = next;
  }

  Future<void> selectLanguage(String languageTag) =>
      _update((settings) => settings.copyWith(languageTag: languageTag));

  Future<void> selectTheme(int themeCode) {
    if (![
      AppSettings.darkTheme,
      AppSettings.lightTheme,
      AppSettings.systemTheme,
    ].contains(themeCode)) {
      throw ArgumentError.value(themeCode, 'themeCode');
    }
    return _update((settings) => settings.copyWith(themeCode: themeCode));
  }

  Future<void> setFollowSystemColors(bool enabled) =>
      _update((settings) => settings.copyWith(followSystemColors: enabled));

  Future<void> setPureBlackDarkMode(bool enabled) =>
      _update((settings) => settings.copyWith(pureBlackDarkMode: enabled));

  Future<void> setFloatingBottomBar(bool enabled) =>
      _update((settings) => settings.copyWith(floatingBottomBar: enabled));

  Future<void> updateAppearance(
    ThemeAppearanceSettings Function(ThemeAppearanceSettings current) transform,
  ) => _update(
    (settings) => settings.copyWith(appearance: transform(settings.appearance)),
  );

  Future<void> completeGuide() =>
      _update((settings) => settings.copyWith(guideCompleted: true));

  Future<void> acknowledgeLoginProxyNotice() => _update(
    (settings) => settings.copyWith(loginProxyNoticeAcknowledged: true),
  );

  Future<void> selectImageSource(String imageSource) {
    if (!ImageMirror.isValidSource(imageSource)) {
      throw ArgumentError.value(imageSource, 'imageSource');
    }
    return _update((settings) => settings.copyWith(imageSource: imageSource));
  }

  Future<void> selectUpdateSource(String updateSource) {
    if (!UpdateMirror.isValidSetting(updateSource)) {
      throw ArgumentError.value(updateSource, 'updateSource');
    }
    return _update((settings) => settings.copyWith(updateSource: updateSource));
  }

  Future<void> setPreviewQuality(PreviewQuality quality) =>
      _update((settings) => settings.copyWith(previewQuality: quality));

  Future<void> setFeedDensity(FeedDensity density) =>
      _update((settings) => settings.copyWith(feedDensity: density));

  Future<void> setDesktopDetailMode(DesktopDetailMode mode) =>
      _update((settings) => settings.copyWith(desktopDetailMode: mode));

  Future<void> setViewQuality(ViewQuality quality) =>
      _update((settings) => settings.copyWith(viewQuality: quality));

  Future<void> setDetailQuality(DetailQuality quality) =>
      _update((settings) => settings.copyWith(detailQuality: quality));

  Future<void> setNovelImageQuality(DetailQuality quality) =>
      _update((settings) => settings.copyWith(novelImageQuality: quality));

  Future<void> setNetworkMode(NetworkMode mode) =>
      _update((settings) => settings.copyWith(networkMode: mode));

  Future<void> setDohEnabled(bool enabled) =>
      _update((settings) => settings.copyWith(enableDoh: enabled));

  Future<void> setEchFrontHost(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return _update(
        (settings) =>
            settings.copyWith(echFrontHost: AppSettings.defaultEchFrontHost),
      );
    }
    final normalized = normalizeEchFrontHost(trimmed);
    if (normalized == null) return Future<void>.value();
    return _update((settings) => settings.copyWith(echFrontHost: normalized));
  }

  Future<void> setDohEndpointOverride(String? value) {
    if (value == null || value.trim().isEmpty) {
      return _update(
        (settings) => settings.copyWith(dohEndpointOverride: null),
      );
    }
    final normalized = normalizeDohEndpointOverride(value);
    if (normalized == null) return Future<void>.value();
    return _update(
      (settings) => settings.copyWith(dohEndpointOverride: normalized),
    );
  }

  Future<void> setHistoryEnabled(bool enabled) =>
      _update((settings) => settings.copyWith(enableHistory: enabled));

  Future<void> setPixivHistoryEnabled(bool enabled) =>
      _update((settings) => settings.copyWith(enablePixivHistory: enabled));

  Future<void> setLocalBlockR18(bool enabled) =>
      _update((settings) => settings.copyWith(enableLocalBlockR18: enabled));

  Future<void> setLocalBlockAI(bool enabled) =>
      _update((settings) => settings.copyWith(enableLocalBlockAI: enabled));

  Future<void> selectReverseImageEngine(ReverseImageEngine engine) =>
      _update((settings) => settings.copyWith(reverseImageEngine: engine));

  /// Persists [filters] as the default for its own type — each artwork
  /// type owns one set, so only the matching field is overwritten.
  Future<void> setSearchFilters(SearchFilters filters) => _update(
    (settings) => switch (filters) {
      final IllustSearchFilters f => settings.copyWith(searchIllustFilters: f),
      final NovelSearchFilters f => settings.copyWith(searchNovelFilters: f),
    },
  );

  Future<void> setHideMuted(bool enabled) =>
      _update((settings) => settings.copyWith(hideMuted: enabled));

  Future<void> setRecommendationMode(RecommendationMode mode) =>
      _update((settings) => settings.copyWith(recommendationMode: mode));

  Future<void> setRecommendationExploration(ExplorationTilt tilt) =>
      _update((settings) => settings.copyWith(recommendationExploration: tilt));

  Future<void> setReduceMotion(bool enabled) =>
      _update((settings) => settings.copyWith(reduceMotion: enabled));

  Future<void> setAnimationSpeed(AnimationSpeed speed) =>
      _update((settings) => settings.copyWith(animationSpeed: speed));

  Future<void> setPressFeedback(bool enabled) =>
      _update((settings) => settings.copyWith(pressFeedback: enabled));

  Future<void> setHapticStrength(HapticStrength strength) =>
      _update((settings) => settings.copyWith(hapticStrength: strength));

  Future<void> selectTranslationProvider(TranslationProvider provider) =>
      _update((settings) => settings.copyWith(translateIndex: provider.code));

  Future<void> selectIndexTranslateModel(IndexTranslateModel model) =>
      _update((settings) => settings.copyWith(indexTranslateModel: model));

  Future<void> setIndexTranslateThinking(bool enabled) =>
      _update((settings) => settings.copyWith(indexTranslateThinking: enabled));

  Future<void> setMaxDownloadCount(int count) {
    if (count < 1 || count > 10) {
      throw ArgumentError.value(count, 'count', 'must be between 1 and 10');
    }
    return _update((settings) => settings.copyWith(maxDownloadCount: count));
  }

  Future<void> setDownloadDestination(DownloadDestination destination) =>
      _update(
        (settings) => settings.copyWith(downloadDestination: destination),
      );

  Future<void> setNovelExportSafTreeUri(String? treeUri) {
    final normalized = treeUri?.trim();
    return _update(
      (settings) => settings.copyWith(
        novelExportSafTreeUri: normalized == null || normalized.isEmpty
            ? null
            : normalized,
      ),
    );
  }

  Future<void> setNamingRule(NamingRule rule) =>
      _update((settings) => settings.copyWith(namingRule: rule));

  Future<void> setDownloadCaption(bool enabled) =>
      _update((settings) => settings.copyWith(downloadCaption: enabled));

  Future<void> setDownloadSubfolderMode(DownloadSubfolderMode mode) =>
      _update((settings) => settings.copyWith(downloadSubfolderMode: mode));

  Future<void> setDownloadMultiPageSubfolder(bool enabled) => _update(
    (settings) => settings.copyWith(downloadMultiPageSubfolder: enabled),
  );

  Future<void> setDownloadPadPageNumbers(bool enabled) =>
      _update((settings) => settings.copyWith(downloadPadPageNumbers: enabled));

  /// Null restores the default ranking categories.
  Future<void> setIllustRankingArrangement(List<ArrangedEntry>? entries) =>
      _update(
        (settings) => settings.copyWith(illustRankingArrangement: entries),
      );

  Future<void> setNovelRankingArrangement(List<ArrangedEntry>? entries) =>
      _update(
        (settings) => settings.copyWith(novelRankingArrangement: entries),
      );

  Future<void> setIllustRankingLastMode(String apiValue) =>
      _update((settings) => settings.copyWith(illustRankingLastMode: apiValue));

  Future<void> setNovelRankingLastMode(String apiValue) =>
      _update((settings) => settings.copyWith(novelRankingLastMode: apiValue));

  Future<void> setHomeArrangement(List<ArrangedEntry>? entries) =>
      _update((settings) => settings.copyWith(homeArrangement: entries));

  Future<void> setHomeStartPage(String? startPage) =>
      _update((settings) => settings.copyWith(homeStartPage: startPage));

  Future<void> setLastHomeDestination(String name) =>
      _update((settings) => settings.copyWith(lastHomeDestination: name));

  Future<void> setInterfaceForm(InterfaceForm form) =>
      _update((settings) => settings.copyWith(interfaceForm: form));

  Future<void> setRailExpanded(bool expanded) =>
      _update((settings) => settings.copyWith(railExpanded: expanded));

  Future<void> setCloseToTray(bool enabled) =>
      _update((settings) => settings.copyWith(closeToTray: enabled));

  Future<void> setDefaultBookmarkRestrict(BookmarkRestrict restrict) => _update(
    (settings) => settings.copyWith(defaultBookmarkRestrict: restrict),
  );

  Future<void> setBookmarkAttachWorkTags(bool enabled) =>
      _update((settings) => settings.copyWith(bookmarkAttachWorkTags: enabled));

  /// The desktop window's place, saved when it moves, resizes or maximizes
  /// ends (debounced by the window binding). Desktop only; a no-op call
  /// elsewhere still writes the same values harmlessly.
  Future<void> setWindowGeometry({
    double? width,
    double? height,
    double? x,
    double? y,
    required bool maximized,
  }) => _update(
    (settings) => settings.copyWith(
      windowWidth: width ?? settings.windowWidth,
      windowHeight: height ?? settings.windowHeight,
      windowX: x ?? settings.windowX,
      windowY: y ?? settings.windowY,
      windowMaximized: maximized,
    ),
  );

  /// Whole-object replace used by backup import. Per-field validation
  /// already happened in [AppSettings.fromJson]; the write goes through
  /// the same serialized persistence path as every other change.
  Future<void> replaceAll(AppSettings settings) => _update((_) => settings);

  Future<AppSettings?> _readyCurrent(Ref operationRef) {
    if (_current case final ready?) return Future<AppSettings?>.value(ready);
    final loading = _loading;
    if (loading == null) return Future<AppSettings?>.value(null);
    final outcome = Completer<AppSettings?>();
    unawaited(
      loading.then(
        (settings) {
          if (!outcome.isCompleted) outcome.complete(settings);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!outcome.isCompleted) {
            if (!operationRef.mounted) {
              outcome.complete(null);
            } else {
              outcome.completeError(error, stackTrace);
            }
          }
        },
      ),
    );
    if (_disposedSignal case final disposed?) {
      unawaited(
        disposed.future.then((_) {
          if (!outcome.isCompleted) outcome.complete(null);
        }),
      );
    }
    return outcome.future;
  }

  Future<void> _update(AppSettings Function(AppSettings) transform) {
    final operationRef = ref;
    if (!operationRef.mounted) return Future<void>.value();
    final repository = operationRef.read(settingsRepositoryProvider);

    final operation = _writeTail.then((_) async {
      if (!operationRef.mounted) return;
      final current = await _readyCurrent(operationRef);
      if (current == null || !operationRef.mounted) return;
      final candidate = transform(current);
      try {
        await repository.save(candidate);
      } on Object catch (error, stackTrace) {
        // Container/notifier disposal during teardown cancels listeners; do not
        // report teardown races as storage write errors.
        if (!operationRef.mounted) return;
        throw SettingsWriteException(error, stackTrace);
      }
      if (!operationRef.mounted) return;
      _current = candidate;
      state = AsyncData(candidate);
    });
    // A failed write must not poison later independent writes. The failed
    // operation itself is still returned to the caller and remains visible.
    _writeTail = operation.then<void>((_) {}, onError: (_, _) {});
    return operation;
  }
}

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  return PreferencesSettingsRepository(
    preferences: ref.watch(sharedPreferencesProvider),
  );
});

final settingsProvider = AsyncNotifierProvider<SettingsController, AppSettings>(
  SettingsController.new,
  retry: noRetry,
);

// Fine-grained typed providers are the only dependency surface consumers
// need. During startup they expose the same safe defaults as AppSettings.
final appThemeModeProvider = Provider<AppThemeMode>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.appThemeMode ?? AppThemeMode.system,
    ),
  );
});

/// The PC rail as the user last left it; null until toggled.
final railExpandedProvider = Provider<bool?>((ref) {
  return ref.watch(
    settingsProvider.select((async) => async.value?.railExpanded),
  );
});

final feedDensityProvider = Provider<FeedDensity>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.feedDensity ?? FeedDensity.standard,
    ),
  );
});

final desktopDetailModeProvider = Provider<DesktopDetailMode>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.desktopDetailMode ?? DesktopDetailMode.modal,
    ),
  );
});

final previewQualityProvider = Provider<PreviewQuality>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.previewQuality ?? PreviewQuality.medium,
    ),
  );
});

final viewQualityProvider = Provider<ViewQuality>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.viewQuality ?? ViewQuality.original,
    ),
  );
});

final novelImageQualityProvider = Provider<DetailQuality>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.novelImageQuality ?? DetailQuality.large,
    ),
  );
});

/// Detail-page main image quality (三档之详情档).
final detailQualityProvider = Provider<DetailQuality>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.detailQuality ?? DetailQuality.large,
    ),
  );
});

/// Selected network mode; the only persisted piece of the D3 choice.
final networkModeProvider = Provider<NetworkMode>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.networkMode ?? NetworkMode.automatic,
    ),
  );
});

/// Download destination (D5) consumed by request normalization.
final downloadDestinationProvider = Provider<DownloadDestination>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.downloadDestination ?? DownloadDestination.builtin,
    ),
  );
});

/// Optional SAF / custom folder URI override for novel `.txt` exports.
final novelExportSafTreeUriProvider = Provider<String?>((ref) {
  return ref.watch(
    settingsProvider.select((async) => async.value?.novelExportSafTreeUri),
  );
});

/// Effective destination for novel `.txt` exports: uses the dedicated
/// folder when configured, otherwise follows [downloadDestinationProvider].
final novelExportDestinationProvider = Provider<DownloadDestination>((ref) {
  final uri = ref.watch(novelExportSafTreeUriProvider);
  if (uri != null && uri.isNotEmpty) {
    return DownloadDestination.safFolder(uri);
  }
  return ref.watch(downloadDestinationProvider);
});

/// Caption sidecar export toggle.
final downloadCaptionProvider = Provider<bool>((ref) {
  return ref.watch(
    settingsProvider.select((async) => async.value?.downloadCaption ?? false),
  );
});

/// Subfolder grouping preset for downloads (ignored on iOS Photos).
final downloadSubfolderModeProvider = Provider<DownloadSubfolderMode>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.downloadSubfolderMode ?? DownloadSubfolderMode.none,
    ),
  );
});

/// Whether multi-page artworks download into a per-work subfolder.
final downloadMultiPageSubfolderProvider = Provider<bool>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.downloadMultiPageSubfolder ?? false,
    ),
  );
});

/// Whether `{page}`, `{page1}`, and `{series_order}` are zero-padded.
final downloadPadPageNumbersProvider = Provider<bool>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.downloadPadPageNumbers ?? false,
    ),
  );
});

/// Default visibility for quick-bookmark and new bookmark sheets.
final defaultBookmarkRestrictProvider = Provider<BookmarkRestrict>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.defaultBookmarkRestrict ?? BookmarkRestrict.public,
    ),
  );
});

/// Whether quick-bookmark and new bookmark sheets pre-attach cached work tags.
final bookmarkAttachWorkTagsProvider = Provider<bool>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.bookmarkAttachWorkTags ?? false,
    ),
  );
});

/// File naming rule (D6; preset or bounded custom template).
final namingRuleProvider = Provider<NamingRule>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.namingRule ?? NamingRule.defaultRule,
    ),
  );
});

final localHistoryEnabledProvider = Provider<bool>((ref) {
  return ref.watch(
    settingsProvider.select((async) => async.value?.enableHistory ?? true),
  );
});

final pixivHistoryEnabledProvider = Provider<bool>((ref) {
  return ref.watch(
    settingsProvider.select((async) => async.value?.enablePixivHistory ?? true),
  );
});

final translationProvider = Provider<TranslationProvider>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.translationProvider ?? TranslationProvider.disabled,
    ),
  );
});

final indexTranslateModelProvider = Provider<IndexTranslateModel>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.indexTranslateModel ??
          IndexTranslateModel.thirtyFiveBA3B,
    ),
  );
});

final indexTranslateThinkingProvider = Provider<bool>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.indexTranslateThinking ?? false,
    ),
  );
});

final maxDownloadCountProvider = Provider<int>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.maxDownloadCount ?? AppSettings.defaultMaxDownloadCount,
    ),
  );
});

/// Whether the strict network tier may use DoH.
final dohEnabledProvider = Provider<bool>((ref) {
  return ref.watch(
    settingsProvider.select((async) => async.value?.enableDoh ?? true),
  );
});

/// Effective DoH endpoint list: the user override (comma-separated) when
/// set, otherwise the built-in IP-literal endpoints.
final dohEndpointsProvider = Provider<List<String>>((ref) {
  final override = ref.watch(
    settingsProvider.select((async) => async.value?.dohEndpointOverride),
  );
  final parsed = parseDohEndpointList(override);
  return parsed.isEmpty ? AppSettings.defaultDohEndpoints : parsed;
});

/// Persisted reverse-image engine choice (page seeds its session from it).
final reverseImageEngineProvider = Provider<ReverseImageEngine>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.reverseImageEngine ?? ReverseImageEngine.sauceNao,
    ),
  );
});

/// Persisted illustration-search filter defaults — every artwork search
/// entry point (input page, tag taps, trend chips) starts a search session
/// from these.
final searchIllustFiltersProvider = Provider<IllustSearchFilters>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.searchIllustFilters ?? IllustSearchFilters.defaults,
    ),
  );
});

/// Persisted novel-search filter defaults — same contract as
/// [searchIllustFiltersProvider] for the novel type's own dimensions.
final searchNovelFiltersProvider = Provider<NovelSearchFilters>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.searchNovelFilters ?? NovelSearchFilters.defaults,
    ),
  );
});

/// The host that last won the auto-mode race on the current network
/// identity. Null until the first race resolves — auto mode passes URLs
/// through unchanged meanwhile (direct semantics).
final autoImageSourceWinnerProvider =
    NotifierProvider<_AutoImageSourceWinner, String?>(
      _AutoImageSourceWinner.new,
    );

class _AutoImageSourceWinner extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? host) => state = host;
}

/// Image-purpose allowlist for the destination registry. Split from
/// [imageMirrorProvider] so the network policy does not rebuild (and
/// re-race) when the auto winner changes — auto mode's allowlist is the
/// constant candidate set regardless of which host currently wins.
final imageMirrorAllowlistProvider = Provider<Set<String>>((ref) {
  final source = ref.watch(
    settingsProvider.select(
      (async) => async.value?.imageSource ?? AppSettings.defaultImageSource,
    ),
  );
  return ImageMirror.of(source).extraHosts;
});

/// Effective image-source mirror resolved from the persisted
/// `imageSource` (preset or canonical custom prefix). Consumers rebuild
/// on selection change because the select yields a String.
final imageMirrorProvider = Provider<ImageMirror>((ref) {
  final source = ref.watch(
    settingsProvider.select(
      (async) => async.value?.imageSource ?? AppSettings.defaultImageSource,
    ),
  );
  if (source == ImageSourceMode.auto.host) {
    return ImageMirror.auto(ref.watch(autoImageSourceWinnerProvider));
  }
  return ImageMirror.of(source);
});

/// ECH front host (HTTPS RR query target for ECH config).
final echFrontHostProvider = Provider<String>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.echFrontHost ?? AppSettings.defaultEchFrontHost,
    ),
  );
});

/// Active updater source (`'auto'`, `'direct'`, built-in prefix, or custom).
final updateSourceProvider = Provider<String>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.updateSource ?? UpdateMirror.defaultSetting,
    ),
  );
});

/// Remembered custom updater mirror prefix, if the user ever configured one.
final customUpdateSourceProvider = Provider<String?>((ref) {
  return ref.watch(
    settingsProvider.select((async) => async.value?.customUpdateSource),
  );
});

/// Home recommended feed mode (official vs on-device personalized).
final recommendationModeProvider = Provider<RecommendationMode>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.recommendationMode ?? RecommendationMode.official,
    ),
  );
});

/// Personalized feed balance between deep preference match and discovery.
final recommendationExplorationProvider = Provider<ExplorationTilt>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.recommendationExploration ?? ExplorationTilt.balanced,
    ),
  );
});
