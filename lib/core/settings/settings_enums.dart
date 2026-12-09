/// Typed option enums persisted by [AppSettings]. Re-exported from
/// `app_settings.dart` so consumers keep a single import.
library;

T? _byCode<T>(List<T> values, int Function(T) codeOf, Object? raw) {
  if (raw is! int) return null;
  for (final value in values) {
    if (codeOf(value) == raw) return value;
  }
  return null;
}

T? _byName<T extends Enum>(List<T> values, Object? raw) =>
    raw is String ? values.asNameMap()[raw] : null;

/// Non-secret translation provider selection. Credentials, when a later
/// translation feature needs them, are referenced from secure storage only.
enum TranslationProvider {
  google(0),
  disabled(1),
  baidu(2),
  translationLlm(3),

  /// Public Bilibili Index Translate endpoint. Code 4 was the retired
  /// Doubao provider and is deliberately not reused for migration safety.
  indexTranslate(5);

  const TranslationProvider(this.code);

  final int code;

  static TranslationProvider? fromCode(Object? value) =>
      _byCode(values, (v) => v.code, value);
}

/// Public Index Translate model choices. The wire names are part of the
/// endpoint contract; the numeric codes are the local settings contract.
enum IndexTranslateModel {
  twoB(0, 'Index-Translate-2B'),
  nineB(1, 'Index-Translate-9B'),
  thirtyFiveBA3B(2, 'Index-Translate-35B-A3B');

  const IndexTranslateModel(this.code, this.modelName);

  final int code;
  final String modelName;

  static IndexTranslateModel? fromCode(Object? value) =>
      _byCode(values, (v) => v.code, value);
}

/// Preview (feed card) image quality (D4). Default [medium].
///
/// Feed APIs only provide `image_urls.medium/large` — there is no original
/// URL in list payloads, so original is deliberately not an option (an
/// "original" preview would silently show large).
enum PreviewQuality {
  medium(0),
  large(1);

  const PreviewQuality(this.code);

  final int code;

  static PreviewQuality fromCode(Object? value) {
    // Legacy saved value (code 2 = original) migrates to large: the old
    // setting already displayed large in practice.
    if (value is int && value == 2) return PreviewQuality.large;
    return _byCode(values, (v) => v.code, value) ?? PreviewQuality.medium;
  }

  /// Legacy bool migration: `true` -> large, `false` -> medium.
  static PreviewQuality fromLegacyBool(Object? value) =>
      value == true ? PreviewQuality.large : PreviewQuality.medium;
}

/// Viewer image quality (D4). Default [original].
enum ViewQuality {
  medium(0),
  large(1),
  original(2);

  const ViewQuality(this.code);

  final int code;

  static ViewQuality fromCode(Object? value) =>
      _byCode(values, (v) => v.code, value) ?? ViewQuality.original;

  /// Legacy bool migration: `true` -> original, `false` -> large.
  static ViewQuality fromLegacyBool(Object? value) =>
      value == true ? ViewQuality.original : ViewQuality.large;
}

/// Detail-page main image quality (三档之详情档). Default [large]; the
/// medium option is available for code compatibility but served as large
/// because a 540px image is unreadable as the detail hero.
enum DetailQuality {
  medium(0),
  large(1),
  original(2);

  const DetailQuality(this.code);

  final int code;

  static DetailQuality fromCode(Object? value) =>
      _byCode(values, (v) => v.code, value) ?? DetailQuality.large;
}

/// Animation speed: every UI animation length is scaled by [factor] (read
/// through `MotionTokens.resolve`). Persisted by [code], the Android page
/// transition length in milliseconds at this tier — the setting started
/// out as a page-transition speed, and keeping the code avoids a
/// migration. Unknown codes fall back to [normal]. Reduce-motion collapses
/// the resolved duration to zero regardless of the tier.
enum AnimationSpeed {
  fast(250),
  normal(350),
  slow(450);

  const AnimationSpeed(this.code);

  final int code;

  /// Multiplier on every base duration; [normal] is 1.
  double get factor => code / normal.code;

  static AnimationSpeed fromCode(Object? value) =>
      _byCode(values, (v) => v.code, value) ?? AnimationSpeed.normal;
}

/// How many columns the illustration grids fit: [standard] is two on a
/// phone, [compact] three for quick scanning, [comfortable] one for slow
/// looking. Consumed by `illustColumnsFor`. Persisted by [name].
enum FeedDensity {
  compact,
  standard,
  comfortable;

  static FeedDensity? tryFromName(Object? value) => _byName(values, value);
}

/// How opening an artwork card behaves on wide desktop viewports.
enum DesktopDetailMode {
  modal,
  inspector;

  static DesktopDetailMode? tryFromName(Object? value) =>
      _byName(values, value);
}

