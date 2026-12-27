import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/actionqueue/action_bootstrap.dart';
import '../../core/network/network_restore_signal.dart';
import '../../core/settings/theme_appearance_settings.dart';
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
  final _pillKey = GlobalKey();
  final _anchorExtent = ValueNotifier<double>(0.0);
  double _pillHeight = 0.0, _bottomInset = 0.0;
  bool _measurePending = false;

  void _syncAnchor() {
    final next = _pillHeight > 0 ? _bottomInset + _pillHeight : 0.0;
    if (_anchorExtent.value != next) _anchorExtent.value = next;
  }

  void _scheduleMeasure() {
    if (_measurePending) return;
    _measurePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measurePending = false;
      if (!mounted || !ref.read(networkIsOfflineProvider)) return;
      final ro = _pillKey.currentContext?.findRenderObject();
      final h = ro is RenderBox && ro.hasSize ? ro.size.height : 0.0;
      if (_pillHeight != h) {
        _pillHeight = h;
        _syncAnchor();
      }
    });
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
        : (pending > 0
              ? l10n.networkOfflineWithPending(pending)
              : l10n.networkOfflineBanner);
    Widget child = const SizedBox.shrink();
    if (label != null) {
      final theme = ParfaitTheme.of(context);
      final c = theme.colors;
      final isGlass =
          LiquidGlassSurface.resolveEffectiveMode(context) !=
          GlassMaterialMode.none;
      final glassShadows = [
        BoxShadow(
          color: const Color(0xFF000000).withValues(alpha: 0.04),
          blurRadius: 10,
          offset: const Offset(0, 2),
        ),
      ];
      child = Semantics(
        key: const ValueKey('home-offline-banner'),
        liveRegion: true,
        child: ParfaitTappable(
          borderRadius: ParfaitShape.pill,
          minHitSize: const Size(0, ParfaitSpacing.touchMin),
          onTap: () {
            final r = GoRouter.maybeOf(context);
            if (r != null && r.state.uri.path != '/settings/network') {
              unawaited(r.push<void>('/settings/network'));
            }
          },
          child: LiquidGlassSurface(
            style: LiquidGlassStyle.banner(c),
            opaqueColor: c.surfaces.floating,
            borderRadius: ParfaitShape.pill,
            borderSide: BorderSide(color: c.neutralHairline),
            shadows: isGlass
                ? glassShadows
                : (theme.isDark
                      ? ParfaitElevation.floatingDark
                      : ParfaitElevation.floatingLight),
            child: Padding(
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
    if (label != null) {
      _scheduleMeasure();
    } else {
      _pillHeight = 0.0;
    }
    return PromptAnchor(
      extent: _anchorExtent,
      child: AnimatedBuilder(
        animation: anim,
        child: NotificationListener<SizeChangedLayoutNotification>(
          onNotification: (_) {
            _scheduleMeasure();
            return false;
          },
          child: SizeChangedLayoutNotifier(
            key: _pillKey,
            child: AnimatedSwitcher(
              duration: MotionTokens.resolve(context, MotionTokens.stateFade),
              transitionBuilder: DirectFadeTransition.builder,
              child: child,
            ),
          ),
        ),
        builder: (_, pill) {
          _bottomInset =
              math.max(safe, extent * anim.value) + ParfaitSpacing.sm;
          _syncAnchor();
          return Padding(
            padding: EdgeInsets.fromLTRB(
              ParfaitSpacing.lg,
              0,
              ParfaitSpacing.lg,
              _bottomInset,
            ),
            child: pill,
          );
        },
      ),
    );
  }
}
