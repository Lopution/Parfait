import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

import '../../../app/clipboard.dart';
import '../../../app/format/app_format.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/motion/motion_tokens.dart';
import '../../../app/navigation/viewer_session.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/artwork_controls.dart';
import '../../../app/widgets/bookmark_switch_button.dart';
import '../../../app/widgets/display_actions.dart';
import '../../../core/bookmark/bookmark_models.dart';
import '../../../core/bookmark/bookmark_store.dart';
import '../../../core/entity/illust_entity.dart';
import '../../../core/illust/illust_download_controller.dart';
import '../../../core/platform/image_clipboard.dart';
import '../../../l10n/context.dart';

/// Builds the context-menu action list for [ImageViewerPage], keeping
/// bookmarking, saving, copying, sharing, zoom, and navigation together.
List<DisplayAction> buildImageViewerContextActions(
  BuildContext context, {
  required IllustEntity? entity,
  required int activePage,
  required int pageCount,
  required IllustPageSaveState? saveState,
  required bool zoomed,
  required VoidCallback onSavePage,
  required VoidCallback onDownloadAll,
  required VoidCallback onShare,
  required VoidCallback onToggleZoom,
  required VoidCallback onBack,
}) {
  final l10n = context.l10n;
  final bookmarkKey = entity == null
      ? null
      : BookmarkKey(BookmarkEntityType.illust, entity.id);
  final bookmarkEntry = bookmarkKey == null
      ? null
      : ProviderScope.containerOf(
          context,
          listen: false,
        ).read(bookmarkStoreProvider)[bookmarkKey];
  final bookmarked = bookmarkEntry?.shown ?? false;

  return [
    if (entity != null && bookmarkKey != null) ...[
      DisplayAction(
        icon: bookmarked ? AppIcons.heartFilled : AppIcons.heart,
        label: bookmarked ? l10n.bookmarkRemove : l10n.bookmarkIllust,
        onSelected: () => unawaited(toggleBookmark(context, bookmarkKey)),
      ),
      DisplayAction(
        icon: AppIcons.edit,
        label: l10n.bookmarkEditTitle,
        enabled: !(bookmarkEntry?.isUnsettled ?? false),
        onSelected: () => unawaited(
          showBookmarkEditSheet(context, bookmarkKey, title: entity.title),
        ),
      ),
      DisplayAction(
        icon: AppIcons.save,
        label: l10n.viewerSavePage,
        enabled:
            saveState != IllustPageSaveState.downloading &&
            saveState != IllustPageSaveState.exist,
        onSelected: onSavePage,
      ),
      if (pageCount > 1)
        DisplayAction(
          icon: AppIcons.downloading,
          label: l10n.downloadAll,
          onSelected: onDownloadAll,
        ),
      if (isDesktopImageClipboardSupported)
        DisplayAction(
          icon: AppIcons.copy,
          label: l10n.copyOriginalImage,
          onSelected: () => unawaited(
            copyIllustOriginalImageToClipboard(
              context,
              ProviderScope.containerOf(context),
              entity,
              pageIndex: activePage,
            ),
          ),
        ),
      DisplayAction(
        icon: AppIcons.share,
        label: l10n.share,
        onSelected: onShare,
      ),
      DisplayAction(
        icon: AppIcons.link,
        label: l10n.copyLink,
        onSelected: () => unawaited(
          copyToClipboard(
            context,
            'https://www.pixiv.net/artworks/${entity.id}',
            message: l10n.linkCopied,
          ),
        ),
      ),
    ],
    DisplayAction(
      icon: zoomed ? AppIcons.fitScreen : AppIcons.zoomIn,
      label: zoomed ? l10n.viewerFitScreen : l10n.viewerZoomIn,
      onSelected: onToggleZoom,
    ),
    DisplayAction(
      icon: UiIcons.arrowBack,
      label: l10n.backButtonTooltip,
      onSelected: onBack,
    ),
  ];
}

/// Action tiles at the bottom of the viewer wide info panel: bookmark toggle
/// (with long-press / edit button), download all, and open detail.
class ViewerInfoPanelActions extends ConsumerWidget {
  const ViewerInfoPanelActions({
    super.key,
    required this.entity,
    required this.onSaveAll,
    required this.onOpenDetail,
  });

