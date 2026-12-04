import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/ui/ui.dart';

import '../detail_page_activity.dart';
import '../../../../app/navigation/route_facade.dart';
import '../../../../app/pixiv_image.dart';
import '../../../../core/entity/illust_store.dart';
import '../../../../core/history/history_repository.dart';
import '../../../../core/series/illust_series_context_controller.dart';
import '../../../../core/series/series_models.dart';
import '../../../../core/series/series_recent_open_store.dart';
import '../../../../core/series/series_store.dart';
import '../../../../l10n/context.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../app/theme/func_semantic_tokens.dart';
import '../../../../app/widgets/edge_icon_buttons.dart';
import '../../../../app/icons/ui_icons.dart';

/// Detail-page sliver between the image pages and [InfoBlock]: the series
/// card when this work belongs to a series (prev/next navigation included).
/// Non-series works and fetch errors render nothing — the context probe is
/// best-effort and must never block or break the detail page.
class IllustSeriesSection extends ConsumerWidget {
  const IllustSeriesSection({
    super.key,
    required this.illustId,
    this.outsideSeries = false,
  });

  final int illustId;

  /// The work's payload says it is in no series
  /// (`IllustEntity.outsideSeries`): no request, nothing to draw.
  final bool outsideSeries;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (outsideSeries) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final contextData = ref.watch(illustSeriesContextProvider(illustId)).value;
    if (contextData == null) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final detail = ref.watch(illustSeriesStoreProvider)[contextData.seriesId];
    if (detail == null) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    // Opening a series work on the detail page records it as the session's
    // most-recently-opened entry for the series page's 「继续第 n 话」.
    // Gated on DetailPageActivity so prebuilt pager neighbours never overwrite
    // the active episode before the user actually navigates to them.
    final active = DetailPageActivity.of(context);
    final accountId = ref.watch(historyAccountIdProvider);
    if (active && accountId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted || !DetailPageActivity.of(context)) return;
        ref
            .read(seriesRecentOpenStoreProvider.notifier)
            .record(
              accountId: accountId,
              seriesId: contextData.seriesId,
              illustId: illustId,
              contentOrder: contextData.contentOrder,
            );
      });
    }
    return SliverToBoxAdapter(
      child: _SeriesCardView(detail: detail, context: contextData),
    );
  }
}

class _SeriesCardView extends ConsumerWidget {
  const _SeriesCardView({required this.detail, required this.context});

  final IllustSeriesEntity detail;
  final IllustSeriesContext context;

  /// "Part n of m" once the series says how many parts it has, "Part n"
  /// before, "Series" for a work whose place in it is unknown.
  String _episode(AppLocalizations l10n) {
    final order = context.contentOrder;
    final total = detail.workCount;
    if (order == null) return l10n.seriesTitle;
    if (total == null) return l10n.seriesEpisode(order);
    return l10n.seriesEpisodeOf(order, total);
  }

  @override
  Widget build(BuildContext buildContext, WidgetRef ref) {
    final parfait = ParfaitTheme.of(buildContext);
    final cover = detail.coverUrl;
    void openNeighbour(int? illustId) {
      if (illustId == null) return;
      unawaited(
        openIllust(
          buildContext,
          illustId,
          initialEntity: ref.read(illustStoreProvider).get(illustId),
        ),
      );
    }

    final colors = parfait.colors;
    final tokens = FuncSemanticTokens.of(buildContext);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: FuncSpacing.lg,
        vertical: FuncSpacing.sm,
      ),
      child: ParfaitSurface(
        color: parfait.isDark ? colors.surfaces.inset : colors.surfaces.group,
        borderRadius: FuncShape.panel,
        borderSide: BorderSide(color: tokens.neutralHairline),
        clipContent: true,
        child: ParfaitTappable(
          borderRadius: FuncShape.panel,
          onTap: () => openIllustSeries(buildContext, detail.id),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              FuncSpacing.md,
              FuncSpacing.md,
              FuncSpacing.md - EdgeIconButtons.glyphInset,
              FuncSpacing.md,
            ),
            child: Row(
              children: [
                if (cover != null)
                  ClipRSuperellipse(
                    borderRadius: FuncShape.cover,
                    child: PixivImage(
                      url: cover,
                      width: 56,
                      height: 56,
                      memCacheWidth: PixivImage.decodeWidthOf(buildContext, 56),
                    ),
                  ),
                if (cover != null) const SizedBox(width: FuncSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        detail.title,
                        style: parfait.typography.titleSmall.copyWith(
                          color: colors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: FuncSpacing.xxs),
                      Text(
                        _episode(buildContext.l10n),
                        style: parfait.typography.bodySmall.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                ParfaitButton.iconCircle(
                  tooltip: buildContext.l10n.seriesPrevious,
                  onPressed: context.prevIllustId == null
                      ? null
                      : () => openNeighbour(context.prevIllustId),
                  icon: UiIcons.chevronLeft,
                ),
                ParfaitButton.iconCircle(
                  tooltip: buildContext.l10n.seriesNext,
                  onPressed: context.nextIllustId == null
                      ? null
                      : () => openNeighbour(context.nextIllustId),
                  icon: UiIcons.chevronRight,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
