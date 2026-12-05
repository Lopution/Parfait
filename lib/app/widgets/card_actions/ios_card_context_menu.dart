import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show Image, ImageFilter, PictureRecorder;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/entity/illust_entity.dart';
import '../../../core/mute/mute_predicate.dart';
import '../../../core/mute/mute_store.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/share/share_service.dart';
import '../../../l10n/context.dart';
import '../../icons/app_icons.dart';
import '../../icons/ui_icons.dart';
import '../../motion/motion_tokens.dart';
import '../../pixiv_image.dart';
import '../../theme/func_semantic_tokens.dart';
import '../../ui/containers/parfait_row.dart';
import '../../ui/primitives/parfait_divider.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/theme/surface_scope.dart';
import '../../ui/tokens/parfait_elevation.dart';
import '../../ui/tokens/parfait_shape.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../feed/feed_selection.dart';
import '../feed/illust_card_layout.dart';
import '../feed/muted_cover.dart';
import 'card_action.dart';
import 'illust_card_actions.dart';

/// Presents touch long-press card actions (both Android and iOS) as a
/// single-shot static-blur backdrop with a spring-lifted card preview and a
/// compact elevated action menu docked beside it (`0` live `BackdropFilter`s).
///
/// Captures the background once at `0.25×` DPR (`1/16` GPU pixels) via
/// [RenderRepaintBoundary.toImageSync], caches it behind a single
/// `ImageFiltered(blur: 4)` inside a [RepaintBoundary], and animates open/close
/// strictly with opacity + spring scale. Under reduced motion or when a live
/// layer cannot be snapshotted (e.g. PlatformView pages), falls back to a clean
/// opaque scrim.
Future<void> showParfaitCardContextMenu(
  BuildContext context,
  IllustEntity entity,
) {
  final rootNavigator = Navigator.of(context, rootNavigator: true);
  final fallbackNavigator = Navigator.of(context).context;
  final selection = FeedSelectionScope.maybeOf(context);
  final onSelect =
      selection != null && selection.enabled && !selection.hasSelection
      ? () => selection.toggle(entity.id)
      : null;
  final anchorRect = _globalRectOf(context);
  final reduceMotion = !MotionTokens.enabled(context);
  final backdropImage = _captureStaticBackdrop(
    context,
    rootNavigator: rootNavigator,
    reduceMotion: reduceMotion,
  );
  final (enterDuration, springCurve) = MotionTokens.springCurve(
    context,
    MotionSpring.spatialFast,
  );
  final exitDuration = MotionTokens.resolve(context, MotionTokens.stateFade);

  return rootNavigator.push(
    _ParfaitCardContextMenuRoute<void>(
      entity: entity,
      anchorRect: anchorRect,
      fallbackNavigator: fallbackNavigator,
      onSelect: onSelect,
      backdropImage: backdropImage,
      themes: InheritedTheme.capture(from: context, to: rootNavigator.context),
      enterDuration: enterDuration,
      exitDuration: exitDuration,
      springCurve: springCurve,
      reduceMotion: reduceMotion,
      barrierLabel: context.maybeL10n?.modalBarrierDismissLabel ?? 'Dismiss',
    ),
  );
}

/// Compatibility alias for callers referencing the previous iOS-only name.
Future<void> showIosCardContextMenu(
  BuildContext context,
  IllustEntity entity,
) => showParfaitCardContextMenu(context, entity);

ui.Image? _captureStaticBackdrop(
  BuildContext context, {
  required NavigatorState rootNavigator,
  required bool reduceMotion,
}) {
  if (reduceMotion) return null;
  try {
    RenderObject? current = rootNavigator.context.findRenderObject();
    RenderRepaintBoundary? boundary;
    while (current != null) {
      if (current is RenderRepaintBoundary) {
        boundary = current;
      }
      current = current.parent;
    }
    if (boundary == null || !boundary.attached || !boundary.hasSize) {
      return null;
    }
    final dpr = View.maybeOf(context)?.devicePixelRatio ?? 1.0;
    final captureRatio = (dpr * 0.25).clamp(0.15, 0.75);
    final raw = boundary.toImageSync(pixelRatio: captureRatio);
    // Pre-bake the blur once onto the 0.25x texture: Impeller has no
    // RasterCache, so wrapping RawImage in ImageFiltered(blur) would recompute
    // a full-screen Gaussian blur every frame at 120Hz during menu open/close.
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(
      raw,
      Offset.zero,
      Paint()
        ..filterQuality = FilterQuality.low
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: 4.0,
          sigmaY: 4.0,
          tileMode: TileMode.clamp,
        ),
    );
    final picture = recorder.endRecording();
    try {
      return picture.toImageSync(raw.width, raw.height);
    } finally {
      picture.dispose();
      raw.dispose();
    }
  } on Object {
    return null;
  }
}

