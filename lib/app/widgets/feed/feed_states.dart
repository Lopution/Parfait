import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/error_category.dart';
import '../../../core/network/api_error.dart';
import '../../../core/network/network_restore_signal.dart';
import '../../../core/paging/paged_feed_controller.dart';
import '../../../l10n/context.dart';
import '../../motion/state_fade.dart';
import '../../ui/controls/parfait_spinner.dart';
import '../errors/error_details.dart';
import '../../icons/app_icons.dart';
import '../../icons/ui_icons.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../../ui/chrome/parfait_scaffold.dart';
import '../../ui/controls/parfait_button.dart';
import '../../ui/primitives/parfait_status_badge.dart';
import '../../ui/theme/parfait_theme_data.dart';

export 'feed_body_slice.dart'
    show FeedBodySnapshot, FeedRefreshErrorListener, ProviderFeedTail;
export 'paged_feed_view.dart'
    show DelayedLoadingGate, PagedFeedScrollHost, PagedFeedView;

/// Shared feed-tail widget: load-more spinner, load-more error + retry,
/// "continue" once automatic paging paused, and the exhausted marker.
/// Consumes [PagedFeedState] phase semantics; error and end texts and the
/// retry wiring stay caller-owned. [onRetry] also continues a paused feed
/// (`PagedFeedController.retryLoadMore`).
class FeedTail extends StatelessWidget {
  const FeedTail({
    super.key,
    required this.feed,
    this.onRetry,
    this.errorTitle,
    required this.retryLabel,
    this.endMessage,
    this.padding = const EdgeInsets.all(ParfaitSpacing.lg),
  });

  final PagedFeedState feed;
  final VoidCallback? onRetry;

  /// Optional translated title shown above the load-more error row.
  final String? errorTitle;
  final String retryLabel;

  /// Optional translated marker rendered when the feed is exhausted.
  final String? endMessage;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    Widget centered(Widget child, [EdgeInsetsGeometry? pad]) => Padding(
      padding: pad ?? padding,
      child: Center(child: child),
    );
    const defaultPad = EdgeInsets.all(ParfaitSpacing.lg);
    final Object kind;
    final Widget child;
    if (feed.showLoadMoreSpinner) {
      kind = 'spinner';
      child = centered(const ParfaitSpinner(size: 20), defaultPad);
    } else if (feed.showLoadMoreError) {
      kind = 'error';
      final loadMoreError = feed.loadMoreError;
      final retry = onRetry;
      final category = loadMoreError == null
          ? null
          : categorizeError(loadMoreError);
      final tail = centered(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (errorTitle != null || loadMoreError != null)
              _liveMessage([
                if (errorTitle != null) Text(errorTitle!),
                if (loadMoreError != null)
                  ..._errorDetailWidgets(
                    context,
                    action: errorTitle ?? 'load more',
                    error: loadMoreError,
                    category: category,
                  ),
              ]),
            Wrap(
              spacing: ParfaitSpacing.sm,
              runSpacing: ParfaitSpacing.xs,
              alignment: WrapAlignment.center,
              children: [
                ParfaitButton.quiet(
                  onPressed: onRetry,
                  child: Text(retryLabel),
                ),
                ?_errorSettingsAction(context, category, quiet: true),
              ],
            ),
          ],
        ),
        defaultPad,
      );
      child = retry == null
          ? tail
          : RetryOnNetworkRestore(
              error: loadMoreError,
              onRetry: retry,
              child: tail,
            );
    } else if (feed.loadMorePaused && onRetry != null) {
      kind = 'paused';
      child = centered(
        ParfaitButton.quiet(
          key: const Key('feed-continue-loading'),
          onPressed: onRetry,
          icon: UiIcons.expandMore,
          child: Text(context.l10n.feedContinueLoading),
        ),
      );
    } else if (feed.exhausted && endMessage != null) {
      kind = 'exhausted';
      child = centered(_secondaryText(context, endMessage!));
    } else {
      kind = 'idle';
      child = const SizedBox(height: ParfaitSpacing.lg);
    }
    return StateFade(kind: kind, child: child);
  }
}

