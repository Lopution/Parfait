/// All SharedPreferences keys in one place (C5b).
///
/// Values are frozen: renaming a key loses user data. New keys must be
/// versioned (`.v1` suffix style).
abstract final class PreferenceKeys {
  /// Download recovery queue (`DownloadRecoveryStore`).
  static const String downloadRecovery = 'parfait.download.recovery.v1';

  /// Updater download state (`UpdateDownloadStateStore`).
  static const String updateDownload = 'parfait.update.download.v1';

  /// Updater manager recovery queue (shares the recovery schema).
  static const String updateManagerRecovery =
      'parfait.update.manager.recovery.v1';

  /// Epoch-ms of the last background update check (throttle window).
  static const String updateAutoCheckAt = 'parfait.update.auto_check.v1';

  /// Versioned JSON settings blob (`PreferencesSettingsRepository`).
  static const String settings = 'replica.settings.v2';

  /// Legacy settings keys migrated by the repository.
  static const String legacyJson = 'settings';
  static const String legacyGuideCompleted = 'replica.guide_completed';
  static const String legacyLanguage = 'replica.language';

  /// Legacy blocked tag filter set (`BlockedTags`), migrated read-only into
  /// account-scoped local mutes without deleting the source key (PREF-01).
  static const String blockedTags = 'blocked_tags';

  /// Account-scoped local mute list JSON (`MuteStore`), holding muted tags,
  /// users, works and one-time migration flags.
  static String mutesForAccount(String accountId) =>
      'parfait.mutes.v1.$accountId';

  /// Legacy account-scoped work-only mute list (`MuteStore`), kept read-only
  /// as migration source per PREF-01.
  static String legacyMutedWorksForAccount(String accountId) =>
      'muted_works_$accountId';

  /// Account metadata schema + current selection.
  static const String accounts = 'replica.accounts.v1';
  static const String accountsCurrent = 'replica.accounts.current.v1';

  /// Fast-route persisted addresses (`PixivFastRouteStore`).
  static const String fastRoutes = 'pixiv.network.fast_routes.v1';

  /// Pixiv's origin addresses DNS named and an image proved
  /// (`PixivFastRouteStore`).
  static const String originAddresses = 'pixiv.network.origin_addresses.v1';

  /// Persisted route-kind hints per network identity (`RouteKindStore`).
  static const String routeKinds = 'pixiv.network.route_kinds.v1';

  /// What pixiv's image route candidates scored per network identity
  /// (`ImageRouteScoreStore`).
  static const String imageRouteScores = 'pixiv.network.image_route_scores.v1';

  /// The extra Cloudflare fronts and colo labels per network identity
  /// (`ImageRouteScoreStore`).
  static const String imageRouteDiscovery =
      'pixiv.network.image_route_discovery.v1';

  /// Last auto-mode image-source winner per network identity
  /// (`AutoImageSource`).
  static const String autoImageSource = 'pixiv.network.auto_image_source.v1';

  /// Whether the user unlocked the developer entries (about-page tap
  /// gesture). Device-local by design — a UI affordance, not a synced
  /// preference.
  static const String developerOptions = 'parfait.developer_options.v1';

  /// The last Hero flights that took an unexpected endpoint, newest first
  /// (`HeroAnomalyLog`). Device-local diagnostics.
  static const String heroAnomalies = 'parfait.debug.hero_anomalies.v1';

  /// The soft keyboard's height per screen shape (`KeyboardHeights`), so
  /// the comment panels match it before the keyboard has shown. JSON map.
  static const String keyboardHeights = 'parfait.ui.keyboard_heights.v1';

  /// Recent search keywords, newest first (`SearchHistoryNotifier`).
  /// Device-local and shared by every account on the device.
  static const String searchHistory = 'parfait.search.history.v1';

  /// Pinned search keywords preserved across history clears.
  static const String searchHistoryPinned = 'parfait.search.history.pinned.v1';

  /// Pending auto-clear fingerprint + expiry for [FlutterTransferClipboard].
  static const String transferClipboardState =
      'parfait.transfer.clipboard.state.v1';

  /// User-adjusted secondary column width fraction in [AdaptiveTwoPane].
  static const String twoPaneSecondaryFraction =
      'parfait.layout.two_pane_fraction.v1';
}
