//! Host platform callback traits injected into `parfait-core` by the outer shell
//! (Flutter/Dart FFI bridge, native desktop shell, CLI, or test doubles).
//!
//! All traits stay pure `std` Rust (`Pin<Box<dyn Future>>`) so `parfait-core`
//! carries zero async-runtime or Flutter dependencies.

use std::fmt;
use std::future::Future;
use std::path::PathBuf;
use std::pin::Pin;

/// Dyn-compatible boxed future returned by asynchronous host callbacks.
pub type HostFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// Structured error surfaced across the host capability boundary.
///
/// Implementations must never echo raw OAuth tokens, cookies, or credentials
/// inside error messages (`ERR-06`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HostError {
    Unavailable(String),
    PermissionDenied(String),
    NotFound(String),
    NoSpace(String),
    InvalidArgument(String),
    CorruptData(String),
    Io(String),
    Other(String),
}

impl fmt::Display for HostError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unavailable(msg) => write!(f, "host capability unavailable: {msg}"),
            Self::PermissionDenied(msg) => write!(f, "permission denied: {msg}"),
            Self::NotFound(msg) => write!(f, "not found: {msg}"),
            Self::NoSpace(msg) => write!(f, "insufficient storage space: {msg}"),
            Self::InvalidArgument(msg) => write!(f, "invalid argument: {msg}"),
            Self::CorruptData(msg) => write!(f, "corrupt host data: {msg}"),
            Self::Io(msg) => write!(f, "host I/O failed: {msg}"),
            Self::Other(msg) => write!(f, "host error: {msg}"),
        }
    }
}

impl std::error::Error for HostError {}

/// Coarse host platform capabilities matching `lib/core/platform/platform_caps.dart`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct PlatformCaps {
    pub is_android: bool,
    pub is_ios: bool,
    pub is_windows: bool,
    pub is_macos: bool,
    pub is_linux: bool,
}

impl PlatformCaps {
    pub const fn is_mobile(&self) -> bool {
        self.is_android || self.is_ios
    }

    pub const fn is_desktop(&self) -> bool {
        self.is_windows || self.is_macos || self.is_linux
    }

    pub const fn supports_media_store(&self) -> bool {
        self.is_android
    }

    pub const fn supports_photo_library(&self) -> bool {
        self.is_ios
    }

    pub const fn supports_security_scoped_bookmarks(&self) -> bool {
        self.is_macos
    }
}

/// Static storage and runtime configuration supplied once at core initialization.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HostConfig {
    pub databases_dir: PathBuf,
    pub cache_dir: PathBuf,
    pub support_dir: PathBuf,
    pub temp_dir: PathBuf,
    pub is_dev: bool,
    pub app_version: String,
    pub caps: PlatformCaps,
}

/// Per-account OAuth tokens and optional web session cookie.
///
/// `Debug` intentionally redacts all secret fields (`ERR-06`).
#[derive(Clone, PartialEq, Eq)]
pub struct CredentialRecord {
    pub access_token: String,
    pub refresh_token: String,
    pub cookie: Option<String>,
}

impl fmt::Debug for CredentialRecord {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CredentialRecord")
            .field("access_token", &"<redacted>")
            .field("refresh_token", &"<redacted>")
            .field("has_cookie", &self.cookie.is_some())
            .finish()
    }
}

/// Platform secure credential store (Android Keystore, Apple Keychain,
/// Linux Secret Service, Windows DPAPI).
pub trait CredentialVault: Send + Sync {
    fn read<'a>(
        &'a self,
        account_id: &'a str,
    ) -> HostFuture<'a, Result<Option<CredentialRecord>, HostError>>;

    fn write<'a>(
        &'a self,
        account_id: &'a str,
        record: &'a CredentialRecord,
    ) -> HostFuture<'a, Result<(), HostError>>;

    fn delete<'a>(&'a self, account_id: &'a str) -> HostFuture<'a, Result<(), HostError>>;
}

/// Opaque download/export output owner marker (`DL-10`).
///
/// Restricted to `[A-Za-z0-9_.-]{1,128}` to match Android `MediaStoreChannel.beginPending`.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct OutputOwner(String);

impl OutputOwner {
    pub const MAX_LEN: usize = 128;

