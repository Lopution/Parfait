import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show Image, ImageFilter, PictureRecorder;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/entity/illust_entity.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/share/share_service.dart';
import '../../../l10n/context.dart';
import '../../haptics/app_haptics.dart';
import '../../icons/ui_icons.dart';
import '../../motion/motion_tokens.dart';
import '../../pixiv_image.dart';
import '../../ui/containers/parfait_row.dart';
import '../../ui/primitives/parfait_divider.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/theme/surface_scope.dart';
import '../../ui/tokens/parfait_elevation.dart';
import '../../ui/tokens/parfait_shape.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../feed/feed_selection.dart';
import '../feed/illust_card_layout.dart';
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
    // Blurred frosted backdrop needs far fewer pixels than sharp UI: cap at
    // 0.50x logical (~180x392 on 360x784) for cleaner frost while keeping
    // synchronous toImageSync calls cheap on 4x DPR phones.
    final captureRatio = (dpr * 0.10).clamp(0.15, 0.50);
    final raw = boundary.toImageSync(pixelRatio: captureRatio);
    // Pre-bake the blur once onto the downscaled texture: Impeller has no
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
          sigmaX: 3.2,
          sigmaY: 3.2,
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

    final muted = watchIllustCoverMuted(ref, entity);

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
    final destructiveIds = {for (final a in muteCardActions) a.id};
    final hasDestructive = actions.any((a) => destructiveIds.contains(a.id));
    final hasNormal =
        onSelect != null || actions.any((a) => !destructiveIds.contains(a.id));
    final desiredMenuHeight =
        (actions.length + (onSelect != null ? 1 : 0)) * _estimatedRowHeight +
        (hasNormal && hasDestructive ? 4.0 : 0.0);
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

    final opacityAnim = reduceMotion ? kAlwaysCompleteAnimation : animation;
    // Already pre-blurred at capture time: pass opacity directly to RawImage
    // so Impeller skips a full-screen 1440x3136 FadeTransition saveLayer.
    final staticBlurredBackdrop = (!reduceMotion && backdropImage != null)
        ? RawImage(
            image: backdropImage,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.low,
            opacity: opacityAnim,
          )
        : null;

    Future<void> popAndRun(VoidCallback run) async {
      final navigator = Navigator.of(context);
      final route = ModalRoute.of(context);
      if (route == null || !route.isCurrent) return;
      navigator.pop();
      if (!reduceMotion) {
        await route.completed;
      }
      if (!fallbackNavigator.mounted) return;
      run();
    }

    _Entry entryFor(CardAction action, {required bool destructive}) {
      final origin = anchorRect ?? shareOriginOf(context);
      return (
        id: action.id,
        icon: action.iconFor(state, entity),
        label: action.labelFor(state, entity, l10n),
        destructive: destructive,
        run: () => unawaited(
          action is ShareIllustAction
              ? action.run(
                  fallbackNavigator,
                  providers,
                  entity,
                  sharePositionOrigin: origin,
                )
              : action.run(fallbackNavigator, providers, entity),
        ),
      );
    }

    final normal = <_Entry>[
      if (onSelect case final select?)
        (
          id: 'select',
          icon: UiIcons.checklist,
          label: l10n.cardActionSelect,
          destructive: false,
          run: select,
        ),
      for (final a in actions)
        if (!destructiveIds.contains(a.id)) entryFor(a, destructive: false),
    ];
    final entries = <_Entry>[
      ...normal,
      for (final a in actions)
        if (destructiveIds.contains(a.id)) entryFor(a, destructive: true),
    ];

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
              decoration: ShapeDecoration(
                color: menuSurface,
                shape: ParfaitShape.superellipse(ParfaitShape.card),
                shadows: isDark
                    ? ParfaitElevation.floatingDark
                    : ParfaitElevation.floatingLight,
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
                  child: _ContextMenuList(
                    entries: entries,
                    splitIndex: normal.length,
                    onCommit: (run) => unawaited(popAndRun(run)),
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

    Animation<V> drive<V>(V begin, V end, Curve curve) => reduceMotion
        ? AlwaysStoppedAnimation<V>(end)
        : animation.drive(
            Tween<V>(begin: begin, end: end).chain(CurveTween(curve: curve)),
          );
    final anchorLift = anchorRect == null
        ? const Offset(0, 0.03)
        : Offset(
            (anchorRect!.left - previewLeft) / previewWidth,
            (anchorRect!.top - blockTop) / previewHeight,
          );
    final previewSlideAnim = drive(anchorLift, Offset.zero, springCurve);
    final menuSlideAnim = drive(
      const Offset(0, -0.04),
      Offset.zero,
      springCurve,
    );
    final cardScaleAnim = drive(0.94, 1.0, springCurve);
    final menuScaleAnim = drive(0.58, 1.0, springCurve);
    final menuFadeAnim = drive(0.0, 1.0, const Interval(0.0, 0.55));
    final menuOrigin = (previewLeft + previewWidth / 2 > viewport.width / 2)
        ? Alignment.topRight
        : Alignment.topLeft;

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
            ?staticBlurredBackdrop,
            AnimatedBuilder(
              animation: opacityAnim,
              builder: (context, _) => ColoredBox(
                color: scrimTint.withValues(
                  alpha: scrimTint.a * opacityAnim.value,
                ),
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
          child: SlideTransition(
            position: previewSlideAnim,
            child: ScaleTransition(scale: cardScaleAnim, child: previewCard),
          ),
        ),
        Positioned(
          left: menuLeft,
          top: blockTop + previewHeight + ParfaitSpacing.sm,
          width: menuWidth,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: menuMaxHeight),
            child: SlideTransition(
              position: menuSlideAnim,
              child: ScaleTransition(
                scale: menuScaleAnim,
                alignment: menuOrigin,
                child: FadeTransition(opacity: menuFadeAnim, child: menuCard),
              ),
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
                  ? buildCardActionMutedPlaceholder(context, muted: muted)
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
              child: CardActionEntityHeader(entity: entity),
            ),
          ],
        ),
      ),
    );
  }
}