Rect? _globalRectOf(BuildContext context) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize || !box.attached) return null;
  final origin = box.localToGlobal(Offset.zero);
  if (!origin.dx.isFinite || !origin.dy.isFinite) return null;
  return origin & box.size;
}

class _ParfaitCardContextMenuRoute<T> extends PopupRoute<T> {
  _ParfaitCardContextMenuRoute({
    required this.entity,
    required this.anchorRect,
    required this.fallbackNavigator,
    required this.onSelect,
    required ui.Image? backdropImage,
    required this.themes,
    required this.enterDuration,
    required this.exitDuration,
    required this.springCurve,
    required this.reduceMotion,
    required String barrierLabel,
  }) : _backdropImage = backdropImage,
       _barrierLabel = barrierLabel;

  final IllustEntity entity;
  final Rect? anchorRect;
  final BuildContext fallbackNavigator;
  final VoidCallback? onSelect;
  ui.Image? _backdropImage;
  final CapturedThemes themes;
  final Duration enterDuration;
  final Duration exitDuration;
  final Curve springCurve;
  final bool reduceMotion;
  final String _barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => _barrierLabel;

  @override
  Duration get transitionDuration => enterDuration;

  @override
  Duration get reverseTransitionDuration => exitDuration;

  @override
  void dispose() {
    _backdropImage?.dispose();
    _backdropImage = null;
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return themes.wrap(
      ParfaitCardContextMenu(
        entity: entity,
        anchorRect: anchorRect,
        fallbackNavigator: fallbackNavigator,
        onSelect: onSelect,
        backdropImage: _backdropImage,
        animation: animation,
        springCurve: springCurve,
        reduceMotion: reduceMotion,
      ),
    );
  }
}

/// Overlay body of the card long-press preview menu. Exposed for tests
/// verifying zero-`BackdropFilter` layer budgets.
class ParfaitCardContextMenu extends ConsumerWidget {
  const ParfaitCardContextMenu({
    super.key,
    required this.entity,
    required this.anchorRect,
    required this.fallbackNavigator,
    required this.onSelect,
    required this.backdropImage,
    required this.animation,
    required this.springCurve,
    required this.reduceMotion,
  });

  final IllustEntity entity;
  final Rect? anchorRect;
  final BuildContext fallbackNavigator;
  final VoidCallback? onSelect;
  final ui.Image? backdropImage;
  final Animation<double> animation;
  final Curve springCurve;
  final bool reduceMotion;

  static const double _maxMenuWidth = 288;
  static const double _minMenuWidth = 216;
  static const double _maxPreviewHeight = 240;
  static const double _minPreviewHeight = 120;
  static const double _estimatedRowHeight = 44;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = ref.watch(illustCardActionsProvider);
    final state = CardActionState.ofRef(ref);
    final providers = ProviderScope.containerOf(context);
    final l10n = context.l10n;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final isDark = theme.isDark;
    final mediaPadding = MediaQuery.paddingOf(context);
    final viewport = MediaQuery.sizeOf(context);

    final muted =
        ref.watch(
              effectiveMutesProvider.select((s) => muteHitFor(entity, s)),
            ) !=
            null &&
        !ref.watch(
          revealedMuteIdsProvider.select((ids) => ids.contains(entity.id)),
        );

    final safeLeft = mediaPadding.left + ParfaitSpacing.lg;
    final safeTop = mediaPadding.top + ParfaitSpacing.md;
    final safeRight = math.max(
      safeLeft + _minMenuWidth,
      viewport.width - mediaPadding.right - ParfaitSpacing.lg,
    );
    final safeBottom = math.max(
      safeTop + _minPreviewHeight,
      viewport.height - mediaPadding.bottom - ParfaitSpacing.md,
    );
    final safeWidth = safeRight - safeLeft;
    final safeHeight = safeBottom - safeTop;

    final previewWidth = (anchorRect?.width ?? 220.0)
        .clamp(math.min(180.0, safeWidth), math.min(280.0, safeWidth))
        .toDouble();
    final menuWidth = math
        .max(previewWidth, _minMenuWidth)
        .clamp(
          math.min(_minMenuWidth, safeWidth),
          math.min(_maxMenuWidth, safeWidth),
        )
        .toDouble();

