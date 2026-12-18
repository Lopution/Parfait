import 'dart:async';
import 'dart:math' as math;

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

/// Floating offline-status pill anchored above the home bottom bar (or bottom
/// safe area on rail/covered layouts) so it never overlaps `AppTopBar` or
/// `FuncBottomNav` and wraps localized labels without truncation (`LAYOUT-01`).
class OfflineStatusPill extends ConsumerWidget {
  const OfflineStatusPill({super.key, required this.currentBranch});

  final int currentBranch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
          branchStackCoveredProvider.select((s) => s.contains(currentBranch)),
        );
    final extent = covered ? 0.0 : bar;
    final safe = MediaQuery.paddingOf(context).bottom;
    final anim = extent > 0
        ? chrome!.bottomBarVisibility
        : kAlwaysDismissedAnimation;
    return AnimatedBuilder(
      animation: anim,
      child: AnimatedSwitcher(
        duration: MotionTokens.resolve(context, MotionTokens.stateFade),
        child: child,
      ),
      builder: (_, pill) => Padding(
        padding: EdgeInsets.only(
          left: ParfaitSpacing.lg,
          right: ParfaitSpacing.lg,
          bottom: math.max(safe, extent * anim.value) + ParfaitSpacing.sm,
        ),
        child: pill,
      ),
    );
  }
}