/// Shared first-load state: one centred indicator with an optional
/// translated caption, plus a delayed reassurance hint and Network Settings
/// shortcut when loading stalls on weak networks.
class FeedLoading extends StatefulWidget {
  const FeedLoading({super.key, this.label});

  /// Wait before surfacing the slow-loading hint so fast loads stay quiet.
  static const slowHintDelay = Duration(seconds: 6);

  /// Optional translated caption under the indicator; doubles as the
  /// indicator's semantics label.
  final String? label;

  @override
  State<FeedLoading> createState() => _FeedLoadingState();
}

class _FeedLoadingState extends State<FeedLoading> {
  Timer? _slowTimer;
  var _slow = false;

  @override
  void initState() {
    super.initState();
    _slowTimer = Timer(FeedLoading.slowHintDelay, () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = _slow ? context.maybeL10n : null;
    return _StatusCenter(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ParfaitSpinner(semanticsLabel: widget.label),
          if (widget.label case final label?) ...[
            const SizedBox(height: ParfaitSpacing.md),
            _secondaryText(context, label),
          ],
          if (l10n != null)
            StateFade.onMount(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  ParfaitSpacing.xl,
                  ParfaitSpacing.md,
                  ParfaitSpacing.xl,
                  0,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: _secondaryText(context, l10n.feedSlowLoadingHint),
                    ),
                    ?_errorSettingsAction(
                      context,
                      ErrorCategory.network,
                      quiet: true,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Shared empty/status widget for a feed with no content (or a transient
/// status such as loading/restricted). Renders icon + title, plus an optional
/// refresh button when [onRefresh] is provided.
class FeedEmpty extends StatelessWidget {
  const FeedEmpty({
    super.key,
    this.icon = UiIcons.inbox,
    required this.title,
    this.detail,
    this.error,
    this.onRefresh,
    this.retryLabel,
    this.actionLabel,
    this.onAction,
    this.actionIcon = AppIcons.edit,
  }) : assert(
         onRefresh == null || retryLabel != null,
         'retryLabel is required when onRefresh is provided',
       ),
       assert(
         onAction == null || actionLabel != null,
         'actionLabel is required when onAction is provided',
       ),
       assert(
         error == null || detail == null,
         'error already supplies the category line',
       );

  final IconData icon;
  final String title;
  final String? detail;

  /// When set, the detail line is the localized category of this error and
  /// the raw text goes to the crash log ([FailureReport]).
  final Object? error;

  /// Offered only where content can still arrive: a live feed that is empty
  /// for now, or a failure ([error] set). Content that is simply not there
  /// — a user without works, an empty history — gets no button (U4).
  final Future<void> Function()? onRefresh;

  /// Translated label for the refresh button: `refresh` for an empty live
  /// feed, `retry` for a failure. Required whenever [onRefresh] is provided
  /// — a hardcoded default is how English 'Refresh' leaked into every
  /// locale.
  final String? retryLabel;

  /// Optional other action (e.g. "modify search" on an empty result page).
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData actionIcon;

  @override
  Widget build(BuildContext context) {
    final content = _statusView(
      context,
      icon: icon,
      title: title,
      error: error,
      detail: detail,
      actionSpacing: ParfaitSpacing.md,
      physics: error == null ? const _OverflowScrollPhysics() : null,
      actions: [
        if (onRefresh != null)
          StateActionButton(label: retryLabel!, onPressed: onRefresh),
        if (onAction != null)
          StateActionButton(
            label: actionLabel!,
            icon: actionIcon,
            onPressed: onAction,
          ),
      ],
    );
    final refresh = onRefresh;
    return error == null || refresh == null
        ? content
        : RetryOnNetworkRestore(
            error: error,
            onRetry: () => unawaited(refresh()),
            child: content,
          );
  }
}

/// A filtered feed with nothing to show yet although the server has more
/// ([PagedFeedState.isAllHidden]): it says the loaded works are blocked,
/// muted or filtered out and loads on, a page and its refills per tap,
/// never on its own (user decision 10-28: walking the results unasked
/// could fetch them all).
class FeedAllHidden extends StatelessWidget {
  const FeedAllHidden({
    super.key,
    required this.feed,
    required this.onLoadMore,
  });

  final PagedFeedState feed;

  /// The feed's user-initiated load-more (`retryLoadMore`).
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (feed.showLoadMoreSpinner) {
      return FeedLoading(label: l10n.contentLoading);
    }
    final error = feed.showLoadMoreError ? feed.loadMoreError : null;
    final content = FeedEmpty(
      icon: AppIcons.eyeOff,
      title: l10n.feedAllHidden,
      error: error,
      actionLabel: l10n.feedContinueLoading,
      actionIcon: UiIcons.expandMore,
      onAction: onLoadMore,
    );
    // A failed load the user asked for retries once the network is back.
    return error == null
        ? content
        : RetryOnNetworkRestore(
            error: error,
            onRetry: onLoadMore,
            child: content,
          );
  }
}

/// Shared feed error state (initial-load failure). Callers keep their own
/// error mapping: [title] and [retryLabel] are already translated, [error]
/// renders as its localized category, its raw text recorded by
/// [FailureReport] — never shown.
class FeedError extends StatelessWidget {
  const FeedError({
    super.key,
    required this.title,
    required this.onRetry,
    required this.retryLabel,
    this.error,
    this.scrollable = true,
  });

  final String title;
  final Object? error;
  final VoidCallback onRetry;
  final String retryLabel;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final category = error == null ? null : categorizeError(error!);
    return RetryOnNetworkRestore(
      error: error,
      onRetry: onRetry,
      child: _statusView(
        context,
        icon: AppIcons.cloudOff,
        title: title,
        error: error,
        category: category,
        scrollable: scrollable,
        actions: [
          StateActionButton(label: retryLabel, onPressed: onRetry),
          ?_errorSettingsAction(context, category),
        ],
      ),
    );
  }
}

/// Takes a drag only while its content overflows; otherwise the drag goes
/// to the scroll around it.
class _OverflowScrollPhysics extends ScrollPhysics {
  const _OverflowScrollPhysics({super.parent});

  @override
  _OverflowScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _OverflowScrollPhysics(parent: buildParent(ancestor));

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) =>
      allowUserScrolling &&
      (position.pixels != 0 ||
          position.minScrollExtent != position.maxScrollExtent);
}

TextStyle _secondaryBodyStyle(BuildContext context) => ParfaitTheme.of(context)
    .typography
    .bodySmall
    .copyWith(color: ParfaitTheme.colorsOf(context).textSecondary);

Text _secondaryText(BuildContext context, String text) => Text(
  text,
  style: _secondaryBodyStyle(context),
  textAlign: TextAlign.center,
);

Widget _liveMessage(List<Widget> children) => Semantics(
  liveRegion: true,
  child: Column(mainAxisSize: MainAxisSize.min, children: children),
);

Widget _statusView(
  BuildContext context, {
  required IconData icon,
  required String title,
  Object? error,
  ErrorCategory? category,
  String? detail,
  required List<Widget> actions,
  double actionSpacing = ParfaitSpacing.sm,
  bool scrollable = true,
  ScrollPhysics? physics,
}) {
  final column = Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      ParfaitStatusBadge(icon: icon),
      const SizedBox(height: ParfaitSpacing.lg),
      _liveMessage([
        Text(
          title,
          style: ParfaitTheme.of(context).typography.titleSmall.copyWith(
            color: ParfaitTheme.colorsOf(context).textPrimary,
          ),
          textAlign: TextAlign.center,
        ),
        if (error != null) ...[
          const SizedBox(height: ParfaitSpacing.sm),
          ..._errorDetailWidgets(
            context,
            action: title,
            error: error,
            category: category,
          ),
        ] else if (detail != null) ...[
          const SizedBox(height: ParfaitSpacing.sm),
          _secondaryText(context, detail),
        ],
      ]),
      if (actions.isNotEmpty) ...[
        const SizedBox(height: ParfaitSpacing.md),
        Wrap(
          spacing: actionSpacing,
          runSpacing: ParfaitSpacing.sm,
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: actions,
        ),
      ],
    ],
  );
  const pad = EdgeInsets.all(ParfaitSpacing.xl);
  return StateFade.onMount(
    child: _StatusCenter(
      child: scrollable
          ? SingleChildScrollView(padding: pad, physics: physics, child: column)
          : Padding(padding: pad, child: column),
    ),
  );
}

Widget? _errorSettingsAction(
  BuildContext context,
  ErrorCategory? category, {
  bool quiet = false,
}) {
  final router = GoRouter.maybeOf(context);
  final l10n = context.maybeL10n;
  if (router == null || l10n == null) return null;
  final target = switch (category) {
    ErrorCategory.network ||
    ErrorCategory.timeout ||
    ErrorCategory.localNetwork => (
      '/settings/network',
      l10n.networkSettings,
      AppIcons.network,
    ),
    ErrorCategory.unauthorized => (
      '/settings/account',
      l10n.accountSettings,
      AppIcons.accountManage,
    ),
    _ => null,
  };
  if (target == null) return null;
  final (route, label, icon) = target;
  return ParfaitButton(
    variant: quiet ? ParfaitButtonVariant.quiet : ParfaitButtonVariant.tonal,
    icon: icon,
    onPressed: () {
      if (ModalRoute.of(context) is PopupRoute) Navigator.of(context).pop();
      unawaited(router.push<void>(route));
    },
    child: Text(label),
  );
}

List<Widget> _errorDetailWidgets(
  BuildContext context, {
  required String action,
  required Object error,
  ErrorCategory? category,
}) => [
  _secondaryText(
    context,
    errorCategoryText(context, category ?? categorizeError(error)),
  ),
  FailureReport(action: action, error: error),
];

/// Places a status view on the area under the page's toolbar, the bar's
/// extension (tabs, a filter row, a search field) counted in: an empty or
/// failed page shows its status as high whether or not its bar carries
/// tabs, and a first load and the state after it share the spot. The spot
/// is the optical centre, a little above the middle.
class _StatusCenter extends SingleChildRenderObjectWidget {
  const _StatusCenter({required super.child});