    pub fn new(raw: impl Into<String>) -> Result<Self, HostError> {
        let id = raw.into();
        if id.is_empty()
            || id.len() > Self::MAX_LEN
            || !id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
        {
            return Err(HostError::InvalidArgument(
                "output owner id must match [A-Za-z0-9_.-]{1,128}".to_owned(),
            ));
        }
        Ok(Self(id))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// Target storage surface for a download or export output (`DL-11`, `DL-13`, `DL-14`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SinkDestination {
    BuiltinAlbum {
        relative_path: Option<String>,
    },
    AndroidSafTree {
        tree_uri: String,
    },
    IosPhotoLibrary {
        album_name: Option<String>,
    },
    MacosSecurityBookmark {
        bookmark_b64: String,
        display_path: String,
    },
    DesktopDirectory {
        path: PathBuf,
    },
}

/// Immutable request describing how to open a new host output sink (`DL-05`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SinkOpenRequest {
    pub display_name: String,
    pub mime_type: String,
    pub subdirectories: Vec<String>,
    pub destination: SinkDestination,
    pub owner: Option<OutputOwner>,
    /// True for caption/TXT sidecars written directly without `.part` staging (`DL-11`).
    pub raw_mode: bool,
}

/// Durable locator kind for resumable pending outputs (`DL-08`, `DL-09`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ResumeAnchorKind {
    MediaStoreRowId,
    SafDocumentUri,
    StagedPartFile,
}

/// Durable resume token produced when detaching an incomplete output.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResumeAnchor {
    pub kind: ResumeAnchorKind,
    pub locator: String,
    pub stored_bytes: u64,
    pub owner: OutputOwner,
}

/// Metadata returned when scanning platform pending rows for orphan cleanup (`DL-03`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingOutputItem {
    pub id: i64,
    pub owner_id: Option<String>,
    pub display_name: String,
}

/// Result of reopening a detached pending output for appending (`DL-08`).
pub struct ResumedSink {
    pub sink: Box<dyn FileSink>,
    /// Platform-verified durable byte count; Rust checks this against the stored
    /// `ResumeAnchor` before issuing an HTTP `Range` request.
    pub stored_bytes: u64,
}

/// Streaming write handle for one pending download or export output (`DL-06`).
pub trait FileSink: Send {
    /// Appends a coalesced chunk (callers batch to >= 256 KiB across platform channels).
    fn write_chunk<'a>(&'a mut self, bytes: &'a [u8]) -> HostFuture<'a, Result<(), HostError>>;

    /// Bytes durably acknowledged by the host layer.
    fn stored_bytes(&self) -> u64;

    /// Seals without finalizing so a later retry can resume; returns `Ok(None)` if unsupported.
    fn detach<'a>(&'a mut self) -> HostFuture<'a, Result<Option<ResumeAnchor>, HostError>>;

    /// Publishes the output exactly once and returns its final URI or path.
    fn finalize<'a>(&'a mut self) -> HostFuture<'a, Result<String, HostError>>;

    /// Removes the pending output idempotently.
    fn abort<'a>(&'a mut self) -> HostFuture<'a, Result<(), HostError>>;
}

/// Platform sink factory bridging MediaStore, Android SAF, iOS Photo Library,
/// macOS security-scoped bookmarks, and desktop filesystems.
pub trait FileSinkFactory: Send + Sync {
    fn begin<'a>(
        &'a self,
        request: SinkOpenRequest,
    ) -> HostFuture<'a, Result<Box<dyn FileSink>, HostError>>;

    fn resume<'a>(
        &'a self,
        anchor: &'a ResumeAnchor,
        owner: &'a OutputOwner,
    ) -> HostFuture<'a, Result<Option<ResumedSink>, HostError>>;

    fn list_pending<'a>(&'a self) -> HostFuture<'a, Result<Vec<PendingOutputItem>, HostError>>;

    /// Deletes only the pending row carrying `owner`; returns `Ok(false)` on refusal/mismatch.
    fn cleanup_pending<'a>(
        &'a self,
        id: i64,
        owner: &'a OutputOwner,
    ) -> HostFuture<'a, Result<bool, HostError>>;
}

