import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meta/meta.dart';

/// Single probe point for platform capability branching across the five
/// first-class targets (Android, iOS, Windows, macOS, and Linux).
///
/// Business and feature code never scatters `Platform.is*` or raw
/// `TargetPlatform.*` switches; every selection site reads semantic getters on
/// this record so host tests cover every platform's branches too.
@immutable
class PlatformCaps {
  const PlatformCaps({
    this.isAndroid = false,
    this.isWindows = false,
    this.isLinux = false,
    this.isMacOS = false,
    this.isIOS = false,
    this.isWeb = false,
  });

  factory PlatformCaps.system() =>
      debugSystemOverride ??
      (kIsWeb
          ? const PlatformCaps(isWeb: true)
          : PlatformCaps(
              isAndroid: Platform.isAndroid,
              isWindows: Platform.isWindows,
              isLinux: Platform.isLinux,
              isMacOS: Platform.isMacOS,
              isIOS: Platform.isIOS,
            ));

  /// Derives capabilities from a Flutter [TargetPlatform] (for example,
  /// `ParfaitTheme.platformOf(context)` or `FormFactor.targetPlatformOf(context)`
  /// which honor `WindowEnvironmentOverride` in tests).
  factory PlatformCaps.fromTargetPlatform(
    TargetPlatform platform, {
    bool isWeb = kIsWeb,
  }) => isWeb
      ? const PlatformCaps(isWeb: true)
      : PlatformCaps(
          isAndroid: platform == TargetPlatform.android,
          isWindows: platform == TargetPlatform.windows,
          isLinux: platform == TargetPlatform.linux,
          isMacOS: platform == TargetPlatform.macOS,
          isIOS: platform == TargetPlatform.iOS,
        );

  /// Capabilities derived from Flutter's current [defaultTargetPlatform]
  /// (or [debugSystemOverride] when installed by a test harness), for static
  /// catalog/settings gates without a `BuildContext` or `WidgetRef`.
  factory PlatformCaps.current() =>
      debugSystemOverride ??
      PlatformCaps.fromTargetPlatform(defaultTargetPlatform, isWeb: kIsWeb);

  /// What [PlatformCaps.system] reports instead of the host, for widgets
  /// that read it without a provider scope. The UX review harness renders
  /// a device preset on any host with it; it must be reset after use.
  @visibleForTesting
  static PlatformCaps? debugSystemOverride;

  final bool isAndroid;
  final bool isWindows;
  final bool isLinux;
  final bool isMacOS;
  final bool isIOS;
  final bool isWeb;

  /// Mobile touch platforms (Android and iOS).
  bool get isMobile => isAndroid || isIOS;

  /// Apple platforms (iOS and macOS).
  bool get isApple => isIOS || isMacOS;

  /// Desktop windowing platforms (Windows, Linux and macOS).
  bool get isDesktop => isWindows || isLinux || isMacOS;

  /// Whether keyboard shortcuts use Apple's Command (`⌘`) modifier instead of
  /// Control (`Ctrl`).
  bool get usesAppleShortcuts => isApple;

  /// Whether the platform supports picking a custom download / novel-export
  /// folder (Android SAF or desktop filesystem; unavailable on iOS / Web).
  bool get supportsCustomDownloadPath => (isAndroid || isDesktop) && !isWeb;

  /// Whether downloads can organize files into artist/series/multi-page
  /// subfolders (unavailable in iOS Photo Library / Web).
  bool get supportsDownloadSubfolder => (isAndroid || isDesktop) && !isWeb;

  /// Whether system dynamic / accent color extraction is available.
  bool get supportsDynamicColor => (isAndroid || isDesktop) && !isWeb;

  /// Whether mobile motion / haptic strength settings apply.
  bool get supportsMobileMotionSettings => isMobile && !isWeb;

  /// Whether the platform exposes Android high-refresh-rate display mode info.
  bool get supportsHighRefreshToggle => isAndroid && !isWeb;