  /// The extension under the page's top bar, read on each layout: a bar that
  /// gains or loses one resizes the body, which lays this out again, while an
  /// unchanged body may never rebuild.
  static double _extensionOf(BuildContext context) =>
      ParfaitScaffoldScope.readTopBarExtensionOf(context);

  @override
  _RenderStatusCenter createRenderObject(BuildContext context) =>
      _RenderStatusCenter(() => _extensionOf(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderStatusCenter renderObject,
  ) => renderObject.extension = () => _extensionOf(context);
}

/// Places its child at the optical centre of its box extended up by the
/// bar's extension, kept inside the box. Without a height to fill (in a
/// scrollable) it is the child over the extension's height of space, as
/// a centred child with that bottom padding would be.
class _RenderStatusCenter extends RenderShiftedBox {
  _RenderStatusCenter(this._extension) : super(null);

  ValueGetter<double> _extension;
  set extension(ValueGetter<double> value) {
    _extension = value;
    markNeedsLayout();
  }

  /// Where the child's top sits in the free space: 0.5 is the middle.
  static const _freeSpaceAbove = 0.4;

  @override
  double computeMinIntrinsicHeight(double width) =>
      (child?.getMinIntrinsicHeight(width) ?? 0) + _extension();

  @override
  double computeMaxIntrinsicHeight(double width) =>
      (child?.getMaxIntrinsicHeight(width) ?? 0) + _extension();

