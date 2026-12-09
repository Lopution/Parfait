import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:parfait_native/src/rust/frb_generated.dart';

/// Single idempotent initializer for Parfait's unified Rust FFI runtime
/// (`libparfait_native.so` / `libparfait_native.a` / `parfait_native.dll`).
abstract final class ParfaitNative {
  static Future<void>? _initializing;

  /// Whether the FRB runtime has been initialized in the current isolate.
  static bool get isInitialized => RustLib.instance.initialized;

  /// Initializes the unified Rust library once per isolate.
  ///
  /// Concurrent calls share the same initialization future; if initialization
  /// fails, the error propagates and subsequent calls may retry.
  static Future<void> init({ExternalLibrary? externalLibrary}) {
    if (RustLib.instance.initialized) {
      return Future<void>.value();
    }
    return _initializing ??= _initImpl(externalLibrary: externalLibrary);
  }

  static Future<void> _initImpl({ExternalLibrary? externalLibrary}) async {
    try {
      await RustLib.init(
        externalLibrary: externalLibrary ?? _resolveNonPackagedLibrary(),
        // Keep RHTTP-02 contract: version matching is gated by tool/frb_check.sh.
        forceSameCodegenVersion: false,
      );
    } catch (_) {
      _initializing = null;
      rethrow;
    }
  }

  /// Locates a workspace-built `parfait_native` library under `rust/target/`
  /// when running unpackaged (`flutter test` or direct desktop invocations)
  /// without overriding a bundled Flutter release/debug app's packaged library.
  static ExternalLibrary? _resolveNonPackagedLibrary() {
    if (Platform.isAndroid || Platform.isIOS) return null;

    final libFileName = switch (Platform.operatingSystem) {
      'linux' => 'libparfait_native.so',
      'macos' => 'libparfait_native.dylib',
      'windows' => 'parfait_native.dll',
      _ => null,
    };
    if (libFileName == null) return null;

    final envDir =
        Platform.environment['FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR'];
    if (envDir != null && envDir.isNotEmpty) {
      final candidate = File(
        '${envDir.replaceAll(RegExp(r'[/\\]+$'), '')}/$libFileName',
      );
      if (candidate.existsSync()) {
        return ExternalLibrary.open(candidate.path);
      }
    }

    // Packaged desktop bundles keep the native library beside the executable
    // (`<exeDir>/lib/libparfait_native.so` on Linux, `<exeDir>/parfait_native.dll`
    // on Windows, `../Frameworks/parfait_native.framework` on macOS). Never
    // shadow a packaged bundle with a workspace build unless in FLUTTER_TEST.
    final isFlutterTest = Platform.environment['FLUTTER_TEST'] == 'true';
    if (!isFlutterTest && _hasPackagedDesktopLibrary(libFileName)) {
      return null;
    }

    var dir = Directory.current.absolute;
    for (var depth = 0; depth < 4; depth++) {
      File? newest;
      DateTime? newestMtime;
      for (final profile in const ['release', 'debug']) {
        final candidate = File(
          '${dir.path}/rust/target/$profile/$libFileName',
        );
        if (!candidate.existsSync()) continue;
        final mtime = candidate.lastModifiedSync();
        if (newest == null || mtime.isAfter(newestMtime!)) {
          newest = candidate;
          newestMtime = mtime;
        }
      }
      if (newest != null) {
        return ExternalLibrary.open(newest.path);
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    return null;
  }

  static bool _hasPackagedDesktopLibrary(String libFileName) {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    if (Platform.isLinux) {
      return File('$exeDir/lib/$libFileName').existsSync();
    }
    if (Platform.isWindows) {
      return File('$exeDir/$libFileName').existsSync();
    }
    if (Platform.isMacOS) {
      return File(
        '$exeDir/../Frameworks/parfait_native.framework/parfait_native',
      ).existsSync();
    }
    return false;
  }
}