/// App haptic strength. [off] plays nothing; on Android the other tiers pick
/// per-device effects (primitive amplitude, predefined effect, or the
/// strength-less system constant). Persisted by [name].
enum HapticStrength {
  off,
  light,
  standard,
  strong;

  static HapticStrength? tryFromName(Object? value) => _byName(values, value);
}

/// The shell a large screen gets on a desktop (「界面形态」): [auto] is the
/// platform's own (a PC on Windows, Linux and macOS, touch on a large
/// Android screen), [touch] the touch large-screen shell on a desktop (a
/// Windows tablet, or checking that shell in a window). Offered only on
/// desktops. Persisted by [name].
enum InterfaceForm {
  auto,
  touch,
  pc;

  static InterfaceForm? tryFromName(Object? value) => _byName(values, value);
}

/// How the normal network stack routes traffic (D3). Only the user choice is
/// persisted; route memory and probe results are never saved.
enum NetworkMode {
  automatic(0),
  directOnly(1),
  compatPrefer(2);

  const NetworkMode(this.code);

  final int code;

  static NetworkMode? tryFromCode(Object? value) =>
      _byCode(values, (v) => v.code, value);

  static NetworkMode fromCode(Object? value) =>
      tryFromCode(value) ?? NetworkMode.automatic;
}

/// A non-secret pointer to a credential stored by [CredentialStore].
///
/// This object is intentionally not serializable as part of [AppSettings].
/// It identifies a secure-storage record without carrying the record's
/// token, cookie, or API key.
class SecretSettingRef {
  const SecretSettingRef(this.credentialKey);

  final String credentialKey;

  @override
  String toString() => 'SecretSettingRef(credentialKey: $credentialKey)';
}

/// Pure-Dart theme brightness preference persisted by [AppSettings].
enum AppThemeMode { system, light, dark }

/// Typed subfolder organization preset for downloaded artworks.
enum DownloadSubfolderMode {
  none,
  byArtist,
  byArtistAndSeries;

  static DownloadSubfolderMode? tryFromName(Object? value) =>
      _byName(values, value);
}

/// Bookmark visibility, mirroring the Pixiv `restrict` values.
enum BookmarkRestrict { public, private }

/// Wire value for the Pixiv `restrict` parameter.
String bookmarkRestrictWire(BookmarkRestrict restrict) =>
    restrict == BookmarkRestrict.private ? 'private' : 'public';

/// Decodes a persisted [BookmarkRestrict] wire string, keeping [fallback] on
/// missing or unknown values.
BookmarkRestrict bookmarkRestrictFromJson(
  Object? value,
  BookmarkRestrict fallback,
) => switch (value) {
  'private' => BookmarkRestrict.private,
  'public' => BookmarkRestrict.public,
  _ => fallback,
};

/// User-facing feed mode for Home Recommended (`illust` and `manga` tabs).
enum RecommendationMode {
  /// Direct pass-through of Pixiv's `/v1/illust/recommended`.
  official('official'),

  /// On-device taste profile + dual-source recall + weighted diversity rerank.
  personalized('personalized');

  const RecommendationMode(this.storageValue);

  final String storageValue;

  static RecommendationMode fromStorage(Object? value) =>
      _byName(values, value) ?? RecommendationMode.official;
}

/// Balances In-Network / close taste against Out-of-Network discovery (`OonScorer`).
enum ExplorationTilt {
  /// Favors In-Network followed artists & close taste (~10% explore slots).
  focused(
    'focused',
    relatedShare: 0.50,
    exploreRatio: 0.10,
    inNetworkMultiplier: 1.15,
    oonMultiplier: 0.88,
  ),

  /// Default balance between In-Network and Out-of-Network (~20% explore slots).
  balanced(
    'balanced',
    relatedShare: 0.35,
    exploreRatio: 0.20,
    inNetworkMultiplier: 1.00,
    oonMultiplier: 1.00,
  ),

  /// Elevates Out-of-Network discovery (~35% explore slots).
  explore(
    'explore',
    relatedShare: 0.15,
    exploreRatio: 0.35,
    inNetworkMultiplier: 0.82,
    oonMultiplier: 1.18,
  );

  const ExplorationTilt(
    this.storageValue, {
    required this.relatedShare,
    required this.exploreRatio,
    required this.inNetworkMultiplier,
    required this.oonMultiplier,
  });

  final String storageValue;
  final double relatedShare;
  final double exploreRatio;

  /// `OonScorer` multiplier applied to In-Network (`Thunder`) candidates.
  final double inNetworkMultiplier;

  /// `OonScorer` multiplier applied to Out-of-Network (`Phoenix`) candidates.
  final double oonMultiplier;

  static ExplorationTilt fromStorage(Object? value) =>
      _byName(values, value) ?? ExplorationTilt.balanced;
}
