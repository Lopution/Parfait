import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/haptics/app_haptics.dart';
import '../../app/icons/app_icons.dart';
import '../../app/layout/content_widths.dart';
import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/motion/removal.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_snack_bar.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/comment_composer.dart';
import '../../app/widgets/comment_text.dart';
import '../../app/widgets/confirm_dialog.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/load_more_listener.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../core/comments/comment_actions.dart';
import '../../core/comments/comment_feed_controller.dart';
import '../../core/comments/comment_models.dart';
import '../../core/comments/comment_store.dart';
import '../../core/entity/comment_entity.dart';
import '../../core/entity/illust_store.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/network/api_error.dart';
import '../../core/settings/keyboard_heights.dart';
import '../../l10n/context.dart';
import 'comment_item.dart';

class CommentsPage extends StatelessWidget {
  const CommentsPage({
    super.key,
    required this.workId,
    this.kind = CommentWorkKind.illust,
  });

  final int workId;
  final CommentWorkKind kind;

  @override
  Widget build(BuildContext context) =>
      _CommentThreadPage(workId: workId, kind: kind);
}

class CommentRepliesPage extends StatelessWidget {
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
  Widget build(BuildContext context) => _CommentThreadPage(
    workId: workId,
    kind: kind,
    rootCommentId: rootCommentId,
    rootComment: rootComment,
  );
}

class _CommentThreadPage extends ConsumerStatefulWidget {
  const _CommentThreadPage({
    required this.workId,
    required this.kind,
    this.rootCommentId,
    this.rootComment,
  });

  final int workId;
  final CommentWorkKind kind;
  final int? rootCommentId;
  final CommentEntity? rootComment;

  @override
  ConsumerState<_CommentThreadPage> createState() => _CommentThreadPageState();
}

class _CommentThreadPageState extends ConsumerState<_CommentThreadPage> {
  CommentEntity? _replyTarget;
  final _composerKey = GlobalKey<CommentComposerState>();
  final _removals = RemovalController();

  @override
  void dispose() {
    _removals.dispose();
    super.dispose();
  }

  bool get _isReplies => widget.rootCommentId != null;

  CommentFeedQuery get _query => switch (widget.rootCommentId) {
    final rootId? => CommentFeedQuery.replies(
      workId: widget.workId,
      kind: widget.kind,
      rootCommentId: rootId,
    ),
    null => CommentFeedQuery.root(workId: widget.workId, kind: widget.kind),
  };

  @override
  Widget build(BuildContext context) {
    final rootId = widget.rootCommentId;
    final root = rootId == null
        ? null
        : (ref.watch(
                commentStoreProvider.select((store) => store.get(rootId)),
              ) ??
              widget.rootComment);
    final replyTarget = _isReplies ? (_replyTarget ?? root) : _replyTarget;
    final mutationKey =
        'send:${widget.kind.name}:${widget.workId}:${replyTarget?.id ?? rootId ?? 'root'}';
    final sending = ref.watch(
      commentStoreProvider.select(
        (store) => store.mutations[mutationKey]?.pending == true,
      ),
    );
    final title = _isReplies
        ? context.l10n.commentReplies
        : context.l10n.commentTitle;
    if (_closed(ref, _query)) {
      return _ClosedCommentsPage(title: title);
    }
    return ParfaitScaffold(
      // Manual insets: the composer reserves the IME/panel extent in layout
      // instead of letting the Scaffold squeeze the whole body.
      resizeToAvoidBottomInset: false,
      appBar: AppTopBar(
        contentWidth: ContentWidths.management,
        title: Text(title),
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
                    onOpenReplies: _isReplies
                        ? null
                        : (comment) => openCommentReplies(context, comment),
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
                    _isReplies &&
                        (_replyTarget == null || _replyTarget?.id == rootId)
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

  /// Reply pill on a feed row: pin the target and raise the keyboard so
  /// typing lands in the composer without a second tap.
  void _replyTo(CommentEntity comment) {
    setState(() => _replyTarget = comment);
    _composerKey.currentState?.focusForReply();
  }

  Future<void> _send({String? text, int? stampId}) async {
    final reportError = deferCommentSendError(context);
    final target = _replyTarget;
    final rootId = widget.rootCommentId;
    try {
      await ref
          .read(commentActionsProvider)
          .send(
            CommentAddRequest(
              workId: widget.workId,
              kind: widget.kind,
              parentCommentId: target?.id ?? rootId,
              rootCommentId: rootId ?? target?.rootCommentId,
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

  void _deleteComment(CommentEntity comment) {
    unawaited(_confirmAndDelete(comment));
  }

  Future<void> _confirmAndDelete(CommentEntity comment) async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: context.l10n.commentDelete,
      content: context.l10n.commentDeleteConfirm,
      confirmLabel: context.l10n.commentDelete,
      destructive: true,
    );
    if (!mounted || !confirmed) return;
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
      color: ParfaitTheme.colorsOf(context).neutralHairline,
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
    final comments = ref
        .watch(
          commentStoreProvider.select(
            (store) => StoredEntities(store.entities, store.idsFor(query)),
          ),
        )
        .items;
    return async.when(
      loading: () => _withHeader(const FeedLoading()),
      error: (error, _) => _withHeader(
        FeedError(
          title: context.l10n.commentLoadFailed,
          error: error,
          retryLabel: context.l10n.retry,
          onRetry: () => ref.invalidate(commentFeedProvider(query)),
        ),
      ),
      data: (feed) {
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
              builder: (context, controller, physics) =>
                  DeferredCacheListView.builder(
                    controller: controller,
                    physics: physics,
                    itemCount: comments.length + 1 + (header == null ? 0 : 1),
                    itemBuilder: (context, index) {
                      final offset = header == null ? 0 : 1;
                      if (index < offset) return header!;
                      final itemIndex = index - offset;
                      if (itemIndex == comments.length) {
                        // Constant breathing room only: the composer's bottom
                        // extent already reserves IME/panel space in layout.
                        return SelectionContainer.disabled(
                          child: Padding(
                            padding: const EdgeInsets.only(
                              bottom: ParfaitSpacing.sm,
                            ),
                            child: FeedTail(
                              feed: feed,
                              onRetry: () => ref
                                  .read(commentFeedProvider(query).notifier)
                                  .retryLoadMore(),
                              retryLabel: context.l10n.commentLoadMoreFailed,
                            ),
                          ),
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
    final disabled = SelectionContainer.disabled(child: child);
    final header = this.header;
    if (header == null) return disabled;
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: Column(
          children: [
            header,
            SizedBox(height: constraints.maxHeight, child: disabled),
          ],
        ),
      ),
    );
  }
}