  @override
  Size computeDryLayout(BoxConstraints constraints) => _sizeFor(
    constraints,
    child?.getDryLayout(constraints.loosen()) ?? Size.zero,
  );

  Size _sizeFor(BoxConstraints constraints, Size childSize) =>
      constraints.constrain(
        Size(
          constraints.hasBoundedWidth ? constraints.maxWidth : childSize.width,
          constraints.hasBoundedHeight
              ? constraints.maxHeight
              : childSize.height + _extension(),
        ),
      );

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.loosen(), parentUsesSize: true);
    size = _sizeFor(constraints, child.size);
    final extension = _extension();
    final top =
        (size.height + extension - child.size.height) * _freeSpaceAbove -
        extension;
    (child.parentData! as BoxParentData).offset = Offset(
      (size.width - child.size.width) / 2,
      top.clamp(0, math.max(0, size.height - child.size.height)),
    );
  }
}

/// The button of the empty, error and status states (H1): one tonal button
/// with a leading icon, the same for a retry, a refresh and any other
/// action they offer.
class StateActionButton extends StatelessWidget {
  const StateActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon = UiIcons.refresh,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) =>
      ParfaitButton.tonal(onPressed: onPressed, icon: icon, child: Text(label));
}

/// Retries a section's failed first load on its own, Shaft's
/// SectionLoader rule: twice, [delays] apart, before the failure stays on
/// screen for the user's retry. A rate limit waits at least as long as the
/// server asked. Only failures that can pass are retried: a 404 or a parse
/// error would fail the same way again.
///
/// Mount it where it outlives the section's loading/error swaps; [failed]
/// turning true is one failure.
class AutoRetry extends StatefulWidget {
  const AutoRetry({
    super.key,
    required this.failed,
    required this.error,
    required this.onRetry,
    required this.child,
  });

