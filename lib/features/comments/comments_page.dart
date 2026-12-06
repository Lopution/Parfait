import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/widgets/danger_filled_button.dart';
import '../../app/haptics/app_haptics.dart';
import '../../app/motion/app_overlays.dart';
import '../../app/motion/removal.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/widgets/app_dialog.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../core/comments/comment_actions.dart';
import '../../core/comments/comment_feed_controller.dart';
import '../../core/comments/comment_models.dart';
import '../../core/comments/comment_store.dart';
import '../../core/settings/keyboard_heights.dart';
import '../../core/entity/comment_entity.dart';
import '../../core/entity/illust_store.dart';
import '../../core/network/api_error.dart';
import '../../app/widgets/comment_composer.dart';
import 'comment_item.dart';
import '../../app/widgets/comment_text.dart';
import '../../app/widgets/app_snack_bar.dart';
import '../../l10n/context.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/layout/content_widths.dart';
import '../../app/widgets/feed/load_more_listener.dart';
import '../../app/icons/app_icons.dart';

class CommentsPage extends ConsumerStatefulWidget {
  const CommentsPage({
    super.key,
    required this.workId,
    this.kind = CommentWorkKind.illust,
  });

  final int workId;
  final CommentWorkKind kind;

  @override
  ConsumerState<CommentsPage> createState() => _CommentsPageState();
}

class _CommentsPageState extends ConsumerState<CommentsPage> {
  CommentEntity? _replyTarget;
  final _composerKey = GlobalKey<CommentComposerState>();
  final _removals = RemovalController();

  @override
  void dispose() {
    _removals.dispose();
    super.dispose();
  }

  CommentFeedQuery get _query =>
      CommentFeedQuery.root(workId: widget.workId, kind: widget.kind);

