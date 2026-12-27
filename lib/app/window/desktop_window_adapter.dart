import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/platform/desktop_window_channel.dart';
import 'window_geometry.dart';

/// Whether the desktop window API applies on this platform. Phones and the
/// web keep their single window.
bool get desktopWindowSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// Callback persisting desktop window geometry.
typedef SaveWindowGeometryCallback = Future<void> Function({
  double? width,
  double? height,
  double? x,
  double? y,
  required bool maximized,
});

/// Lifecycle and geometry events observed on the main desktop window.
mixin DesktopWindowListener {
  void onWindowResize([Size? size]) {}
  void onWindowMove([Offset? position]) {}
  void onWindowMaximize() {}
  void onWindowUnmaximize() {}
  void onWindowEnterFullScreen() {}
  void onWindowLeaveFullScreen() {}
  void onWindowFocus() {}
  void onWindowBlur() {}
  void onWindowClose() {}
}

/// Boundary over OS windowing and screen geometry plugins so tests can
/// simulate Wayland errors, close races, and multi-monitor disconnects.
abstract class DesktopWindowAdapter {
  Future<void> ensureInitialized();
  Future<void> setMinimumSize(Size size);
  Future<void> setSize(Size size);
  Future<void> setPosition(Offset position);
  Future<void> maximize();
  Future<void> unmaximize();
  Future<void> minimize();
  Future<void> restore();
  Future<void> show();
  Future<void> focus();
  Future<void> hide();
  Future<void> close();
  Future<void> destroy();
  Future<void> setPreventClose(bool prevent);
  Future<void> setFullScreen(bool fullScreen);
  Future<bool> isFullScreen();
  Future<bool> isMaximized();
  Future<bool> isMinimized();
  Future<Size> getSize();
  Future<Offset> getPosition();
  Future<Rect?> getPrimaryDisplayWorkArea();
  Future<List<Rect>> getAllDisplayWorkAreas();
  void addListener(DesktopWindowListener listener);
  void removeListener(DesktopWindowListener listener);
}

class WindowManagerAdapter implements DesktopWindowAdapter {
  WindowManagerAdapter._({
    this._readMaximizedForTest,
    this._readMinimizedForTest,
    this._readFullScreenForTest,
    this._isTestInstance = false,
  });

  /// Creates an isolated adapter instance for testing native event translation
  /// without loading `libcnativeapi`.
  @visibleForTesting
  factory WindowManagerAdapter.forTesting({
    bool Function()? isMaximized,
    bool Function()? isMinimized,
    bool Function()? isFullScreen,
  }) => WindowManagerAdapter._(
    readMaximizedForTest: isMaximized,
    readMinimizedForTest: isMinimized,
    readFullScreenForTest: isFullScreen,
    isTestInstance: true,
  );

  /// Shared adapter instance so `prepareDesktopWindow` and
  /// `DesktopWindowBinding` coordinate close-prevention and native listeners on
  /// the same window handle.
  static final WindowManagerAdapter shared = WindowManagerAdapter._();

  final bool Function()? _readMaximizedForTest;
  final bool Function()? _readMinimizedForTest;
  final bool Function()? _readFullScreenForTest;
  final bool _isTestInstance;

  final ObserverList<DesktopWindowListener> _listeners =
      ObserverList<DesktopWindowListener>();
  Window? _window;
  ListenerId? _nativeListenerId;
  bool _preventClose = false;
  bool _destroying = false;
  bool _isMinimized = false;
  bool _isFullScreen = false;

  bool get _wantsNativeEvents => _listeners.isNotEmpty || _preventClose;

  static T? _tryNative<T>(T Function() body) {
    try {
      return body();
    } on ArgumentError {
      // Headless tests or skipped mobile platforms without libcnativeapi.
      return null;
    }
  }

  Window? _resolveWindow({bool wire = true}) {
    if (_isTestInstance) return null;
    final existing = _window;
    if (existing != null) return existing;
    final current = _tryNative(() => WindowManager.instance.getCurrent());
    if (current != null) {
      _window = current;
      if (wire && _wantsNativeEvents) _wireNativeEvents();
    }
    return current;
  }

  bool _isWindowMaximizedNow() =>
      _readMaximizedForTest?.call() ?? (_resolveWindow()?.isMaximized ?? false);

  bool _isWindowMinimizedNow() =>
      _readMinimizedForTest?.call() ?? (_resolveWindow()?.isMinimized ?? false);

  bool _isWindowFullScreenNow() =>
      _readFullScreenForTest?.call() ??
      (_resolveWindow()?.isFullScreen ?? false);

