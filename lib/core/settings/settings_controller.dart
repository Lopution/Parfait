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

  Future<void> selectTheme(int themeCode) {
    if (![
      AppSettings.darkTheme,
      AppSettings.lightTheme,
      AppSettings.systemTheme,
    ].contains(themeCode)) {
      throw ArgumentError.value(themeCode, 'themeCode');
    }
    return patch((settings) => settings.copyWith(themeCode: themeCode));
  }

  Future<void> updateAppearance(
    ThemeAppearanceSettings Function(ThemeAppearanceSettings current) transform,
  ) => patch(
    (settings) => settings.copyWith(appearance: transform(settings.appearance)),
  );

  Future<void> selectImageSource(String imageSource) {
    if (!ImageMirror.isValidSource(imageSource)) {
      throw ArgumentError.value(imageSource, 'imageSource');
    }
    return patch((settings) => settings.copyWith(imageSource: imageSource));
  }

  Future<void> selectUpdateSource(String updateSource) {
    if (!UpdateMirror.isValidSetting(updateSource)) {
      throw ArgumentError.value(updateSource, 'updateSource');
    }
    return patch((settings) => settings.copyWith(updateSource: updateSource));
  }

  Future<void> setEchFrontHost(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return patch(
        (settings) =>
            settings.copyWith(echFrontHost: AppSettings.defaultEchFrontHost),
      );
    }
    final normalized = normalizeEchFrontHost(trimmed);
    if (normalized == null) return Future<void>.value();
    return patch((settings) => settings.copyWith(echFrontHost: normalized));
  }

  Future<void> setDohEndpointOverride(String? value) {
    if (value == null || value.trim().isEmpty) {
      return patch((settings) => settings.copyWith(dohEndpointOverride: null));
    }
    final normalized = normalizeDohEndpointOverride(value);
    if (normalized == null) return Future<void>.value();
    return patch(
      (settings) => settings.copyWith(dohEndpointOverride: normalized),
    );
  }

  /// Persists [filters] as the default for its own type — each artwork
  /// type owns one set, so only the matching field is overwritten.
  Future<void> setSearchFilters(SearchFilters filters) => patch(
    (settings) => switch (filters) {
      final IllustSearchFilters f => settings.copyWith(searchIllustFilters: f),
      final NovelSearchFilters f => settings.copyWith(searchNovelFilters: f),
    },
  );

  Future<void> setMaxDownloadCount(int count) {
    if (count < 1 || count > 10) {
      throw ArgumentError.value(count, 'count', 'must be between 1 and 10');
    }
    return patch((settings) => settings.copyWith(maxDownloadCount: count));
  }

  Future<void> setNovelExportSafTreeUri(String? treeUri) {
    final normalized = treeUri?.trim();
    return patch(
      (settings) => settings.copyWith(
        novelExportSafTreeUri: normalized == null || normalized.isEmpty
            ? null
            : normalized,
      ),
    );
  }

  /// The desktop window's place, saved when it moves, resizes or maximizes
  /// ends (debounced by the window binding). Desktop only; a no-op call
  /// elsewhere still writes the same values harmlessly.
  Future<void> setWindowGeometry({
    double? width,
    double? height,
    double? x,
    double? y,
    required bool maximized,
  }) => patch(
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
  Future<void> replaceAll(AppSettings settings) => patch((_) => settings);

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

  /// Applies [transform] to the current persisted [AppSettings] in serial
  /// order, saving before updating in-memory state.
  ///
  /// Fields normalized only by controller setters (`echFrontHost`,
  /// `dohEndpointOverride`) must use their dedicated setters unless resetting
  /// to defaults.
  Future<void> patch(AppSettings Function(AppSettings) transform) {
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

Provider<T> _setting<T>(T Function(AppSettings? s) read) => Provider<T>(
  (ref) => ref.watch(settingsProvider.select((async) => read(async.value))),
);

// Fine-grained typed providers are the only dependency surface consumers
// need. During startup they expose the same safe defaults as AppSettings.
final appThemeModeProvider = _setting(
  (s) => s?.appThemeMode ?? AppThemeMode.system,
);

/// The PC rail as the user last left it; null until toggled.
final railExpandedProvider = _setting((s) => s?.railExpanded);

final feedDensityProvider = _setting(
  (s) => s?.feedDensity ?? FeedDensity.standard,
);

final desktopDetailModeProvider = _setting(
  (s) => s?.desktopDetailMode ?? DesktopDetailMode.modal,
);

final previewQualityProvider = _setting(
  (s) => s?.previewQuality ?? PreviewQuality.medium,
);

final viewQualityProvider = _setting(
  (s) => s?.viewQuality ?? ViewQuality.original,
);

final novelImageQualityProvider = _setting(
  (s) => s?.novelImageQuality ?? DetailQuality.large,
);

/// Detail-page main image quality (三档之详情档).
final detailQualityProvider = _setting(
  (s) => s?.detailQuality ?? DetailQuality.large,
);

/// Selected network mode; the only persisted piece of the D3 choice.
final networkModeProvider = _setting(
  (s) => s?.networkMode ?? NetworkMode.automatic,
);

/// Download destination (D5) consumed by request normalization.
final downloadDestinationProvider = _setting(
  (s) => s?.downloadDestination ?? DownloadDestination.builtin,
);

/// Optional SAF / custom folder URI override for novel `.txt` exports.
final novelExportSafTreeUriProvider = _setting((s) => s?.novelExportSafTreeUri);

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
final downloadCaptionProvider = _setting((s) => s?.downloadCaption ?? false);

/// Subfolder grouping preset for downloads (ignored on iOS Photos).
final downloadSubfolderModeProvider = _setting(
  (s) => s?.downloadSubfolderMode ?? DownloadSubfolderMode.none,
);

/// Whether multi-page artworks download into a per-work subfolder.
final downloadMultiPageSubfolderProvider = _setting(
  (s) => s?.downloadMultiPageSubfolder ?? false,
);

/// Whether `{page}`, `{page1}`, and `{series_order}` are zero-padded.
final downloadPadPageNumbersProvider = _setting(
  (s) => s?.downloadPadPageNumbers ?? false,
);

/// Default visibility for quick-bookmark and new bookmark sheets.
final defaultBookmarkRestrictProvider = _setting(
  (s) => s?.defaultBookmarkRestrict ?? BookmarkRestrict.public,
);

/// Whether quick-bookmark and new bookmark sheets pre-attach cached work tags.
final bookmarkAttachWorkTagsProvider = _setting(
  (s) => s?.bookmarkAttachWorkTags ?? false,
);

/// File naming rule (D6; preset or bounded custom template).
final namingRuleProvider = _setting(
  (s) => s?.namingRule ?? NamingRule.defaultRule,
);

final localHistoryEnabledProvider = _setting((s) => s?.enableHistory ?? true);

final pixivHistoryEnabledProvider = _setting(
  (s) => s?.enablePixivHistory ?? true,
);

final translationProvider = _setting(
  (s) => s?.translationProvider ?? TranslationProvider.disabled,
);

final indexTranslateModelProvider = _setting(
  (s) => s?.indexTranslateModel ?? IndexTranslateModel.thirtyFiveBA3B,
);

final indexTranslateThinkingProvider = _setting(
  (s) => s?.indexTranslateThinking ?? false,
);

final maxDownloadCountProvider = _setting(
  (s) => s?.maxDownloadCount ?? AppSettings.defaultMaxDownloadCount,
);

/// Whether the strict network tier may use DoH.
final dohEnabledProvider = _setting((s) => s?.enableDoh ?? true);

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
final reverseImageEngineProvider = _setting(
  (s) => s?.reverseImageEngine ?? ReverseImageEngine.sauceNao,
);

/// Persisted illustration-search filter defaults — every artwork search
/// entry point (input page, tag taps, trend chips) starts a search session
/// from these.
final searchIllustFiltersProvider = _setting(
  (s) => s?.searchIllustFilters ?? IllustSearchFilters.defaults,
);

/// Persisted novel-search filter defaults — same contract as
/// [searchIllustFiltersProvider] for the novel type's own dimensions.
final searchNovelFiltersProvider = _setting(
  (s) => s?.searchNovelFilters ?? NovelSearchFilters.defaults,
);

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
final echFrontHostProvider = _setting(
  (s) => s?.echFrontHost ?? AppSettings.defaultEchFrontHost,
);

/// Active updater source (`'auto'`, `'direct'`, built-in prefix, or custom).
final updateSourceProvider = _setting(
  (s) => s?.updateSource ?? UpdateMirror.defaultSetting,
);

/// Remembered custom updater mirror prefix, if the user ever configured one.
final customUpdateSourceProvider = _setting((s) => s?.customUpdateSource);

/// Home recommended feed mode (official vs on-device personalized).
final recommendationModeProvider = _setting(
  (s) => s?.recommendationMode ?? RecommendationMode.official,
);

/// Personalized feed balance between deep preference match and discovery.
final recommendationExplorationProvider = _setting(
  (s) => s?.recommendationExploration ?? ExplorationTilt.balanced,
);
