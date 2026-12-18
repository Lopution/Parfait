import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../../core/paging/paged_feed_controller.dart';
import '../../../l10n/context.dart';
import '../../motion/motion_tokens.dart' show TickerModeWatch;
import '../../pull_to_refresh.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../app_snack_bar.dart';
import '../errors/error_details.dart';
import 'feed_states.dart';

/// Structural view of [AsyncValue<PagedFeedState>] for feed grid bodies.
///
/// When a feed already has loaded items (`ids.isNotEmpty`), equality ignores
/// tail-only (`loadMorePhase`, `loadMoreError`, `loadMorePaused`) and
/// `refreshPhase` transitions so starting a load-more spinner or refresh never
/// rebuilds `IllustFeedGrid` or re-runs O(N) entity lookups. Empty/all-hidden
/// feeds still track `loadMorePhase`/`loadMoreError` so `FeedAllHidden` stays
/// live (`FEED-22`).
class FeedBodySnapshot {
  const FeedBodySnapshot(this.async);

  final AsyncValue<PagedFeedState> async;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! FeedBodySnapshot) return false;
    final a = async;
    final b = other.async;
    if (a.runtimeType != b.runtimeType) return false;
    if (a.hasError != b.hasError || a.error != b.error) return false;
    final va = a.value;
    final vb = b.value;
    if (va == null || vb == null) return va == vb;
    if (!identical(va.ids, vb.ids) ||
        va.initialPhase != vb.initialPhase ||
        va.initialError != vb.initialError ||
        va.exhausted != vb.exhausted) {
      return false;
    }
    if (va.ids.isEmpty) {
      return va.loadMorePhase == vb.loadMorePhase &&
          va.loadMoreError == vb.loadMoreError &&
          va.loadMorePaused == vb.loadMorePaused;
    }
    return true;
  }

  @override
  int get hashCode {
    final v = async.value;
    return Object.hash(
      async.runtimeType,
      async.error,
      v == null ? null : identityHashCode(v.ids),
      v?.initialPhase,
      v?.initialError,
      v?.exhausted,
      v != null && v.ids.isEmpty ? v.loadMorePhase : null,
    );
  }
}

/// Self-subscribing [FeedTail] that watches only tail-relevant fields of
/// [provider], isolating load-more spinner/error/pause rebuilds to the bottom
/// sliver alone.
class ProviderFeedTail extends ConsumerWidget {
  const ProviderFeedTail({
    super.key,
    required this.provider,
    this.onRetry,
    this.errorTitle,
    required this.retryLabel,
    this.endMessage,
    this.padding = const EdgeInsets.all(ParfaitSpacing.lg),
  });

  final ProviderListenable<AsyncValue<PagedFeedState>> provider;
  final VoidCallback? onRetry;
  final String? errorTitle;
  final String retryLabel;
  final String? endMessage;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final slice = ref.watch(
      provider.select((async) {
        final f = async.value;
        if (f == null) return null;
        return (
          loadMorePhase: f.loadMorePhase,
          loadMoreError: f.loadMoreError,
          loadMorePaused: f.loadMorePaused,
          exhausted: f.exhausted,
        );
      }),
    );
    if (slice == null) return const SizedBox(height: ParfaitSpacing.lg);
    return FeedTail(
      feed: PagedFeedState(
        loadMorePhase: slice.loadMorePhase,
        loadMoreError: slice.loadMoreError,
        loadMorePaused: slice.loadMorePaused,
        exhausted: slice.exhausted,
      ),
      onRetry: onRetry,
      errorTitle: errorTitle,
      retryLabel: retryLabel,
      endMessage: endMessage,
      padding: padding,
    );
  }
}

/// Surfaces pull-to-refresh failures on a loaded [PagedFeedController] feed as
/// a transient prompt with a Retry action, leaving the existing list intact,
/// while isolating `TickerMode` and `ModalRoute` subscriptions from the
/// enclosing feed body (`MOTION-10`).
///
/// Failures arriving while the feed is offstage, covered by another route, or
/// translated off-clip on frame 0 of a tab slide remain unconsumed on the
/// controller and replay as soon as the feed becomes visible on screen.
class FeedRefreshErrorListener extends ConsumerStatefulWidget {
  const FeedRefreshErrorListener({
    super.key,
    required this.provider,
    required this.controller,
    this.action,
    required this.child,
  });

  final ProviderListenable<AsyncValue<PagedFeedState>> provider;
  final PagedFeedController Function() controller;
  final String? action;
  final Widget child;

  @override
  ConsumerState<FeedRefreshErrorListener> createState() =>
      _FeedRefreshErrorListenerState();
}

class _FeedRefreshErrorListenerState
    extends ConsumerState<FeedRefreshErrorListener>
    with TickerModeWatch {
  static const _maxVisibleRetryFrames = 60;

  bool _awaitingVisibleFrame = false;
  int _visibleRetryFrames = 0;

  bool get _isActive =>
      mounted && tickersEnabled && (ModalRoute.isCurrentOf(context) ?? true);

  @override
  void didChangeTickerMode(bool enabled) {
    if (enabled &&
        _isActive &&
        ref.read(widget.provider).asData?.value.refreshPhase ==
            FeedPhase.error &&
        widget.controller().hasRefreshError) {
      _visibleRetryFrames = 0;
      _scheduleCheck();
    }
  }

  void _scheduleCheck() {
    if (_awaitingVisibleFrame || !mounted) return;
    _awaitingVisibleFrame = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _awaitingVisibleFrame = false;
      _presentRefreshError();
    });
  }

  void _presentRefreshError() {
    if (!mounted) return;
    if (!isRenderBoxVisibleOnScreen(context)) {
      // A tab sliding into view flips TickerMode on frame 0 while
      // FractionalTranslation still places it off-clip; re-check passively on
      // subsequent animation frames (capped per QUAL-04) without scheduling
      // extra frames.
      if (_isActive &&
          widget.controller().hasRefreshError &&
          _visibleRetryFrames < _maxVisibleRetryFrames) {
        _visibleRetryFrames++;
        _scheduleCheck();
      }
      return;
    }
    _visibleRetryFrames = 0;
    final error = widget.controller().consumeRefreshError();
    if (error == null) return;
    final l10n = context.l10n;
    showErrorSnackBar(
      context,
      action: widget.action ?? l10n.recommendedRefreshFailed,
      error: error,
      snackBarAction: PromptAction(
        label: l10n.retry,
        onPressed: () {
          if (!mounted) return;
          unawaited(widget.controller().refresh());
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = tickersEnabled && (ModalRoute.isCurrentOf(context) ?? true);
    if (active &&
        ref.read(widget.provider).asData?.value.refreshPhase ==
            FeedPhase.error &&
        widget.controller().hasRefreshError) {
      _visibleRetryFrames = 0;
      _scheduleCheck();
    }

    ref.listen<AsyncValue<PagedFeedState>>(widget.provider, (previous, next) {
      final feed = next.asData?.value;
      final wasError = previous?.asData?.value.refreshPhase == FeedPhase.error;
      if (feed == null || feed.refreshPhase != FeedPhase.error || wasError) {
        return;
      }
      _visibleRetryFrames = 0;
      _presentRefreshError();
    });

    return widget.child;
  }
}
