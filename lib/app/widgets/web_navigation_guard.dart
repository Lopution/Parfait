import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../core/platform/platform_caps.dart';

/// Where an embedded [InAppWebView] stops a navigation the page hands
/// elsewhere: an OAuth callback, a link the app opens itself.
///
/// Before the navigation (`shouldOverrideUrlLoading`) wherever the platform
/// allows it, server-side redirects included. Android cancels the main
/// frame's navigation, asks [stops] and loads the URL again with its headers
/// when allowed, as webview_flutter did; subframes are not asked, since
/// `loadUrl` cannot load one. Windows implements the hook through CDP
/// `Fetch.requestPaused`, which pauses every document hop: Pixiv's authorize
/// → post-redirect → login chain died mid-redirect as CONNECTION_ABORTED.
/// There the navigation is stopped as it starts ([onLoadStart]).
class WebNavigationGuard {
  WebNavigationGuard(
    PlatformCaps caps,
    this.stops, {
    this.allowContentAccess = false,
  }) : beforeLoad = !caps.isWindows;

  /// Whether the main frame's navigation to a URL must not go on; it may
  /// act on the URL (open a page, exchange a code).
  final bool Function(String url) stops;

  /// Whether navigations are asked about before they happen.
  final bool beforeLoad;

  /// Whether Android WebView `content://` access is enabled (only for armed
  /// reverse-image FileProvider uploads).
  final bool allowContentAccess;

  InAppWebViewSettings get settings => InAppWebViewSettings(
    javaScriptEnabled: true,
    useShouldOverrideUrlLoading: beforeLoad,
    allowFileAccess: false,
    allowContentAccess: allowContentAccess,
  );

  Future<NavigationActionPolicy?> Function(
    InAppWebViewController controller,
    NavigationAction action,
  )?
  get shouldOverrideUrlLoading => beforeLoad ? _beforeLoad : null;

  void Function(InAppWebViewController controller, WebUri? url)?
  get onLoadStart => beforeLoad ? null : stopAsStarted;

  Future<NavigationActionPolicy?> _beforeLoad(
    InAppWebViewController controller,
    NavigationAction action,
  ) async {
    final url = action.request.url;
    if (url == null || !action.isForMainFrame) {
      return NavigationActionPolicy.ALLOW;
    }
    return stops(url.toString())
        ? NavigationActionPolicy.CANCEL
        : NavigationActionPolicy.ALLOW;
  }

  /// Stops a navigation that has started, when [stops] says so.
  void stopAsStarted(InAppWebViewController controller, WebUri? url) {
    if (url == null) return;
    if (stops(url.toString())) unawaited(controller.stopLoading());
  }
}

/// Tracks embedded [InAppWebViewController] history so back runs `goBack()`.
class WebViewBackController extends ValueNotifier<bool> {
  WebViewBackController() : super(false);
  InAppWebViewController? _controller;
  var _seq = 0, _popping = false, _disposed = false;

  void attach(InAppWebViewController? controller) {
    if (_disposed || identical(_controller, controller)) return;
    _controller = controller;
    if (controller == null) {
      _seq++;
      value = false;
      return;
    }
    unawaited(sync());
  }

  Future<void> sync() async {
    final c = _controller;
    final seq = ++_seq;
    var next = false;
    if (c != null && !_disposed) {
      try {
        next = await c.canGoBack();
      } on Object {
        // WebView disposed mid-query.
      }
    }
    if (!_disposed && seq == _seq && identical(c, _controller)) value = next;
  }

  Future<void> handlePop(
    BuildContext context, {
    VoidCallback? onGoBack,
    bool Function()? isEnabled,
  }) async {
    final c = _controller;
    if (_popping) return;
    _popping = true;
    bool active() =>
        !_disposed && identical(c, _controller) && (isEnabled?.call() ?? true);
    try {
      if (c != null && await c.canGoBack()) {
        if (!active()) return;
        await c.goBack();
        if (!active()) return;
        onGoBack?.call();
        await sync();
        return;
      }
    } on Object {
      // WebView gone; fall through to pop.
    } finally {
      _popping = false;
    }
    if (_disposed || !identical(c, _controller)) return;
    value = false;
    if ((isEnabled?.call() ?? true) && context.mounted) {
      final nav = Navigator.of(context);
      if (nav.canPop()) nav.pop();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _controller = null;
    _seq++;
    super.dispose();
  }
}

/// Intercepts back via `goBack()` while [back] has history and [enabled] holds.
Widget webViewPopScope({
  required WebViewBackController back,
  bool enabled = true,
  VoidCallback? onGoBack,
  bool Function()? isEnabled,
  required Widget child,
}) => ValueListenableBuilder<bool>(
  valueListenable: back,
  builder: (context, canGoBack, child) => PopScope(
    canPop: !(enabled && canGoBack),
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) {
        unawaited(
          back.handlePop(context, onGoBack: onGoBack, isEnabled: isEnabled),
        );
      }
    },
    child: child!,
  ),
  child: child,
);