  bool _isOrdinaryStateNow() =>
      !_isWindowMaximizedNow() &&
      !_isWindowMinimizedNow() &&
      !_isWindowFullScreenNow();

  void _wireNativeEvents() {
    if (_isTestInstance || _nativeListenerId != null) return;
    final window = _resolveWindow();
    if (window == null || _nativeListenerId != null) return;
    _isMinimized = window.isMinimized;
    _isFullScreen = window.isFullScreen;
    _nativeListenerId = _tryNative(() => window.addListener(_onNativeEvent));
  }

  void _unwireNativeEvents() {
    final id = _nativeListenerId;
    if (id == null) return;
    _nativeListenerId = null;
    _tryNative(() => _window?.removeListener(id));
  }

  void _notify(void Function(DesktopWindowListener listener) deliver) {
    if (_listeners.isEmpty) return;
    for (final listener in List<DesktopWindowListener>.of(_listeners)) {
      if (_listeners.contains(listener)) deliver(listener);
    }
  }

  void _handleCloseRequest({
    required bool isCancelable,
    required VoidCallback cancel,
  }) {
    // Mandatory OS teardown notifications (`WM_DESTROY`, `WM_ENDSESSION`,
    // macOS `NSApp.terminate`, forced `gtk_widget_destroy`) are non-cancelable
    // and must never re-enter close-to-tray or Dock-hide handling.
    if (!isCancelable) return;
    final destroying = _destroying;
    _destroying = false;
    if (destroying) return;
    if (_preventClose) cancel();
    _notify((l) => l.onWindowClose());
  }

  /// Exercises close-request filtering in unit tests without native handles.
  @visibleForTesting
  void handleCloseRequestForTest({
    required bool isCancelable,
    required VoidCallback cancel,
  }) => _handleCloseRequest(isCancelable: isCancelable, cancel: cancel);

  /// Exercises non-close [WindowEvent] translation in unit tests.
  @visibleForTesting
  void handleWindowEventForTest(WindowEvent event) => _onNativeEvent(event);

  void _onNativeEvent(WindowEvent event) {
    switch (event) {
      case WindowCloseRequestedEvent(:final request):
        _handleCloseRequest(
          isCancelable: request.isCancelable,
          cancel: request.cancel,
        );
      case WindowFocusedEvent():
        _notify((l) => l.onWindowFocus());
      case WindowBlurredEvent():
        _notify((l) => l.onWindowBlur());
      case WindowMaximizedEvent():
        _isMinimized = false;
        _notify((l) => l.onWindowMaximize());
      case WindowMinimizedEvent():
        _isMinimized = true;
      case WindowRestoredEvent():
        final wasMinimized = _isMinimized;
        _isMinimized = false;
        if (!wasMinimized && !_isWindowMaximizedNow()) {
          _notify((l) => l.onWindowUnmaximize());
        }
      case WindowEnteredFullScreenEvent():
        if (!_isFullScreen) {
          _isFullScreen = true;
          _notify((l) => l.onWindowEnterFullScreen());
        }
      case WindowExitedFullScreenEvent():
        if (_isFullScreen) {
          _isFullScreen = false;
          _notify((l) => l.onWindowLeaveFullScreen());
        }
      case WindowResizedEvent(:final newSize):
        final ordinarySize = _isOrdinaryStateNow() ? newSize.toSize() : null;
        _notify((l) => l.onWindowResize(ordinarySize));
      case WindowMovedEvent(:final newPosition):
        final ordinaryPos = _isOrdinaryStateNow()
            ? newPosition.toOffset()
            : null;
        _notify((l) => l.onWindowMove(ordinaryPos));
      default:
        break;
    }
  }

  static Rect _workAreaOfDisplay(Display display) {
    final workArea = display.workArea;
    return workAreaOf(
      size: display.size.toSize(),
      visiblePosition: Offset(workArea.x, workArea.y),
      visibleSize: Size(workArea.width, workArea.height),
    );
  }

  @override
  Future<void> ensureInitialized() async {
    if (_wantsNativeEvents) {
      _wireNativeEvents();
    } else {
      _resolveWindow();
    }
  }

  @override
  Future<void> setMinimumSize(Size size) async {
    _resolveWindow()?.minimumSize = size.toNative();
  }

  @override
  Future<void> setSize(Size size) async {
    _resolveWindow()?.setSize(size.toNative(), false);
  }

  @override
  Future<void> setPosition(Offset position) async {
    _resolveWindow()?.position = position.toNative();
  }

