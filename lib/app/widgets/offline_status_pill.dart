import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/actionqueue/action_bootstrap.dart';
import '../../core/network/network_restore_signal.dart';
import '../../l10n/context.dart';
import '../icons/app_icons.dart';
import '../motion/motion_tokens.dart';
import '../navigation/home_shell_metrics.dart';
import '../ui/ui.dart';
import 'prompt_anchor.dart';

/// Floating offline-status pill anchored above the home bottom bar (or bottom
/// safe area on rail/covered layouts) so it never overlaps `AppTopBar`,
/// `FuncBottomNav`, or prompts (`PromptAnchor`) and wraps localized labels
/// without truncation (`LAYOUT-01`).
class OfflineStatusPill extends ConsumerStatefulWidget {
  const OfflineStatusPill({super.key, required this.currentBranch});

  final int currentBranch;

  @override
  ConsumerState<OfflineStatusPill> createState() => _OfflineStatusPillState();
}

class _OfflineStatusPillState extends ConsumerState<OfflineStatusPill> {
  final _anchorExtent = ValueNotifier<double>(0.0);
  double _pillHeight = 0.0;
  double _bottomInset = 0.0;
  bool _visible = false;

  void _syncAnchor() {
    final next = _visible && _pillHeight > 0 ? _bottomInset + _pillHeight : 0.0;
    if (_anchorExtent.value != next) _anchorExtent.value = next;
  }

  void _onPillHeight(double height) {
    _pillHeight = height;
    _syncAnchor();
  }

  @override
  void dispose() {
    _anchorExtent.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final offline = ref.watch(networkIsOfflineProvider);
    final pending = offline
        ? (ref.watch(actionQueuePendingCountProvider).value ?? 0)
        : 0;
    final l10n = offline ? context.maybeL10n : null;
    final label = l10n == null
        ? null
        : pending > 0
        ? l10n.networkOfflineWithPending(pending)
        : l10n.networkOfflineBanner;
    Widget child = const SizedBox.shrink();
    if (label != null) {
      final theme = ParfaitTheme.of(context);
      final c = theme.colors;
      child = Semantics(
        key: const ValueKey('home-offline-banner'),
        liveRegion: true,
        child: ParfaitTappable(
          borderRadius: ParfaitShape.pill,
          minHitSize: const Size(0, ParfaitSpacing.touchMin),
          onTap: () {
            final router = GoRouter.maybeOf(context);
            if (router != null &&
                router.state.uri.path != '/settings/network') {
              unawaited(router.push<void>('/settings/network'));
            }
          },
          child: ParfaitSurface(
            color: c.surfaces.floating,
            borderRadius: ParfaitShape.pill,
            borderSide: BorderSide(color: c.neutralHairline),
            shadows: theme.isDark
                ? ParfaitElevation.floatingDark
                : ParfaitElevation.floatingLight,
            padding: const EdgeInsets.symmetric(
              horizontal: ParfaitSpacing.md,
              vertical: ParfaitSpacing.xs,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: ParfaitSpacing.xs,
              children: [
                Icon(AppIcons.cloudOff, size: 15, color: c.warning),
                Flexible(
                  child: Text(
                    label,
                    style: theme.typography.labelMedium.copyWith(
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final chrome = HomeShellChrome.maybeOf(context);
    final bar = chrome?.bottomBarExtent ?? 0.0;
    final covered =
        bar > 0 &&
        ref.watch(
          branchStackCoveredProvider.select(
            (s) => s.contains(widget.currentBranch),
          ),
        );
    final extent = covered ? 0.0 : bar;
    final safe = MediaQuery.paddingOf(context).bottom;
    final anim = extent > 0
        ? chrome!.bottomBarVisibility
        : kAlwaysDismissedAnimation;
    _visible = label != null;
    // Publish clearance to PromptHost so SnackBars rest above the pill.
    return PromptAnchor(
      extent: _anchorExtent,
      child: AnimatedBuilder(
        animation: anim,
        child: _MeasureHeight(
          onHeight: _onPillHeight,
          child: AnimatedSwitcher(
            duration: MotionTokens.resolve(context, MotionTokens.stateFade),
            child: child,
          ),
        ),
        builder: (_, pill) {
          _bottomInset =
              math.max(safe, extent * anim.value) + ParfaitSpacing.sm;
          _syncAnchor();
          return Padding(
            padding: EdgeInsets.only(
              left: ParfaitSpacing.lg,
              right: ParfaitSpacing.lg,
              bottom: _bottomInset,
            ),
            child: pill,
          );
        },
      ),
    );
  }
}

class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasureHeight renderObject,
  ) => renderObject.onHeight = onHeight;
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _lastHeight;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (_lastHeight != height) {
      _lastHeight = height;
      onHeight(height);
    }
  }
}
