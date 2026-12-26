import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';

import '../../core/platform/desktop_file_drop.dart';
import '../../core/platform/platform_caps.dart';
import '../motion/hero_chrome.dart' show DirectAnimatedOpacity;
import '../motion/motion_tokens.dart';

/// Wraps a desktop page body to accept OS file drag-and-drop while the route
/// is active, painting a themed highlight scrim during drag hover.
class DesktopFileDropTarget extends ConsumerStatefulWidget {
  const DesktopFileDropTarget({
    super.key,
    required this.hint,
    required this.icon,
    required this.onFilesDropped,
    required this.child,
  });

  final String hint;
  final IconData icon;
  final ValueChanged<List<String>> onFilesDropped;
  final Widget child;

  @override
  ConsumerState<DesktopFileDropTarget> createState() =>
      _DesktopFileDropTargetState();
}

class _DesktopFileDropTargetState extends ConsumerState<DesktopFileDropTarget> {
  StreamSubscription<DesktopFileDropEvent>? _sub;
  DesktopFileDropSource? _source;
  bool _dragging = false;
  bool _overlayMounted = false;

  bool get _isRouteCurrent => ModalRoute.of(context)?.isCurrent ?? true;

  void _bindSource(DesktopFileDropSource source, bool enabled) {
    if (!enabled) {
      unawaited(_sub?.cancel());
      _sub = null;
      _source = null;
      if (_dragging || _overlayMounted) {
        _dragging = false;
        _overlayMounted = false;
      }
      return;
    }
    if (identical(_source, source) && _sub != null) return;
    unawaited(_sub?.cancel());
    _source = source;
    _sub = source.events.listen(_handleEvent);
  }

  void _handleEvent(DesktopFileDropEvent event) {
    if (!mounted) return;
    switch (event) {
      case DesktopFileDropEntered():
        if (!_isRouteCurrent) return;
        if (!_dragging || !_overlayMounted) {
          setState(() {
            _dragging = true;
            _overlayMounted = true;
          });
        }
      case DesktopFileDropExited():
        if (_dragging) {
          setState(() => _dragging = false);
        }
      case DesktopFileDropped(:final paths):
        final active = _isRouteCurrent;
        if (_dragging) {
          setState(() => _dragging = false);
        }
        if (active && paths.isNotEmpty) {
          widget.onFilesDropped(paths);
        }
    }
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final caps = ref.watch(platformCapsProvider);
    final source = ref.watch(desktopFileDropSourceProvider);
    _bindSource(source, caps.isDesktop);

    if (!caps.isDesktop) {
      return widget.child;
    }

    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final duration = MotionTokens.resolve(context, MotionTokens.stateFade);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: DirectAnimatedOpacity(
              opacity: _dragging ? 1.0 : 0.0,
              duration: duration,
              onEnd: () {
                if (!_dragging && _overlayMounted && mounted) {
                  setState(() => _overlayMounted = false);
                }
              },
              child: _dragging || _overlayMounted
                  ? Padding(
                      padding: const EdgeInsets.all(ParfaitSpacing.lg),
                      child: DecoratedBox(
                        key: _dragging
                            ? const ValueKey('desktop-file-drop-overlay')
                            : null,
                        decoration: ShapeDecoration(
                          color: colors.surfaces.pageGallery.withValues(
                            alpha: 0.92,
                          ),
                          shape: RoundedSuperellipseBorder(
                            borderRadius: ParfaitShape.group,
                            side: BorderSide(
                              color: colors.accentFill,
                              width: 2,
                            ),
                          ),
                        ),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(ParfaitSpacing.xl),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  widget.icon,
                                  size: 40,
                                  color: colors.accentFill,
                                ),
                                const SizedBox(height: ParfaitSpacing.md),
                                Text(
                                  widget.hint,
                                  textAlign: TextAlign.center,
                                  style: theme.typography.titleMedium,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ],
    );
  }
}