  /// Waits before each automatic retry: 1.5 s, then 3 s.
  static const delays = [Duration(milliseconds: 1500), Duration(seconds: 3)];

  final bool failed;
  final Object? error;
  final VoidCallback onRetry;
  final Widget child;

  @override
  State<AutoRetry> createState() => _AutoRetryState();
}

class _AutoRetryState extends State<AutoRetry> {
  var _attempts = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (widget.failed) _onFailure();
  }

  @override
  void didUpdateWidget(AutoRetry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.failed && !oldWidget.failed) _onFailure();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _onFailure() {
    final error = widget.error;
    if (_attempts >= AutoRetry.delays.length || !_transient(error)) return;
    var delay = AutoRetry.delays[_attempts++];
    if (error case ApiRateLimited(:final retryAfter?) when retryAfter > delay) {
      delay = retryAfter;
    }
    _timer?.cancel();
    _timer = Timer(delay, () {
      if (mounted && widget.failed) widget.onRetry();
    });
  }

  static bool _transient(Object? error) =>
      error != null &&
      switch (categorizeError(error)) {
        ErrorCategory.network ||
        ErrorCategory.timeout ||
        ErrorCategory.rateLimited ||
        ErrorCategory.server => true,
        _ => false,
      };

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Runs [onRetry] once each time the network comes back while [child] — an
/// error state — is on screen (HCI 9). Only failures a missing connection
/// explains retry: a 404 or a parse error would fail the same way again.
/// A retry that fails again just shows the error, until the next restore.
class RetryOnNetworkRestore extends ConsumerWidget {
  const RetryOnNetworkRestore({
    super.key,
    required this.error,
    required this.onRetry,
    required this.child,
  });

  /// The failure on screen; null when the caller does not know it.
  final Object? error;
  final VoidCallback onRetry;
  final Widget child;

  static bool _connectionFailure(Object? error) =>
      error == null ||
      categorizeError(error) == ErrorCategory.network ||
      categorizeError(error) == ErrorCategory.timeout;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(networkRestoreSignalProvider, (_, _) {
      if (_connectionFailure(error)) onRetry();
    });
    return child;
  }
}
