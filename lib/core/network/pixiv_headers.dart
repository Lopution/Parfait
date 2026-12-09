import 'pixiv_client_identity.dart';

/// Builds request headers for Pixiv CDN/image downloads.
///
/// App API and OAuth headers (including `X-Client-Time`/`X-Client-Hash`) are
/// composed directly inside Rust `parfait-net::pixiv`.
abstract final class PixivHeaders {
  /// Headers for image/CDN downloads. `i.pximg.net` answers requests without
  /// the Pixiv Referer with 403.
  static Map<String, String> image({bool userAgent = false}) => {
    if (userAgent) 'User-Agent': PixivClientIdentity.userAgent,
    'Referer': PixivClientIdentity.downloadReferer.toString(),
  };
}