  @override
  Widget build(BuildContext context) {
    final mutationKey =
        'send:${widget.kind.name}:${widget.workId}:${_replyTarget?.id ?? 'root'}';
    final sending = ref.watch(
      commentStoreProvider.select(
        (store) => store.mutations[mutationKey]?.pending == true,
      ),
    );
    if (_closed(ref, _query)) {
      return _ClosedCommentsPage(title: context.l10n.commentTitle);
    }
    return ParfaitScaffold(
      // Manual insets: the composer reserves the IME/panel extent in layout
      // instead of letting the Scaffold squeeze the whole body.
      resizeToAvoidBottomInset: false,
      appBar: AppTopBar(
        contentWidth: ContentWidths.management,
        title: Text(context.l10n.commentTitle),
      ),
      body: ContentWidthCap(
        maxWidth: ContentWidths.management,
        child: Column(
          children: [
            Expanded(
              child: ParfaitSelectionArea(
                child: RemovalScope(
                  controller: _removals,
                  child: _CommentFeedView(
                    query: _query,
                    onReply: _replyTo,
                    onOpenReplies: (comment) =>
                        openCommentReplies(context, comment),
                    onDelete: _deleteComment,
                  ),
                ),
              ),
            ),
            _BoundedComposerSlot(
              child: CommentComposer(
                key: _composerKey,
                replyTo: _replyTarget == null
                    ? null
                    : commentAuthorDisplayName(context, _replyTarget!.user),
                onCancelReply: () => setState(() => _replyTarget = null),
                sending: sending,
                onSend: (text) => _send(text: text, target: _replyTarget),
                onStampSend: (stampId) =>
                    _send(stampId: stampId, target: _replyTarget),
                keyboardHeights: ref.watch(keyboardHeightsProvider.notifier),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _send({
    String? text,
    int? stampId,
    required CommentEntity? target,
  }) async {
    final reportError = deferCommentSendError(context);
    try {
      await ref
          .read(commentActionsProvider)
          .send(
            CommentAddRequest(
              workId: widget.workId,
              kind: widget.kind,
              parentCommentId: target?.id,
              rootCommentId: target?.rootCommentId,
              text: text,
              stampId: stampId,
            ),
          );
    } on Object catch (error) {
      reportError(error);
      rethrow;
    }
    // A successful send drops the reply target — but only when the user has
    // not re-targeted while the request was in flight.
    if (mounted &&
        (identical(_replyTarget, target) || _replyTarget?.id == target?.id)) {
      setState(() => _replyTarget = null);
    }
    // One completion pulse for the accepted send — text and stamp share
    // this point, so both get the same success level from the W4 wrapper.
    AppHaptics.success();
  }

  /// Reply pill on a feed row: pin the target and raise the keyboard so
  /// typing lands in the composer without a second tap.
  void _replyTo(CommentEntity comment) {
    setState(() => _replyTarget = comment);
    _composerKey.currentState?.focusForReply();
  }

  void _deleteComment(CommentEntity comment) {
    unawaited(_confirmAndDelete(comment));
  }

  Future<void> _confirmAndDelete(CommentEntity comment) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppAlertDialog(
        title: Text(context.l10n.commentDelete),
        content: Text(context.l10n.commentDeleteConfirm),
        actions: [
          ParfaitButton.quiet(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          DangerFilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.confirm),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final actions = ref.read(commentActionsProvider);
    // The row leaves first; a failed delete brings it back.
    await _removals.playExit([comment.id]);
    try {
      await actions.delete(comment);
    } on Object {
      _removals.restore([comment.id]);
      if (!mounted) return;
      showAppSnackBar(context, context.l10n.commentDeleteFailed);
    }
  }
}

class CommentRepliesPage extends ConsumerStatefulWidget {
  const CommentRepliesPage({
    super.key,
    required this.workId,
    required this.rootCommentId,
    this.kind = CommentWorkKind.illust,
    this.rootComment,
  });

  final int workId;
  final CommentWorkKind kind;
  final int rootCommentId;
  final CommentEntity? rootComment;

  @override
  ConsumerState<CommentRepliesPage> createState() => _CommentRepliesPageState();
}

class _CommentRepliesPageState extends ConsumerState<CommentRepliesPage> {
  CommentEntity? _replyTarget;
  final _composerKey = GlobalKey<CommentComposerState>();
  final _removals = RemovalController();

  @override
  void dispose() {
    _removals.dispose();
    super.dispose();
  }

  CommentFeedQuery get _query => CommentFeedQuery.replies(
    workId: widget.workId,
    kind: widget.kind,
    rootCommentId: widget.rootCommentId,
  );

  @override
  Widget build(BuildContext context) {
    final root =
        ref.watch(
          commentStoreProvider.select(
            (store) => store.get(widget.rootCommentId),
          ),
        ) ??
        widget.rootComment;
    final replyTarget = _replyTarget ?? root;
    final mutationKey =
        'send:${widget.kind.name}:${widget.workId}:${replyTarget?.id ?? widget.rootCommentId}';
    final sending = ref.watch(
      commentStoreProvider.select(
        (store) => store.mutations[mutationKey]?.pending == true,
      ),
    );
    if (_closed(ref, _query)) {
      return _ClosedCommentsPage(title: context.l10n.commentReplies);
    }
    return ParfaitScaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppTopBar(
        contentWidth: ContentWidths.management,
        title: Text(context.l10n.commentReplies),
      ),
      body: ContentWidthCap(
        maxWidth: ContentWidths.management,
        child: Column(
          children: [
            Expanded(
              child: ParfaitSelectionArea(
                child: RemovalScope(
                  controller: _removals,
                  child: _CommentFeedView(
                    query: _query,
                    // The root comment rides the list's first slot: it scrolls
                    // away like every other row, and the composer reply bar
                    // keeps the reply context visible meanwhile. Its divider
                    // sets it apart from the replies; the top bar names them.
                    header: root == null
                        ? null
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              CommentItem(
                                comment: root,
                                onReply: () => _replyTo(root),
                                onDelete: () => _deleteComment(root),
                              ),
                              const ParfaitDivider(),
                            ],
                          ),
                    onReply: _replyTo,
                    onDelete: _deleteComment,
                  ),
                ),
              ),
            ),
            _BoundedComposerSlot(
              child: CommentComposer(
                key: _composerKey,
                replyTo: replyTarget == null
                    ? null
                    : commentAuthorDisplayName(context, replyTarget.user),
                onCancelReply:
                    _replyTarget == null ||
                        _replyTarget?.id == widget.rootCommentId
                    ? null
                    : () => setState(() => _replyTarget = null),
                sending: sending,
                onSend: (text) => _send(text: text),
                onStampSend: (stampId) => _send(stampId: stampId),
                keyboardHeights: ref.watch(keyboardHeightsProvider.notifier),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _replyTo(CommentEntity comment) {
    setState(() => _replyTarget = comment);
    _composerKey.currentState?.focusForReply();
  }

  Future<void> _send({String? text, int? stampId}) async {
    final reportError = deferCommentSendError(context);
    final target = _replyTarget;
    try {
      await ref
          .read(commentActionsProvider)
          .send(
            CommentAddRequest(
              workId: widget.workId,
              kind: widget.kind,
              parentCommentId: target?.id ?? widget.rootCommentId,
              rootCommentId: widget.rootCommentId,
              text: text,
              stampId: stampId,
            ),
          );
    } on Object catch (error) {
      reportError(error);
      rethrow;
    }
    if (mounted &&
        (identical(_replyTarget, target) || _replyTarget?.id == target?.id)) {
      setState(() => _replyTarget = null);
    }
    AppHaptics.success();
  }

  void _deleteComment(CommentEntity comment) {
    unawaited(_confirmAndDelete(comment));
  }

  Future<void> _confirmAndDelete(CommentEntity comment) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppAlertDialog(
        title: Text(context.l10n.commentDelete),
        content: Text(context.l10n.commentDeleteConfirm),
        actions: [
          ParfaitButton.quiet(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          DangerFilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.confirm),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final actions = ref.read(commentActionsProvider);
    // The row leaves first; a failed delete brings it back.
    await _removals.playExit([comment.id]);
    try {
      await actions.delete(comment);
      if (mounted && comment.id == widget.rootCommentId) {
        Navigator.of(context).pop();
      }
    } on Object {
      _removals.restore([comment.id]);
      if (!mounted) return;
      showAppSnackBar(context, context.l10n.commentDeleteFailed);
    }
  }
}

/// Whether the author turned comments off on [query]'s work. Known closed,
/// the page asks for no comments: the response would be pixiv's notice.
bool _closed(WidgetRef ref, CommentFeedQuery query) => commentsClosedFor(
  ref.watch(commentsClosedProvider),
  ref.read(illustStoreProvider),
  query,
);

/// Adds subtle side hairlines when a [ContentWidthCap]-constrained composer
/// floats narrower than the wide viewport, avoiding unframed shadow cutoffs.
class _BoundedComposerSlot extends StatelessWidget {
  const _BoundedComposerSlot({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.widthOf(context) <= ContentWidths.management) {
      return child;
    }
    final side = BorderSide(
      color: FuncSemanticTokens.of(context).neutralHairline,
    );
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: Border(left: side, right: side),
      ),
      child: child,
    );
  }
}

/// A comments page whose work's author turned comments off: the notice
/// alone, with no list, composer or reply.
class _ClosedCommentsPage extends StatelessWidget {
  const _ClosedCommentsPage({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) => ParfaitScaffold(
    appBar: AppTopBar(
      contentWidth: ContentWidths.management,
      title: Text(title),
    ),
    body: ContentWidthCap(
      maxWidth: ContentWidths.management,
      child: FeedEmpty(
        icon: AppIcons.commentOff,
        title: context.l10n.commentsClosed,
      ),
    ),
  );
}

class _CommentFeedView extends ConsumerWidget {
  const _CommentFeedView({
    required this.query,
    required this.onReply,
    required this.onDelete,
    this.onOpenReplies,
    this.header,
  });

  final CommentFeedQuery query;
  final ValueChanged<CommentEntity> onReply;
  final ValueChanged<CommentEntity> onDelete;
  final ValueChanged<CommentEntity>? onOpenReplies;

  /// Optional leading slot scrolled with the feed — the replies page passes
  /// the root comment plus the section title so a long root no longer pins
  /// the reply list to a sliver. Non-list states still render it statically
  /// above them, preserving the pre-merge visibility contract.
  final Widget? header;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(commentFeedProvider(query));
    final store = ref.watch(commentStoreProvider);
    return async.when(
      loading: () => _withHeader(const FeedLoading()),
      error: (error, _) => _withHeader(
        FeedError(
          title: context.l10n.commentLoadFailed,
          retryLabel: context.l10n.retry,
          onRetry: () => ref.invalidate(commentFeedProvider(query)),
        ),
      ),
      data: (feed) {
        final comments = store.getAll(store.idsFor(query));
        if (feed.showInitialError && comments.isEmpty) {
          return _withHeader(
            FeedError(
              title: context.l10n.commentLoadFailed,
              error: feed.initialError ?? const ApiParseError('unknown error'),
              retryLabel: context.l10n.retry,
              onRetry: () =>
                  ref.read(commentFeedProvider(query).notifier).retryInitial(),
            ),
          );
        }
        if (feed.showInitialSpinner && comments.isEmpty) {
          return _withHeader(const FeedLoading());
        }
        if (comments.isEmpty && feed.isEmptyAndReady) {
          return _withHeader(
            FeedEmpty(
              title: context.l10n.commentNoResults,
              retryLabel: context.l10n.refresh,
              onRefresh: () =>
                  ref.read(commentFeedProvider(query).notifier).refresh(),
              icon: AppIcons.comment,
            ),
          );
        }
        return PullToRefresh(
          onRefresh: () =>
              ref.read(commentFeedProvider(query).notifier).refresh(),
          child: LoadMoreListener(
            itemCount: comments.length,
            onLoadMore: () =>
                ref.read(commentFeedProvider(query).notifier).loadMore(),
            child: SmoothWheelScroll(
              basePhysics: const AlwaysScrollableScrollPhysics(),
              builder: (context, controller, physics) => ListView.builder(
                controller: controller,
                physics: physics,
                // Constant breathing room only: the composer's bottom extent
                // already reserves the IME/panel space in layout, so the
                // list tail never needs an extra inset pad.
                padding: const EdgeInsets.only(bottom: FuncSpacing.sm),
                itemCount: comments.length + 1 + (header == null ? 0 : 1),
                itemBuilder: (context, index) {
                  final offset = header == null ? 0 : 1;
                  if (index < offset) return header!;
                  final itemIndex = index - offset;
                  if (itemIndex == comments.length) {
                    return FeedTail(
                      feed: feed,
                      onRetry: () => ref
                          .read(commentFeedProvider(query).notifier)
                          .retryLoadMore(),
                      retryLabel: context.l10n.commentLoadMoreFailed,
                    );
                  }
                  final comment = comments[itemIndex];
                  return Removable(
                    key: ValueKey(comment.id),
                    id: comment.id,
                    child: CommentItem(
                      comment: comment,
                      onReply: () => onReply(comment),
                      onOpenReplies: onOpenReplies == null
                          ? null
                          : () => onOpenReplies!(comment),
                      onDelete: () => onDelete(comment),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  /// Non-list states keep the header leading them — same visibility the
  /// replies page had before the root joined the scrollable. The whole
  /// region scrolls so a root taller than the viewport cannot squeeze the
  /// state into an overflowing sliver.
  Widget _withHeader(Widget child) {
    final header = this.header;
    if (header == null) return child;
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: Column(
          children: [
            header,
            SizedBox(height: constraints.maxHeight, child: child),
          ],
        ),
      ),
    );
  }
}
