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
  void onWindowResize() {}
  void onWindowResized() {}
  void onWindowMove() {}
  void onWindowMoved() {}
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
  WindowManagerAdapter._();

  /// Shared adapter instance so `prepareDesktopWindow` and
  /// `DesktopWindowBinding` coordinate close-prevention and native listeners on
  /// the same window handle.
  static final WindowManagerAdapter shared = WindowManagerAdapter._();

  final ObserverList<DesktopWindowListener> _listeners =
      ObserverList<DesktopWindowListener>();
  Window? _window;
  ListenerId? _nativeListenerId;
  bool _preventClose = false;
  bool _destroying = false;
  bool _isMaximized = false;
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

  Window? _resolveWindow() {
    final existing = _window;
    if (existing != null) return existing;
    final current = _tryNative(() => WindowManager.instance.getCurrent());
    if (current != null) {
      _window = current;
      if (_wantsNativeEvents) _wireNativeEvents();
    }
    return current;
  }

  void _wireNativeEvents() {
    if (_nativeListenerId != null) return;
    final window = _resolveWindow();
    if (window == null || _nativeListenerId != null) return;
    _isMaximized = window.isMaximized;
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

  void _onNativeEvent(WindowEvent event) {
    switch (event) {
      case WindowCloseRequestedEvent(:final request):
        final destroying = _destroying;
        _destroying = false;
        if (destroying) return;
        if (_preventClose) request.cancel();
        _notify((l) => l.onWindowClose());
      case WindowFocusedEvent():
        _notify((l) => l.onWindowFocus());
      case WindowBlurredEvent():
        _notify((l) => l.onWindowBlur());
      case WindowMaximizedEvent():
        _isMinimized = false;
        _isMaximized = true;
        _notify((l) => l.onWindowMaximize());
      case WindowMinimizedEvent():
        _isMinimized = true;
      case WindowRestoredEvent():
        final wasMinimized = _isMinimized;
        final wasMaximized = _isMaximized;
        _isMinimized = false;
        _isMaximized = _resolveWindow()?.isMaximized ?? false;
        if (!wasMinimized && wasMaximized && !_isMaximized) {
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
      case WindowResizedEvent():
        _notify((l) => l.onWindowResize());
      case WindowMovedEvent():
        _notify((l) => l.onWindowMove());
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
    if (window == null) return;
    _wireNativeEvents();
    window.close();
  }

  @override
  Future<void> destroy() async {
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
    final window = _resolveWindow();
    if (window == null) return;
    _destroying = true;
    final submitted = _tryNative(window.close) ?? false;
    if (!submitted) _destroying = false;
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
  Future<bool> isFullScreen() async => _resolveWindow()?.isFullScreen ?? false;

  @override
  Future<bool> isMaximized() async => _resolveWindow()?.isMaximized ?? false;

  @override
  Future<bool> isMinimized() async => _resolveWindow()?.isMinimized ?? false;

  @override
  Future<Size> getSize() async => _resolveWindow()?.size.toSize() ?? Size.zero;

  @override
  Future<Offset> getPosition() async =>
      _resolveWindow()?.position.toOffset() ?? Offset.zero;

  @override
  Future<Rect?> getPrimaryDisplayWorkArea() async {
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
