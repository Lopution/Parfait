import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../pixiv_image.dart';
import 'home_shell_metrics.dart';

/// A page first decodes at twice the screen's width, sharp up to a 2x
/// zoom, instead of the whole file: an original is thousands of pixels
/// on a side, tens of megabytes decoded, and slow to decode on a swipe.
const double viewerPreviewScale = 2.0;

/// Ceiling on the viewer's initial preview decode width so wide 4K desktop
/// windows do not allocate 80-150 MB preview textures before the user zooms
/// (zooming past [viewerPreviewScale] promotes to the uncapped original).
const int kMaxViewerPreviewDecodeWidth = 2560;

/// The decode width of an image viewer page's preview; both `openImageViewer`
/// and `ImageViewerPage` use this so the preloaded cache entry matches.
int viewerPreviewDecodeWidth(BuildContext context, {bool listen = true}) {
  final dpr = listen
      ? MediaQuery.devicePixelRatioOf(context)
      : (context
                .getInheritedWidgetOfExactType<MediaQuery>()
                ?.data
                .devicePixelRatio ??
            View.maybeOf(context)?.devicePixelRatio ??
            1.0);
  return math.min(
    kMaxViewerPreviewDecodeWidth,
    PixivImage.decodeWidthFor(
      HomeShellChrome.contentSizeOf(context, listen: listen).width *
          viewerPreviewScale,
      devicePixelRatio: dpr,
    ),
  );
}

/// Whether the viewer chrome (top bar + bottom bar) is visible. This is
/// session-level state: it deliberately survives page turns, keyboard turns,
/// page-sheet jumps and `replaceImageViewerPage` route swaps — the user asked
/// for an immersive view and it stays immersive until they ask otherwise.
bool viewerSessionChromeVisible = true;

typedef ViewerPageListener = void Function(int illustId, int page);

final Map<int, int> _viewerLastPages = <int, int>{};
final Set<ViewerPageListener> _viewerPageListeners = <ViewerPageListener>{};

/// Reports the viewer's current [page] for [illustId] so underlying detail
/// stages sync their active page and Hero bounds before the viewer closes.
void reportViewerPage(int illustId, int page) {
  _viewerLastPages[illustId] = page;
  for (final listener in List<ViewerPageListener>.of(_viewerPageListeners)) {
    listener(illustId, page);
  }
}

/// Last page reported by an active or recently closed viewer for [illustId].
int? lastViewerPageFor(int illustId) => _viewerLastPages[illustId];

/// Subscribes to live viewer page updates (leak-free; no `ChangeNotifier`).
void addViewerPageListener(ViewerPageListener listener) =>
    _viewerPageListeners.add(listener);

/// Unsubscribes a listener added via [addViewerPageListener].
void removeViewerPageListener(ViewerPageListener listener) =>
    _viewerPageListeners.remove(listener);

/// A fresh viewer session opens with the chrome visible. `openImageViewer` is
/// the session entry — in-session page swaps go through
/// `replaceImageViewerPage` and must not reset this.
void beginImageViewerSession() {
  viewerSessionChromeVisible = true;
}

/// Test hook: resets the session-level viewer state so widget tests are
/// independent of each other's chrome toggles.
@visibleForTesting
void debugResetViewerSession() {
  viewerSessionChromeVisible = true;
  _viewerLastPages.clear();
  _viewerPageListeners.clear();
}
