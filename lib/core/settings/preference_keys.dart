/// All SharedPreferences keys in one place (C5b).
///
/// Values are frozen: renaming a key loses user data. New keys must be
/// versioned (`.v1` suffix style).
abstract final class PreferenceKeys {
  /// Download recovery queue (`DownloadRecoveryStore`).
  static const downloadRecovery = 'parfait.download.recovery.v1';

  /// Ugoira post-process recovery queue (`ugoiraRecoveryStoreProvider`).
  static const ugoiraRecovery = 'parfait.ugoira.recovery.v1';

  /// Updater download state (`UpdateDownloadStateStore`).
  static const updateDownload = 'parfait.update.download.v1';

  /// Updater manager recovery queue (shares the recovery schema).
  static const updateManagerRecovery = 'parfait.update.manager.recovery.v1';

  /// Epoch-ms of the last background update check (throttle window).
  static const updateAutoCheckAt = 'parfait.update.auto_check.v1';

  /// Dedupe marker for exported caption sidecars (`CaptionExporter`).
  static String captionExported(
    String? accountId,
    int illustId,
    String destinationIdentity, [
    List<String> subdirectories = const [],
  ]) =>
      'caption_exported:$accountId:$illustId:$destinationIdentity'
      '${subdirectories.isEmpty ? '' : ':${subdirectories.join('/')}'}';

  /// Versioned JSON settings blob (`PreferencesSettingsRepository`).
  static const settings = 'replica.settings.v2';

  /// Legacy settings keys migrated by the repository.
  static const legacyJson = 'settings';
  static const legacyGuideCompleted = 'replica.guide_completed';
  static const legacyLanguage = 'replica.language';
  static const legacyTheme = 'replica.theme';

  /// One-time completion flag for purging retired legacy translation secrets.
  static const legacyTranslationRetired = 'legacy_translation_retired_v1';

  /// Legacy blocked tag filter set (`BlockedTags`), migrated read-only into
  /// account-scoped local mutes without deleting the source key (PREF-01).
  static const blockedTags = 'blocked_tags';

  /// Account-scoped local mute list JSON (`MuteStore`), holding muted tags,
  /// users, works and one-time migration flags.
  static String mutesForAccount(String accountId) =>
      'parfait.mutes.v1.$accountId';

  /// Legacy account-scoped work-only mute list (`MuteStore`), kept read-only
  /// as migration source per PREF-01.
  static String legacyMutedWorksForAccount(String accountId) =>
      'muted_works_$accountId';

  /// Account metadata schema + current selection.
  static const accounts = 'replica.accounts.v1';
  static const accountsCurrent = 'replica.accounts.current.v1';

  /// Fast-route persisted addresses (`PixivFastRouteStore`).
  static const fastRoutes = 'pixiv.network.fast_routes.v1';

  /// Pixiv's origin addresses DNS named and an image proved
  /// (`PixivFastRouteStore`).
  static const originAddresses = 'pixiv.network.origin_addresses.v1';

  /// Persisted route-kind hints per network identity (`RouteKindStore`).
  static const routeKinds = 'pixiv.network.route_kinds.v1';

  /// What pixiv's image route candidates scored per network identity
  /// (`ImageRouteScoreStore`).
  static const imageRouteScores = 'pixiv.network.image_route_scores.v1';

  /// The extra Cloudflare fronts and colo labels per network identity
  /// (`ImageRouteScoreStore`).
  static const imageRouteDiscovery = 'pixiv.network.image_route_discovery.v1';

  /// Last auto-mode image-source winner per network identity
  /// (`AutoImageSource`).
  static const autoImageSource = 'pixiv.network.auto_image_source.v1';

  /// Per-account, per-series watchlist read cursor (`WatchlistReadCursor`).
  static String watchlistReadCursor(
    String accountId,
    String seriesType,
    int seriesId,
  ) => 'watchlist.read_cursor.$accountId.$seriesType.$seriesId';

  /// Novel reader typography and surface settings (`NovelReaderSettingsStore`).
  static const novelReaderSettings = 'parfait.novel.reader_settings.v1';

  /// Per-novel reading progress map (`NovelProgressStore`).
  static const novelProgress = 'parfait.novel.progress.v1';

  /// Per-series last-opened novel map (`NovelSeriesLastReadStore`).
  static const novelSeriesLastRead = 'parfait.novel.series-last.v1';

  /// The soft keyboard's height per screen shape (`KeyboardHeights`), so
  /// the comment panels match it before the keyboard has shown. JSON map.
  static const keyboardHeights = 'parfait.ui.keyboard_heights.v1';

  /// Recent search keywords, newest first (`SearchHistoryNotifier`).
  /// Device-local and shared by every account on the device.
  static const searchHistory = 'parfait.search.history.v1';

  /// Pinned search keywords preserved across history clears.
  static const searchHistoryPinned = 'parfait.search.history.pinned.v1';

  /// Pending auto-clear fingerprint + expiry for [FlutterTransferClipboard].
  static const transferClipboardState = 'parfait.transfer.clipboard.state.v1';

  /// User-adjusted secondary column width fraction in [AdaptiveTwoPane].
  static const twoPaneSecondaryFraction = 'parfait.layout.two_pane_fraction.v1';
}
