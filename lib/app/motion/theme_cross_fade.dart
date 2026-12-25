import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Switches the app theme in a single frame and fades a snapshot of the
/// previous frame out on top, avoiding per-frame [ThemeData.lerp] rebuilds
/// across the whole widget tree.
class ThemeCrossFade extends StatefulWidget {
  const ThemeCrossFade({
    super.key,
    required this.themeKey,
    required this.duration,
    required this.curve,
    this.enabled = true,
    required this.child,
  });

  /// Opaque identity of the active resolved theme (brightness, pure-black,
  /// system accent). Changing this captures the outgoing frame and cross-fades.
  final Object themeKey;
  final Duration duration;
  final Curve curve;

  /// When false (e.g. cold-start settings hydration before saved preferences
  /// arrive), theme changes apply directly without capturing a snapshot overlay.
  final bool enabled;
  final Widget child;

  @override
  State<ThemeCrossFade> createState() => _ThemeCrossFadeState();
}

class _ThemeCrossFadeState extends State<ThemeCrossFade>
    with SingleTickerProviderStateMixin {
  final _boundaryKey = GlobalKey();
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  )..addStatusListener(_onStatus);

  ui.Image? _snapshot;

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _clearSnapshot();
    }
  }

  void _clearSnapshot() {
    final old = _snapshot;
    if (old == null) return;
    _snapshot = null;
    old.dispose();
    if (mounted) setState(() {});
  }

  void _captureOutgoing() {
    if (widget.duration <= Duration.zero) {
      _clearSnapshot();
      return;
    }
    final ro = _boundaryKey.currentContext?.findRenderObject();
    if (ro is! RenderRepaintBoundary || !ro.attached || !ro.hasSize) return;
    if (ro.size.width < 1 || ro.size.height < 1) return;
    // Reading the last composited OffsetLayer directly avoids asserting
    // `!debugNeedsPaint` when the theme change triggered this build frame.
    // ignore: invalid_use_of_protected_member
    final layer = ro.layer;
    if (layer is! OffsetLayer) return;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    // Cap the 200ms fading ghost snapshot at 1.0x logical resolution (drawn
    // with FilterQuality.low) to avoid 4x-pixel synchronous toImageSync stalls
    // on the UI thread during theme/dark-mode switches.
    final captureDpr = dpr > 1.0 ? 1.0 : dpr;
    ui.Image? captured;
    try {
      captured = layer.toImageSync(
        Offset.zero & ro.size,
        pixelRatio: captureDpr,
      );
    } catch (_) {
      return;
    }
    _snapshot?.dispose();
    _snapshot = null;
    _controller
      ..duration = widget.duration
      ..value = 0;
    _snapshot = captured;
    unawaited(_controller.forward());
  }

  @override
  void didUpdateWidget(covariant ThemeCrossFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != oldWidget.duration) {
      _controller.duration = widget.duration;
    }
    if (!widget.enabled) {
      _clearSnapshot();
    } else if (oldWidget.enabled && widget.themeKey != oldWidget.themeKey) {
      _captureOutgoing();
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _controller.dispose();
    _snapshot?.dispose();
    _snapshot = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = RepaintBoundary(key: _boundaryKey, child: widget.child);
    final snapshot = _snapshot;
    // Keep the Stack permanently mounted so toggling snapshots never reparents
    // the entire root RepaintBoundary subtree through GlobalKey deactivation.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (snapshot != null)
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  final opacity =
                      (1.0 - widget.curve.transform(_controller.value)).clamp(
                        0.0,
                        1.0,
                      );
                  if (opacity <= 0.001) return const SizedBox.shrink();
                  return CustomPaint(
                    painter: _SnapshotFadePainter(
                      image: snapshot,
                      opacity: opacity,
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

class _SnapshotFadePainter extends CustomPainter {
  const _SnapshotFadePainter({required this.image, required this.opacity});

  final ui.Image image;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..filterQuality = FilterQuality.low
      ..color = Color.fromRGBO(0, 0, 0, opacity);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _SnapshotFadePainter oldDelegate) =>
      !identical(oldDelegate.image, image) || oldDelegate.opacity != opacity;
}