  final IllustEntity entity;
  final VoidCallback onSaveAll;
  final VoidCallback onOpenDetail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final key = BookmarkKey(BookmarkEntityType.illust, entity.id);
    final entry = ref.watch(bookmarkStoreProvider.select((s) => s[key]));
    final bookmarked = entry?.shown ?? false;
    final unsettled = entry?.isUnsettled ?? false;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ParfaitRow(
          leading: Icon(bookmarked ? AppIcons.heartFilled : AppIcons.heart),
          title: Text(bookmarked ? l10n.bookmarkRemove : l10n.bookmarkIllust),
          trailing: ParfaitButton.iconCircle(
            tooltip: l10n.bookmarkEditTitle,
            onPressed: unsettled
                ? null
                : () => unawaited(
                    showBookmarkEditSheet(context, key, title: entity.title),
                  ),
            icon: AppIcons.edit,
          ),
          onTap: () => unawaited(toggleBookmark(context, key)),
        ),
        ParfaitRow(
          leading: const Icon(AppIcons.download),
          title: Text(l10n.downloadAll),
          onTap: onSaveAll,
        ),
        ParfaitRow(
          leading: const Icon(AppIcons.externalLink),
          title: Text(l10n.viewerOpenDetail),
          onTap: onOpenDetail,
        ),
      ],
    );
  }
}

/// Fitted image rectangle for [BoxFit.contain] inside [viewport].
Rect fittedViewerImageRect(Size viewport, double? aspectRatio) {
  if (viewport.isEmpty ||
      aspectRatio == null ||
      !aspectRatio.isFinite ||
      aspectRatio <= 0) {
    return Offset.zero & viewport;
  }
  final viewRatio = viewport.width / viewport.height;
  if (aspectRatio > viewRatio) {
    final h = viewport.width / aspectRatio;
    return Rect.fromLTWH(0, (viewport.height - h) / 2, viewport.width, h);
  }
  final w = viewport.height * aspectRatio;
  return Rect.fromLTWH((viewport.width - w) / 2, 0, w, viewport.height);
}

/// Clamps pan translations of [matrix] so letterbox bars cannot be panned into
/// the center when the page aspect ratio is known.
void clampViewerZoomTranslation(
  Matrix4 matrix,
  Size viewport,
  double? aspectRatio,
) {
  final scale = matrix.getMaxScaleOnAxis();
  final fitted = fittedViewerImageRect(viewport, aspectRatio);
  final tx = _clampZoomAxis(
    matrix.entry(0, 3),
    fitted.left,
    fitted.right,
    fitted.width,
    viewport.width,
    scale,
  );
  final ty = _clampZoomAxis(
    matrix.entry(1, 3),
    fitted.top,
    fitted.bottom,
    fitted.height,
    viewport.height,
    scale,
  );
  matrix
    ..setEntry(0, 3, tx)
    ..setEntry(1, 3, ty);
}

double _clampZoomAxis(
  double current,
  double minEdge,
  double maxEdge,
  double extent,
  double viewport,
  double scale,
) {
  final scaled = extent * scale;
  return scaled <= viewport
      ? (viewport - scaled) / 2 - minEdge * scale
      : current.clamp(viewport - maxEdge * scale, -minEdge * scale);
}

/// Whether a vertical drag [dy] on a zoomed page starts at the matching image
/// edge and can hand off to pull-to-dismiss.
bool canStartZoomedViewerDismiss({
  required Matrix4 matrix,
  required Size viewport,
  required double? aspectRatio,
  required double dy,
  double edgeTolerance = 1.5,
}) {
  final scale = matrix.getMaxScaleOnAxis();
  final fitted = fittedViewerImageRect(viewport, aspectRatio);
  if (fitted.height * scale <= viewport.height + edgeTolerance) return true;
  final ty = matrix.entry(1, 3);
  if (dy > 0) return fitted.top * scale + ty >= -edgeTolerance;
  if (dy < 0) {
    return fitted.bottom * scale + ty <= viewport.height + edgeTolerance;
  }
  return false;
}

/// Content for the narrow/tablet modal info sheet opened from [ImageViewerPage].
Widget buildImageViewerInfoSheet(
  BuildContext context, {
  required IllustEntity entity,
  required bool useWideTopInset,
  required VoidCallback onDownloadAll,
  required VoidCallback onOpenDetail,
}) {
  final l10n = context.l10n;
  final createDate = DateTime.tryParse(entity.createDate ?? '');
  final dateText = createDate == null
      ? null
      : AppFormat.date(context, createDate);
  return SafeArea(
    top: useWideTopInset,
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ParfaitRow(
            title: Text(entity.title),
            subtitle: Text(
              '${entity.user.name}'
              '${dateText == null ? '' : ' · $dateText'}'
              ' · #${entity.id} · '
              '${l10n.illustPagesTotal(entity.pageCount)}',
            ),
          ),
          const ParfaitDivider(),
          ParfaitRow(
            leading: const Icon(AppIcons.download),
            title: Text(l10n.downloadAll),
            onTap: onDownloadAll,
          ),
          ParfaitRow(
            leading: const Icon(AppIcons.externalLink),
            title: Text(l10n.viewerOpenDetail),
            onTap: onOpenDetail,
          ),
        ],
      ),
    ),
  );
}