  @override
  Future<void> maximize() async {
    _resolveWindow()?.maximize();
  }

  @override
  Future<void> unmaximize() async {
    _resolveWindow()?.unmaximize();
  }

  @override
  Future<void> minimize() async {
    _resolveWindow()?.minimize();
  }

  @override
  Future<void> restore() async {
    _resolveWindow()?.restore();
  }

  @override
  Future<void> show() async {
    final window = _resolveWindow();
    if (window == null) return;
    if (window.isMinimized) window.restore();
    window.show();
  }

  @override
  Future<void> focus() async {
    _resolveWindow()?.focus();
  }

  @override
  Future<void> hide() async {
    _resolveWindow()?.hide();
  }

  @override
  Future<void> close() async {
    final window = _resolveWindow();
    if (window == null) {
      throw StateError('desktop window unavailable');
    }
    _wireNativeEvents();
    final submitted = _tryNative(window.close) ?? false;
    if (!submitted) {
      throw StateError('native window close request rejected');
    }
  }

  @override
  Future<void> destroy() async {
    // Unwire native listeners before forced teardown so platform close/destroy
    // hooks never re-enter `onWindowClose()` while the process is exiting.
    _unwireNativeEvents();
    _destroying = true;
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
        // Ask the runner to post DestroyWindow onto the live Win32 message queue
        // so COM plugins tear down cleanly before CoUninitialize().
        try {
          await const MethodChannel(kDesktopWindowChannelName)
              .invokeMethod<void>('destroy');
          return;
        } on MissingPluginException {
          // Headless tests or runners without the native destroy hook.
        }
      }
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        // macOS keeps Dock residency (`applicationShouldTerminateAfterLastWindowClosed`
        // returns false), so an explicit quit calls NSApp.terminate(nil).
        try {
          await const MethodChannel(kDesktopWindowChannelName)
              .invokeMethod<void>('terminate');
          return;
        } on MissingPluginException {
          // Headless tests or runners without the native terminate hook.
        }
      }
      final window = _resolveWindow(wire: false);
      if (window == null) {
        _destroying = false;
        if (_wantsNativeEvents) _wireNativeEvents();
        return;
      }
      final submitted = _tryNative(window.close) ?? false;
      if (!submitted) {
        _destroying = false;
        if (_wantsNativeEvents) _wireNativeEvents();
      }
    } catch (_) {
      _destroying = false;
      if (_wantsNativeEvents) _wireNativeEvents();
      rethrow;
    }
  }

  @override
  Future<void> setPreventClose(bool prevent) async {
    _preventClose = prevent;
    if (prevent) {
      _wireNativeEvents();
    } else if (_listeners.isEmpty) {
      _unwireNativeEvents();
    }
  }

  @override
  Future<void> setFullScreen(bool fullScreen) async {
    _resolveWindow()?.isFullScreen = fullScreen;
  }

  @override
  Future<bool> isFullScreen() async => _isWindowFullScreenNow();

  @override
  Future<bool> isMaximized() async => _isWindowMaximizedNow();

  @override
  Future<bool> isMinimized() async => _isWindowMinimizedNow();

  @override
  Future<Size> getSize() async => _resolveWindow()?.size.toSize() ?? Size.zero;

  @override
  Future<Offset> getPosition() async =>
      _resolveWindow()?.position.toOffset() ?? Offset.zero;

  @override
  Future<Rect?> getPrimaryDisplayWorkArea() async {
    if (_isTestInstance) return null;
    final display = _tryNative(() => DisplayManager.instance.getPrimary());
    if (display == null) return null;
    try {
      return _workAreaOfDisplay(display);
    } finally {
      display.dispose();
    }
  }

  @override
  Future<List<Rect>> getAllDisplayWorkAreas() async {
    if (_isTestInstance) return const [];
    final displays = _tryNative(() => DisplayManager.instance.getAll());
    if (displays == null) return const [];
    try {
      return [for (final display in displays) _workAreaOfDisplay(display)];
    } finally {
      for (final display in displays) {
        display.dispose();
      }
    }
  }

  @override
  void addListener(DesktopWindowListener listener) {
    _listeners.add(listener);
    _wireNativeEvents();
  }

  @override
  void removeListener(DesktopWindowListener listener) {
    _listeners.remove(listener);
    if (_listeners.isEmpty && !_preventClose) {
      _unwireNativeEvents();
    }
  }
}

final desktopWindowAdapterProvider = Provider<DesktopWindowAdapter>(
  (ref) => WindowManagerAdapter.shared,
);