    final decodeWidth = PixivImage.feedDecodeWidthOf(
      context,
      anchorRect?.width ?? previewWidth,
    );
    final preview = illustCardPreview(
      entity,
      quality: ref.watch(previewQualityProvider),
      cardPhysicalWidth: decodeWidth,
    );
    final aspect = (1.0 / preview.heightRatio).clamp(0.55, 1.8);
    final desiredMenuHeight =
        (actions.length + (onSelect != null ? 1 : 0)) * _estimatedRowHeight;
    final maxAllowedPreview = math.max(
      _minPreviewHeight,
      safeHeight -
          ParfaitSpacing.sm -
          math.min(desiredMenuHeight, safeHeight * 0.48),
    );
    final previewHeight = (previewWidth / aspect + 48.0)
        .clamp(
          _minPreviewHeight,
          math.min(_maxPreviewHeight, maxAllowedPreview),
        )
        .toDouble();
    final menuMaxHeight = math.max(
      88.0,
      safeHeight - previewHeight - ParfaitSpacing.sm,
    );
    final totalHeight =
        previewHeight +
        ParfaitSpacing.sm +
        math.min(desiredMenuHeight, menuMaxHeight);

    final desiredLeft =
        anchorRect?.left ?? (safeLeft + (safeWidth - previewWidth) / 2);
    final previewLeft = desiredLeft
        .clamp(safeLeft, math.max(safeLeft, safeRight - previewWidth))
        .toDouble();
    final menuLeft = desiredLeft
        .clamp(safeLeft, math.max(safeLeft, safeRight - menuWidth))
        .toDouble();

    final desiredTop =
        anchorRect?.top ?? (safeTop + (safeHeight - totalHeight) / 2);
    final blockTop = desiredTop
        .clamp(safeTop, math.max(safeTop, safeBottom - totalHeight))
        .toDouble();

    // Already pre-blurred at 0.25x capture time: painting a plain RawImage
    // pays 0 per-frame GPU blur passes on Impeller during the 120Hz animation.
    final staticBlurredBackdrop = (!reduceMotion && backdropImage != null)
        ? RawImage(
            image: backdropImage,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.low,
          )
        : null;