/// Keeps preview until zoomed past its native/8 MP-capped width (`IMG-03`).
bool shouldPromoteViewerFullDecode(
  BuildContext context,
  IllustEntity? entity,
  int page,
  double scale,
  Size stageSize,
) {
  final w = entity?.pageWidthAt(page) ?? 0;
  if (entity == null || w <= 0) return true;
  final h = entity.pageHeightAt(page);
  final pw = viewerPreviewDecodeWidth(context, listen: false);
  final cap = h > 0 && w * h > 8000000 ? math.sqrt(8e6 * w / h).floor() : pw;
  final eff = math.min(pw, cap);
  if (w <= eff) return false;
  final mq = context.getInheritedWidgetOfExactType<MediaQuery>()?.data;
  final dpr = mq?.devicePixelRatio ?? View.maybeOf(context)?.devicePixelRatio;
  final fitted = fittedViewerImageRect(stageSize, h > 0 ? w / h : null);
  return fitted.width * (dpr ?? 1.0) * scale > eff;
}

/// Scopes DragToDismiss fade onto each chrome bar (no full-screen layer).
class ViewerHudOpacity extends InheritedWidget {
  const ViewerHudOpacity({
    super.key,
    required this.opacity,
    required super.child,
  });
  final double opacity;
  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ViewerHudOpacity>()?.opacity ??
      1.0;
  @override
  bool updateShouldNotify(ViewerHudOpacity old) => opacity != old.opacity;
}

enum ViewerChromeEdge { top, bottom }

Widget _viewerChromeVisibility(
  BuildContext context, {
  required bool visible,
  required Widget child,
}) => ExcludeFocus(
  excluding: !visible,
  child: ExcludeSemantics(
    excluding: !visible,
    child: IgnorePointer(
      ignoring: !visible,
      child: DirectAnimatedOpacity(
        opacity: visible ? 1 : 0,
        alwaysIncludeSemantics: true,
        duration: MotionTokens.resolve(context, MotionTokens.chrome),
        child: DirectOpacity(
          opacity: ViewerHudOpacity.of(context),
          alwaysIncludeSemantics: true,
          child: child,
        ),
      ),
    ),
  ),
);

/// One chrome bar (top or bottom). Hidden chrome stays mounted so the tree
/// never races semantics flushes mid-hide.
class ViewerChromeEdgeBar extends StatelessWidget {
  const ViewerChromeEdgeBar({
    super.key,
    required this.visible,
    required this.edge,
    required this.child,
  });

  final bool visible;
  final ViewerChromeEdge edge;
  final Widget child;

  @override
  Widget build(BuildContext context) => Positioned(
    top: edge == ViewerChromeEdge.top ? 0 : null,
    bottom: edge == ViewerChromeEdge.bottom ? 0 : null,
    left: 0,
    right: 0,
    child: _viewerChromeVisibility(
      context,
      visible: visible,
      child: ArtworkControls(
        glyph: ParfaitTheme.colorsOf(context).onImageControl,
        halo: const Color(0xFF000000),
        child: child,
      ),
    ),
  );
}

class ViewerPageNavButton extends StatelessWidget {
  const ViewerPageNavButton({
    super.key,
    required this.visible,
    required this.alignment,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final bool visible;
  final AlignmentGeometry alignment;
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final isStart = alignment == AlignmentDirectional.centerStart;
    return Positioned.directional(
      textDirection: Directionality.of(context),
      start: isStart ? ParfaitSpacing.md : null,
      end: isStart ? null : ParfaitSpacing.md,
      top: 0,
      bottom: 0,
      child: Center(
        child: _viewerChromeVisibility(
          context,
          visible: visible,
          child: ParfaitSurface(
            color: const Color(0x8A000000),
            borderRadius: ParfaitShape.pill,
            clipContent: true,
            child: ParfaitButton.iconCircle(
              foregroundColor: ParfaitTheme.colorsOf(context).onImageControl,
              tooltip: tooltip,
              onPressed: onPressed,
              icon: icon,
            ),
          ),
        ),
      ),
    );
  }
}
