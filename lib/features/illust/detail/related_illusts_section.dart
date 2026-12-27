import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../../app/widgets/feed/feed_grid.dart';
import '../../../app/widgets/feed/feed_states.dart';
import '../../../core/entity/illust_store.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/feed/illust_card.dart';
import '../../../core/errors/error_category.dart';
import '../../../core/paging/paged_feed_controller.dart';
import '../../../core/illust/related_illust_controller.dart';
import '../../../l10n/context.dart';
import '../../../app/ui/ui.dart';
import 'on_demand_sliver.dart';
import 'widgets/detail_section_header.dart';

export '../../../core/illust/related_illust_controller.dart';
export '../../../core/illust/related_illust_repository.dart';

/// "関連作品" section slivers for the detail page, mirroring the official
/// Pixiv client: a two-column grid of related works (square cover + title +
/// author) below the caption/tags, paginated as the user scrolls. Each tile
/// pushes its own detail page.
///
/// The first page is requested on demand ([OnDemandSliver]): only once the
/// section is on screen on the page the user is looking at. A work whose
/// related list already exists renders it straight away.
const _gridMainAxisSpacing = ParfaitSpacing.sm;

/// The grid keeps the detail page's 16dp margin (LAYOUT-14), so its cards
/// line up with the text, the comments and the author's works above.
const _gridPadding = EdgeInsets.symmetric(horizontal: ParfaitSpacing.lg);

/// A row ending in a text button: its label, not its 8dp padding, ends on
/// the margin (LAYOUT-15).
const _actionRowPadding = EdgeInsetsDirectional.fromSTEB(
  ParfaitSpacing.lg,
  0,
  ParfaitSpacing.lg - ParfaitSpacing.sm,
  ParfaitSpacing.lg,
);

class RelatedIllustsSlivers extends ConsumerStatefulWidget {
  const RelatedIllustsSlivers({super.key, required this.illustId});

  final int illustId;

  @override
  ConsumerState<RelatedIllustsSlivers> createState() =>
      _RelatedIllustsSliversState();
}

class _RelatedIllustsSliversState extends ConsumerState<RelatedIllustsSlivers> {
  @override
  Widget build(BuildContext context) {
    final provider = relatedIllustControllerProvider(widget.illustId);
    return OnDemandSliver(
      id: 'related-${widget.illustId}',
      alreadyRequested: () => ref.read(provider.exists),
      // Same box as the loading spinner, so starting the request does not
      // shift anything.
      placeholder: _indicatorBox(null),
      sliver: _buildSection,
    );
  }

  static Widget _indicatorBox(Widget? indicator) => Padding(
    padding: const EdgeInsets.symmetric(vertical: ParfaitSpacing.xxl),
    child: Center(child: SizedBox(width: 22, height: 22, child: indicator)),
  );

  Widget _buildSection(BuildContext context) {
    final provider = relatedIllustControllerProvider(widget.illustId);
    final async = ref.watch(provider.select(FeedBodySnapshot.new)).async;
    final state = async.asData?.value;
    // A retry after a failed first page is loading too, with no ids yet.
    final loading = state == null
        ? !async.hasError
        : state.showInitialSpinner && state.ids.isEmpty;
    final failed = !loading && (state == null || state.showInitialError);
    return AutoRetry(
      failed: failed,
      error: state == null ? async.error : state.initialError,
      onRetry: () => ref.read(provider.notifier).retryInitial(),
      // The skeleton gives way in place, as in Shaft: a section fading in
      // around images that fade in on their own stacks two fades.
      child: loading
          ? const _RelatedSkeleton()
          : _buildLoaded(context, async, state),
    );
  }

  Widget _buildLoaded(
    BuildContext context,
    AsyncValue<PagedFeedState> async,
    PagedFeedState? state,
  ) {
    final illustId = widget.illustId;
    final controller = ref.read(
      relatedIllustControllerProvider(illustId).notifier,
    );
    if (state == null || state.showInitialError) {
      // A null state that is not loading means the provider itself failed.
      // Defensive: the controller normally folds errors into
      // state.initialError, but that failure must still show a visible
      // error instead of an endless skeleton.
      final error = state == null ? async.error : state.initialError;
      return SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DetailSectionHeader(title: context.l10n.relatedWorks),
            Padding(
              padding: _actionRowPadding,
              child: _relatedErrorRow(context, error, controller.refresh),
            ),
          ],
        ),
      );
    }
    final store = ref.watch(illustStoreProvider);
    final illusts = store.getAll(state.ids);
    if (illusts.isEmpty) {
      // No related works: the official client shows nothing at all. Works
      // the filters hid say so and load on only when tapped (FEED-22).
      return SliverToBoxAdapter(
        child: state.isAllHidden
            ? _RelatedAllHidden(
                provider: relatedIllustControllerProvider(illustId),
                onLoadMore: controller.retryLoadMore,
              )
            : const SizedBox.shrink(),
      );
    }
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: DetailSectionHeader(title: context.l10n.relatedWorks),
        ),
        IllustFeedGrid(
          padding: _gridPadding,
          mainAxisSpacing: _gridMainAxisSpacing,
          itemIds: [for (final e in illusts) e.id],
          itemCount: illusts.length,
          warmTexts: (context, index) =>
              IllustCard.warmTexts(context, illusts[index]),
          items: illusts,
          exactIllustExtent: true,
          itemDeps: illustId,
          itemBuilder: (context, index) => IllustCard(
            entity: illusts[index],
            // Same heroScope the detail page receives when a tile is
            // pushed: the flight lands on a card shaped exactly like the
            // artwork (adaptive ratio), so pop hands off without the
            // fixed-square crop flash.
            heroScope: 'related:$illustId:${illusts[index].id}',
          ),
        ),
        SliverToBoxAdapter(
          child: _LoadMoreFooter(
            provider: relatedIllustControllerProvider(illustId),
            onLoadMore: controller.loadMore,
          ),
        ),
      ],
    );
  }
}