typedef _Entry = ({
  String id,
  IconData icon,
  String label,
  bool destructive,
  VoidCallback run,
});

class _ContextMenuList extends StatefulWidget {
  const _ContextMenuList({
    required this.entries,
    required this.splitIndex,
    required this.onCommit,
  });

  final List<_Entry> entries;
  final int splitIndex;
  final ValueChanged<VoidCallback> onCommit;

  @override
  State<_ContextMenuList> createState() => _ContextMenuListState();
}

class _ContextMenuListState extends State<_ContextMenuList> {
  final _scrollController = ScrollController();
  final _rowKeys = <String, GlobalKey>{};
  int? _highlightedIndex;
  bool _closing = false;
  bool _scrolledDuringTouch = false;
  double _touchScrollDistance = 0.0;
  Offset? _touchDownPosition;

  bool get _isScrollable =>
      _scrollController.hasClients &&
      _scrollController.position.maxScrollExtent > 0.5;

  static bool _isTouch(PointerEvent e) =>
      e.kind == PointerDeviceKind.touch || e.kind == PointerDeviceKind.stylus;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _resetTouch() {
    _scrolledDuringTouch = false;
    _touchScrollDistance = 0.0;
    _touchDownPosition = null;
  }

  int? _hitRowAt(Offset globalPosition) {
    final entries = widget.entries;
    for (var i = 0; i < entries.length; i++) {
      final box = _rowKeys[entries[i].id]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final local = box.globalToLocal(globalPosition);
      if (Offset.zero <= local &&
          local.dx <= box.size.width &&
          local.dy <= box.size.height) {
        return i;
      }
    }
    return null;
  }

  void _setHighlight(int? next, {bool haptic = false}) {
    if (_highlightedIndex == next) return;
    if (haptic && next != null) AppHaptics.select();
    setState(() => _highlightedIndex = next);
  }

  void _commit(int index) {
    if (_closing || index < 0 || index >= widget.entries.length) return;
    _closing = true;
    widget.onCommit(widget.entries[index].run);
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final entries = widget.entries;
    final activeIds = {for (final e in entries) e.id};
    _rowKeys.removeWhere((id, _) => !activeIds.contains(id));

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        if (!_isTouch(e)) return;
        _resetTouch();
        _touchDownPosition = e.position;
        _setHighlight(_hitRowAt(e.position));
      },
      onPointerMove: (e) {
        if (_scrolledDuringTouch || !_isTouch(e)) return;
        if (_isScrollable &&
            _touchDownPosition != null &&
            (e.position - _touchDownPosition!).dy.abs() > 6.0) {
          _scrolledDuringTouch = true;
          _setHighlight(null);
          return;
        }
        _setHighlight(_hitRowAt(e.position), haptic: true);
      },
      onPointerUp: (e) {
        final scrolled = _scrolledDuringTouch;
        _resetTouch();
        if (!scrolled && _isTouch(e)) {
          final hit = _hitRowAt(e.position);
          hit != null ? _commit(hit) : _setHighlight(null);
        }
      },
      onPointerCancel: (_) {
        _resetTouch();
        _setHighlight(null);
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (_isScrollable) {
            final delta = notification is ScrollUpdateNotification
                ? (notification.scrollDelta ?? 0).abs()
                : notification is OverscrollNotification
                ? notification.overscroll.abs()
                : 0.0;
            if (delta > 0) {
              _touchScrollDistance += delta;
              if (_touchScrollDistance > 6.0) {
                _scrolledDuringTouch = true;
                _setHighlight(null);
              }
            }
          }
          return false;
        },
        child: SingleChildScrollView(
          controller: _scrollController,
          primary: false,
          physics: const ClampingScrollPhysics(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < entries.length; i++) ...[
                if (i > 0)
                  ParfaitDivider(
                    thickness: i == widget.splitIndex ? 4.0 : 0.5,
                    color: i == widget.splitIndex
                        ? colors.divider.withValues(
                            alpha: theme.isDark ? 0.35 : 0.45,
                          )
                        : colors.divider,
                  ),
                Semantics(
                  key: _rowKeys.putIfAbsent(entries[i].id, GlobalKey.new),
                  button: true,
                  label: entries[i].label,
                  excludeSemantics: true,
                  child: ColoredBox(
                    color: _highlightedIndex == i
                        ? colors.pressOverlay
                        : const Color(0x00000000),
                    child: ParfaitRow(
                      dense: true,
                      title: Text(
                        entries[i].label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: entries[i].destructive
                            ? TextStyle(color: colors.danger)
                            : null,
                      ),
                      trailing: Icon(
                        entries[i].icon,
                        size: 18,
                        color: entries[i].destructive
                            ? colors.danger
                            : colors.textPrimary,
                      ),
                      onTap: () => _commit(i),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