  /// Whether the platform supports explicit desktop app exit / close-to-tray.
  bool get supportsAppExit => isDesktop && !isWeb;

  /// Whether the Android store / APK update channel UI applies.
  bool get supportsAndroidUpdateChannel => isAndroid && !isWeb;

  /// Whether interactive left-edge swipe-back replaces a hardware back button.
  bool get usesEdgeBackSwipe => isIOS;

  /// Whether the Android 13+ sensitive clipboard notice applies.
  bool get hasAndroidClipboardNotice => isAndroid && !isWeb;

  /// Android MediaStore/SAF document semantics.
  bool get supportsMediaStore => isAndroid && !isWeb;

  /// iOS PHPhotoLibrary image/video saving semantics.
  bool get supportsPhotoLibrary => isIOS && !isWeb;

  /// Native tactile haptics feedback (Android and iOS).
  bool get supportsHaptics => isMobile && !isWeb;

  /// Desktop window geometry & frame management (`window_manager`).
  bool get supportsWindowManager => isDesktop && !isWeb;

  /// Desktop system tray integration.
  bool get supportsSystemTray => isDesktop && !isWeb;

  /// Desktop single-instance wakeup IPC.
  bool get supportsSingleInstance => isDesktop && !isWeb;

  /// macOS sandbox security-scoped file/directory bookmarks.
  bool get supportsSecurityScopedBookmarks => isMacOS && !isWeb;

  /// Embedded `flutter_inappwebview` support (Linux lacks a stable backend).
  bool get supportsInAppWebView =>
      !isWeb && (isAndroid || isIOS || isWindows || isMacOS);

  /// Custom URL scheme (`pixiv://`) OAuth / deep-link callback support.
  bool get supportsCustomSchemeCallback =>
      !isWeb && (isAndroid || isIOS || isMacOS);

  /// APK side-load self-update (github flavor). Other platforms are
  /// store/asset managed — the updater reports storeManaged instead.
  bool get supportsSelfUpdater => isAndroid && !isWeb;

  /// Primary command modifier symbol (`⌘` on Apple platforms, `Ctrl` elsewhere).
  String get primaryModifierSymbol => usesAppleShortcuts ? '⌘' : 'Ctrl';

  /// Formats a primary-modifier keyboard shortcut for display (for example,
  /// `⌘K` / `⇧⌘K` on Apple platforms and `Ctrl+K` / `Ctrl+Shift+K` elsewhere).
  String formatShortcut(String key, {bool shift = false, bool alt = false}) {
    if (usesAppleShortcuts) {
      return '${alt ? '⌥' : ''}${shift ? '⇧' : ''}$primaryModifierSymbol$key';
    }
    return [
      primaryModifierSymbol,
      if (alt) 'Alt',
      if (shift) 'Shift',
      key,
    ].join('+');
  }

  /// Maps detected host capabilities to Flutter's [TargetPlatform].
  TargetPlatform get targetPlatform {
    if (isIOS) return TargetPlatform.iOS;
    if (isMacOS) return TargetPlatform.macOS;
    if (isWindows) return TargetPlatform.windows;
    if (isLinux) return TargetPlatform.linux;
    return TargetPlatform.android;
  }

  /// Inbound deep-link / share routing across all five platforms.
  bool get supportsInboundIntents =>
      !isWeb && (isAndroid || isIOS || isWindows || isMacOS || isLinux);

  @override
  bool operator ==(Object other) =>
      other is PlatformCaps &&
      other.isAndroid == isAndroid &&
      other.isWindows == isWindows &&
      other.isLinux == isLinux &&
      other.isMacOS == isMacOS &&
      other.isIOS == isIOS &&
      other.isWeb == isWeb;

  @override
  int get hashCode =>
      Object.hash(isAndroid, isWindows, isLinux, isMacOS, isIOS, isWeb);
}

final platformCapsProvider = Provider<PlatformCaps>(
  (ref) => PlatformCaps.system(),
);
