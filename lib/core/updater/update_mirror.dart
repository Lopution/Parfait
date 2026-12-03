import 'dart:io' show InternetAddress;

import 'package:meta/meta.dart';

import '../download/download_request.dart';
import '../settings/network_endpoint_validation.dart';

/// GitHub update mirror / accelerator selection (`gh-proxy` prefix style).
///
/// Rewrites only GitHub updater URLs by prepending a normalized HTTPS origin
/// prefix (`<prefix>/https://github.com/...`). All update manifests remain
/// verified by the offline P-256 signature and APK size/SHA-256/signer checks
/// regardless of which mirror transported the bytes.
abstract final class UpdateMirror {
  /// Tries direct GitHub with a short budget first, then falls back across
  /// [builtInPrefixes] so proxy-free users work out of the box.
  static const String autoValue = 'auto';

  /// Direct GitHub only; never contacts a third-party mirror host.
  static const String directValue = 'direct';

  /// Default persisted setting for fresh installs.
  static const String defaultSetting = autoValue;

  /// Canonical built-in `gh-proxy` prefixes (ordered by preference).
  /// Uses `.org` canonical hosts directly to avoid extra `.com -> .org` hops.
  static const List<String> builtInPrefixes = <String>[
    'https://gh-proxy.org',
    'https://hk.gh-proxy.org',
    'https://edgeone.gh-proxy.org',
    'https://ghfast.top',
    'https://gh.dpik.top',
  ];

  static final RegExp _asciiDnsLabel = RegExp(
    r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$',
  );

  static bool isBuiltInPrefix(String value) => builtInPrefixes.contains(value);

  static bool isPresetSetting(String value) =>
      value == autoValue || value == directValue || isBuiltInPrefix(value);

  /// True when [value] is `'auto'`, `'direct'`, a built-in prefix, or an
  /// already-normalized custom HTTPS prefix.
  static bool isValidSetting(String value) =>
      isPresetSetting(value) || normalizePrefix(value) == value;

  /// Whether [value] is a user-supplied custom mirror prefix (not `'auto'`,
  /// `'direct'`, or one of [builtInPrefixes]).
  static bool isCustomSetting(String value) =>
      !isPresetSetting(value) && normalizePrefix(value) == value;

  /// Normalizes a user-entered mirror prefix to canonical
  /// `https://host[/path]` without trailing slash, or returns `null` when
  /// unsafe/invalid.
  static String? normalizePrefix(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty ||
        trimmed.length > 256 ||
        trimmed.codeUnits.any((c) => c <= 0x20 || c == 0x7f)) {
      return null;
    }
    final candidate = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    final uri = Uri.tryParse(candidate);
    if (uri == null ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    if (uri.hasPort && uri.port != 443) return null;
    final host = uri.host.toLowerCase();
    if (isLoopbackOrLocalhostHost(host) ||
        InternetAddress.tryParse(host) != null ||
        !_isValidDnsHost(host) ||
        host == 'github.com' ||
        host.endsWith('.github.com') ||
        host == 'githubusercontent.com' ||
        host.endsWith('.githubusercontent.com')) {
      return null;
    }
    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return Uri(scheme: 'https', host: host, path: path).toString();
  }

  /// Concise display name without the `https://` scheme.
  static String displayHost(String prefix) {
    const scheme = 'https://';
    return prefix.startsWith(scheme) ? prefix.substring(scheme.length) : prefix;
  }

  /// Extracts the lowercase host for a normalized mirror prefix, or `null`
  /// for `'auto'` / `'direct'` / invalid values.
  static String? hostOf(String setting) {
    if (setting == autoValue || setting == directValue) return null;
    final normalized = normalizePrefix(setting);
    if (normalized == null) return null;
    return Uri.tryParse(normalized)?.host.toLowerCase();
  }

  /// Wraps a strict GitHub updater URL under [proxyPrefix] (`gh-proxy` style).
  /// Returns [githubUrl] unchanged when [proxyPrefix] is null/empty or when
  /// [githubUrl] is not a strict GitHub updater host (idempotent).
  static Uri wrap(Uri githubUrl, String? proxyPrefix) {
    if (proxyPrefix == null || proxyPrefix.isEmpty) return githubUrl;
    final normalized = normalizePrefix(proxyPrefix);
    if (normalized == null) return githubUrl;
    if (!_isStrictGitHubHost(githubUrl)) return githubUrl;
    return Uri.parse('$normalized/$githubUrl');
  }