typedef _LoadMoreSlice = ({FeedPhase? phase, Object? error});

_LoadMoreSlice _selectLoadMore(AsyncValue<PagedFeedState> async) {
  final f = async.value;
  return (phase: f?.loadMorePhase, error: f?.loadMoreError);
}

const _loadMoreSpinner = Padding(
  padding: EdgeInsets.symmetric(vertical: ParfaitSpacing.lg),
  child: Center(child: ParfaitSpinner(size: 20, strokeWidth: 2.5)),
);

/// The one failure row shape this section uses: a localized category
/// line, its raw text recorded by [FailureReport], with retry beside it.
/// A null error (defensive branch) still gets the localized headline.
Widget _relatedErrorRow(
  BuildContext context,
  Object? error,
  VoidCallback onRetry,
) {
  return RetryOnNetworkRestore(
    error: error,
    onRetry: onRetry,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: error == null
              ? Text(context.l10n.relatedLoadFailed)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(errorCategoryText(context, categorizeError(error))),
                    FailureReport(
                      action: context.l10n.relatedLoadFailed,
                      error: error,
                    ),
                  ],
                ),
        ),
        const SizedBox(width: ParfaitSpacing.md),
        ParfaitButton.quiet(
          onPressed: onRetry,
          child: Text(context.l10n.retry),
        ),
      ],
    ),
  );
}

/// Every related work loaded so far is blocked or muted and the server
/// has more ([PagedFeedState.isAllHidden]): the section's row shape with
/// a note and "continue loading", subscribing directly to load-more state.
class _RelatedAllHidden extends ConsumerWidget {
  const _RelatedAllHidden({required this.provider, required this.onLoadMore});

  final ProviderListenable<AsyncValue<PagedFeedState>> provider;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final slice = ref.watch(provider.select(_selectLoadMore));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DetailSectionHeader(title: l10n.relatedWorks),
        if (slice.phase == FeedPhase.loading)
          _loadMoreSpinner
        else
          Padding(
            padding: _actionRowPadding,
            child: slice.phase == FeedPhase.error
                ? _relatedErrorRow(context, slice.error, onLoadMore)
                : Row(
                    children: [
                      Expanded(child: Text(l10n.feedAllHidden)),
                      const SizedBox(width: ParfaitSpacing.md),
                      ParfaitButton.quiet(
                        onPressed: onLoadMore,
                        child: Text(l10n.feedContinueLoading),
                      ),
                    ],
                  ),
          ),
      ],
    );
  }
}

/// The first page loading: the real title over a calm loading indicator.
class _RelatedSkeleton extends StatelessWidget {
  const _RelatedSkeleton();

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DetailSectionHeader(title: context.l10n.relatedWorks),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: ParfaitSpacing.xxl),
          child: FeedLoading(label: context.l10n.contentLoading),
        ),
      ],
    ),
  );
}

class _LoadMoreFooter extends ConsumerWidget {
  const _LoadMoreFooter({required this.provider, required this.onLoadMore});

  final ProviderListenable<AsyncValue<PagedFeedState>> provider;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final slice = ref.watch(provider.select(_selectLoadMore));
    if (slice.phase == FeedPhase.loading) {
      return _loadMoreSpinner;
    }
    if (slice.phase == FeedPhase.error) {
      return RetryOnNetworkRestore(
        error: slice.error,
        onRetry: onLoadMore,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: ParfaitSpacing.sm),
          child: Center(
            child: ParfaitButton.quiet(
              onPressed: onLoadMore,
              child: Text(context.l10n.retry),
            ),
          ),
        ),
      );
    }
    return const SizedBox(height: ParfaitSpacing.sm);
  }
}
