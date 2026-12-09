//! Centralized, immutable Pixiv client identity constants (`ARCH-03`).

/// Public OAuth client id embedded in OSS Pixiv Android clients.
pub const CLIENT_ID: &str = "MOBrBDS8blbauoSck0ZfDbtuzpyT";

/// Public OAuth client secret embedded in OSS Pixiv Android clients.
pub const CLIENT_SECRET: &str = "lsACyCD94FhDUtGTXi3QzcFE2uU1hqtDaKeqrdwj";

pub const APP_API_HOST: &str = "app-api.pixiv.net";
pub const OAUTH_HOST: &str = "oauth.secure.pixiv.net";
pub const WEB_HOST: &str = "www.pixiv.net";
pub const ACCOUNTS_HOST: &str = "accounts.pixiv.net";

pub const APP_API_BASE: &str = "https://app-api.pixiv.net";
pub const OAUTH_TOKEN_ENDPOINT: &str = "https://oauth.secure.pixiv.net/auth/token";
pub const OAUTH_REDIRECT_URI: &str = "https://app-api.pixiv.net/web/v1/users/auth/pixiv/callback";
pub const WEB_LOGIN_ENDPOINT: &str = "https://app-api.pixiv.net/web/v1/login";

pub const APP_OS: &str = "android";
pub const APP_OS_VERSION: &str = "11.0";
pub const APP_VERSION: &str = "5.0.234";
pub const DEVICE_MODEL: &str = "Pixel 5";

pub const USER_AGENT: &str = "PixivAndroidApp/5.0.234 (Android 11.0; Pixel 5)";
pub const WEB_USER_AGENT: &str = "Mozilla/5.0 (Linux; Android 13; Mobile) \
    AppleWebKit/537.36 (KHTML, like Gecko) \
    Chrome/131.0.0.0 Mobile Safari/537.36";

pub const API_HOSTS: &[&str] = &[APP_API_HOST];
pub const DOWNLOAD_HOSTS: &[&str] = &["i.pximg.net", "s.pximg.net"];
pub const DOWNLOAD_REFERER: &str = APP_API_BASE;