  /// Unwraps a proxy-prefixed URL back to the embedded target [Uri] when [url]
  /// sits strictly on [proxyPrefix] with an embedded `https://` URL.
  static Uri? unwrap(Uri url, String? proxyPrefix) {
    if (proxyPrefix == null || proxyPrefix.isEmpty) return null;
    final normalized = normalizePrefix(proxyPrefix);
    if (normalized == null) return null;
    final prefixUri = Uri.parse(normalized);
    if (url.scheme.toLowerCase() != 'https' ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        (url.hasPort && url.port != 443) ||
        url.host.toLowerCase() != prefixUri.host.toLowerCase()) {
      return null;
    }
    final expectedPathPrefix = '${prefixUri.path}/https://';
    if (!url.path.startsWith(expectedPathPrefix)) return null;
    final embeddedPath = url.path.substring(prefixUri.path.length + 1);
    final embeddedRaw = url.hasQuery
        ? '$embeddedPath?${url.query}'
        : embeddedPath;
    final inner = Uri.tryParse(embeddedRaw);
    if (inner == null ||
        inner.scheme.toLowerCase() != 'https' ||
        inner.userInfo.isNotEmpty ||
        inner.hasFragment ||
        (inner.hasPort && inner.port != 443)) {
      return null;
    }
    return inner;
  }

  /// Validates a manifest/signature fetch hop under optional [proxyPrefix].
  static bool isAllowedManifestUri(Uri url, {String? proxyPrefix}) {
    if (_isStrictGitHubHost(url)) return true;
    final inner = unwrap(url, proxyPrefix);
    return inner != null && _isStrictGitHubHost(inner);
  }

  /// Validates the initial APK asset hop under optional [proxyPrefix].
  static bool isAllowedAssetInitialUri(Uri url, {String? proxyPrefix}) {
    if (proxyPrefix == null || proxyPrefix.isEmpty) {
      return isStrictUpdateManifestAssetUrl(url);
    }
    final inner = unwrap(url, proxyPrefix);
    return inner != null && isStrictUpdateManifestAssetUrl(inner);
  }

  /// Validates an APK redirect hop under optional [proxyPrefix]. Allows
  /// either a direct GitHub/CDN redirect or a redirect staying on the exact
  /// configured [proxyPrefix] wrapping a strict GitHub/CDN target.
  static bool isAllowedAssetRedirectUri(Uri url, {String? proxyPrefix}) {
    if (isStrictUpdateRedirectUrl(url)) return true;
    final inner = unwrap(url, proxyPrefix);
    return inner != null && isStrictUpdateRedirectUrl(inner);
  }

  static bool _isStrictGitHubHost(Uri url) {
    final host = url.host.toLowerCase();
    return url.scheme.toLowerCase() == 'https' &&
        kUpdateDownloadHosts.contains(host) &&
        host.isNotEmpty &&
        url.userInfo.isEmpty &&
        !url.hasFragment &&
        (!url.hasPort || url.port == 443) &&
        !host.endsWith('.') &&
        !host.codeUnits.any((value) => value > 0x7f);
  }

  static bool _isValidDnsHost(String host) {
    if (host.isEmpty || host.length > 253) return false;
    if (host.startsWith('.') || host.endsWith('.') || host.contains('..')) {
      return false;
    }
    final labels = host.split('.');
    if (labels.length < 2) return false;
    for (final label in labels) {
      if (!_asciiDnsLabel.hasMatch(label)) return false;
    }
    return true;
  }
}

/// Result of probing one update source against the tiny signed manifest
/// signature (`update-manifest.sig`).
@immutable
class UpdateSourceProbeResult {
  const UpdateSourceProbeResult({
    required this.source,
    required this.reachable,
    this.latencyMs,
    this.statusCode,
    this.errorCode,
  });

  /// [UpdateMirror.directValue] or a normalized mirror prefix.
  final String source;
  final bool reachable;
  final int? latencyMs;
  final int? statusCode;
  final String? errorCode;
}