/// Async stream of host network identity strings (`none`, `vpn`, `mobile:<MCC+MNC>`,
/// `wifi:<hash>`, or sorted desktop link kinds per `NET-19`).
pub trait NetworkIdentityStream: Send {
    fn next_identity<'a>(&'a mut self) -> HostFuture<'a, Option<String>>;
}

/// Host network identity and Android local-network permission bridge (`NET-19`).
pub trait NetworkIdentityProvider: Send + Sync {
    fn subscribe(&self) -> Box<dyn NetworkIdentityStream>;

    fn check_local_network_access<'a>(&'a self) -> HostFuture<'a, Result<bool, HostError>>;
}

/// Bridge for shared embedded WebView session cookies (`DROID-08`, `STORE-14`).
pub trait WebViewSessionBridge: Send + Sync {
    fn read_session_cookie<'a>(&'a self) -> HostFuture<'a, Result<Option<String>, HostError>>;

    fn clear_session<'a>(&'a self) -> HostFuture<'a, Result<bool, HostError>>;

    fn clear_pixiv_auth_session<'a>(&'a self) -> HostFuture<'a, Result<bool, HostError>>;
}

/// Key-value preference store preserving exact `PreferenceKeys` strings and
/// crash-safe account write ordering (`STORE-14`).
pub trait SystemPreferences: Send + Sync {
    fn get_string<'a>(&'a self, key: &'a str) -> HostFuture<'a, Result<Option<String>, HostError>>;

    fn set_string<'a>(
        &'a self,
        key: &'a str,
        value: &'a str,
    ) -> HostFuture<'a, Result<(), HostError>>;

    fn remove<'a>(&'a self, key: &'a str) -> HostFuture<'a, Result<(), HostError>>;

    fn get_string_list<'a>(
        &'a self,
        key: &'a str,
    ) -> HostFuture<'a, Result<Option<Vec<String>>, HostError>>;

    fn set_string_list<'a>(
        &'a self,
        key: &'a str,
        values: &'a [String],
    ) -> HostFuture<'a, Result<(), HostError>>;

    fn get_int<'a>(&'a self, key: &'a str) -> HostFuture<'a, Result<Option<i64>, HostError>>;

    fn set_int<'a>(&'a self, key: &'a str, value: i64) -> HostFuture<'a, Result<(), HostError>>;

    fn get_bool<'a>(&'a self, key: &'a str) -> HostFuture<'a, Result<Option<bool>, HostError>>;

    fn set_bool<'a>(&'a self, key: &'a str, value: bool) -> HostFuture<'a, Result<(), HostError>>;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn output_owner_enforces_mediastore_marker_pattern() {
        assert!(OutputOwner::new("job_123-abc.42").is_ok());
        assert!(OutputOwner::new("a".repeat(OutputOwner::MAX_LEN)).is_ok());

        for bad in [
            String::new(),
            "caption:42".to_owned(),
            "dir/file".to_owned(),
            "space name".to_owned(),
            "a".repeat(OutputOwner::MAX_LEN + 1),
        ] {
            assert!(
                matches!(OutputOwner::new(bad), Err(HostError::InvalidArgument(_))),
                "expected InvalidArgument"
            );
        }
    }

    #[test]
    fn credential_record_debug_redacts_secrets() {
        let record = CredentialRecord {
            access_token: "super-secret-access".to_owned(),
            refresh_token: "super-secret-refresh".to_owned(),
            cookie: Some("PHPSESSID=123_secret".to_owned()),
        };
        let rendered = format!("{record:?}");
        assert!(!rendered.contains("super-secret-access"));
        assert!(!rendered.contains("super-secret-refresh"));
        assert!(!rendered.contains("PHPSESSID"));
        assert!(rendered.contains("<redacted>"));
        assert!(rendered.contains("has_cookie: true"));
    }

    #[test]
    fn host_traits_are_dyn_compatible() {
        fn _assert_object_safe(
            _: &dyn CredentialVault,
            _: &dyn FileSinkFactory,
            _: &dyn FileSink,
            _: &dyn NetworkIdentityProvider,
            _: &dyn WebViewSessionBridge,
            _: &dyn SystemPreferences,
        ) {
        }
    }
}