    final menuCard = SurfaceScope(
      elevated: true,
      child: Builder(
        builder: (elevatedContext) {
          final menuSurface = SurfaceScope.resolveSurface(
            elevatedContext,
            level: SurfaceLevel.floating,
          );
          return Semantics(
            container: true,
            explicitChildNodes: true,
            label: entity.title,
            child: DecoratedBox(
              key: const Key('ios-card-context-menu'),
              decoration: BoxDecoration(
                borderRadius: ParfaitShape.card,
                boxShadow: isDark
                    ? ParfaitElevation.floatingDark
                    : ParfaitElevation.floatingLight,
              ),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: menuSurface,
                  shape: ParfaitShape.superellipse(ParfaitShape.card),
                ),
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: ShapeDecoration(
                    shape: ParfaitShape.superellipse(
                      ParfaitShape.card,
                      side: BorderSide(color: colors.specularBorder),
                    ),
                  ),
                  child: ClipRSuperellipse(
                    borderRadius: ParfaitShape.card,
                    child: SingleChildScrollView(
                      primary: false,
                      physics: const ClampingScrollPhysics(),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (onSelect != null) ...[
                            _ContextActionRow(
                              icon: UiIcons.checklist,
                              label: l10n.cardActionSelect,
                              onTap: () {
                                Navigator.of(context).pop();
                                onSelect!();
                              },
                            ),
                            if (actions.isNotEmpty)
                              ParfaitDivider(
                                thickness: 0.5,
                                color: colors.divider,
                              ),
                          ],
                          for (var i = 0; i < actions.length; i++) ...[
                            if (i > 0)
                              ParfaitDivider(
                                thickness: 0.5,
                                color: colors.divider,
                              ),
                            _ContextActionRow(
                              icon: actions[i].iconFor(state, entity),
                              label: actions[i].labelFor(state, entity, l10n),
                              onTap: () {
                                final action = actions[i];
                                final targetContext = fallbackNavigator.mounted
                                    ? fallbackNavigator
                                    : context;
                                final origin =
                                    anchorRect ?? shareOriginOf(context);
                                Navigator.of(context).pop();
                                if (action is ShareIllustAction) {
                                  unawaited(
                                    action.run(
                                      targetContext,
                                      providers,
                                      entity,
                                      sharePositionOrigin: origin,
                                    ),
                                  );
                                  return;
                                }
                                unawaited(
                                  action.run(targetContext, providers, entity),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );

    final previewCard = _PreviewCard(
      entity: entity,
      preview: preview,
      decodeWidth: decodeWidth,
      muted: muted,
      width: previewWidth,
    );

    final scrimTint = Color.alphaBlend(
      colors.surfaces.pageGallery.withValues(alpha: isDark ? 0.52 : 0.40),
      const Color(0xFF000000).withValues(alpha: 0.28),
    );

    final opacityAnim = reduceMotion ? kAlwaysCompleteAnimation : animation;
    final previewScaleAnim = reduceMotion
        ? kAlwaysCompleteAnimation
        : animation.drive(
            Tween<double>(
              begin: 0.95,
              end: 1.03,
            ).chain(CurveTween(curve: springCurve)),
          );
    final menuScaleAnim = reduceMotion
        ? kAlwaysCompleteAnimation
        : animation.drive(
            Tween<double>(
              begin: 0.88,
              end: 1.0,
            ).chain(CurveTween(curve: Curves.easeOutCubic)),
          );

    final scrim = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).pop(),
      child: Semantics(
        button: true,
        label: context.maybeL10n?.modalBarrierDismissLabel ?? 'Dismiss',
        child: Stack(
          key: const Key('ios-card-context-backdrop'),
          fit: StackFit.expand,
          children: [
            if (staticBlurredBackdrop != null)
              FadeTransition(
                opacity: opacityAnim,
                child: staticBlurredBackdrop,
              ),
            FadeTransition(
              opacity: opacityAnim,
              child: ColoredBox(
                color: scrimTint,
                child: const SizedBox.expand(),
              ),
            ),
          ],
        ),
      ),
    );

    return Stack(
      children: [
        Positioned.fill(child: scrim),
        Positioned(
          left: previewLeft,
          top: blockTop,
          width: previewWidth,
          height: previewHeight,
          child: ScaleTransition(
            scale: previewScaleAnim,
            alignment: Alignment.center,
            child: FadeTransition(opacity: opacityAnim, child: previewCard),
          ),
        ),
        Positioned(
          left: menuLeft,
          top: blockTop + previewHeight + ParfaitSpacing.sm,
          width: menuWidth,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: menuMaxHeight),
            child: ScaleTransition(
              scale: menuScaleAnim,
              alignment: Alignment.topLeft,
              child: FadeTransition(opacity: opacityAnim, child: menuCard),
            ),
          ),
        ),
      ],
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({
    required this.entity,
    required this.preview,
    required this.decodeWidth,
    required this.muted,
    required this.width,
  });

  final IllustEntity entity;
  final IllustCardPreview preview;
  final int decodeWidth;
  final bool muted;
  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final tokens = FuncSemanticTokens.of(context);
    final url = preview.url;
    final tier = preview.tier;
    return DecoratedBox(
      key: const Key('ios-card-context-preview'),
      decoration: ShapeDecoration(
        color: colors.surfaces.floating,
        shape: ParfaitShape.superellipse(ParfaitShape.card),
        shadows: theme.isDark
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.groupLight,
      ),
      child: ClipRSuperellipse(
        borderRadius: ParfaitShape.card,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: muted || url.isEmpty
                  ? ColoredBox(
                      color: colors.surfaces.inset,
                      child: Center(
                        child: Icon(
                          muted ? AppIcons.eyeOff : AppIcons.illust,
                          color: colors.textSecondary,
                        ),
                      ),
                    )
                  : PixivImage.feed(
                      url,
                      layoutWidth: width,
                      decodeWidth: decodeWidth,
                      fit: BoxFit.cover,
                      alignment: preview.crop == IllustCardCrop.top
                          ? Alignment.topCenter
                          : Alignment.center,
                      tierKey: tier == null ? null : entity.imageTierKeyAt(0),
                      tier: tier,
                      tierUpgrade: false,
                    ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.md,
                vertical: ParfaitSpacing.sm,
              ),
              child: MergeSemantics(
                child: Semantics(
                  header: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        entity.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.title,
                      ),
                      Text(
                        entity.user.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.caption,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContextActionRow extends StatelessWidget {
  const _ContextActionRow({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: ParfaitRow(
        dense: true,
        title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: Icon(icon, size: 18, color: colors.textPrimary),
        onTap: onTap,
      ),
    );
  }
}
