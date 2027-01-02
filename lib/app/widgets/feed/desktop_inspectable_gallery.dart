import 'dart:async' show unawaited;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

import '../../../core/entity/illust_entity.dart';
import '../../../core/settings/app_settings.dart';
import '../../../core/settings/settings_controller.dart';
import '../../motion/hero_chrome.dart' show DirectOpacity;
import '../../motion/motion_tokens.dart';
import '../../motion/page_transitions.dart' show snapFractionalAxis;
import '../../navigation/route_animation.dart';
import '../../navigation/route_facade.dart';
import '../../window/desktop_close_dispatcher.dart';
import 'desktop_inspector_scope.dart';

/// Reusable desktop master-detail host: wraps any illust gallery [child] with
/// [DesktopInspectorScope], animates the `420–520dp` side detail inspector
/// open/closed alongside it when [DesktopDetailMode.inspector] is active, and
/// intercepts `Esc` / mouse back via [PopScope] before the outer shell pops or
/// switches branches.
class DesktopInspectableGallery extends ConsumerStatefulWidget {
  const DesktopInspectableGallery({
    super.key,
    required this.child,
    this.enabled = true,
    this.active = true,
    this.scopeKey,
  });

  final Widget child;

  /// Caller gate (for example, disabled while multi-select management is on).
  final bool enabled;

  /// Whether the active view currently renders illust/manga cards. Switching to
  /// non-illust tabs (`novel`, `user`) closes any open inspector automatically.
  final bool active;

  /// Optional view-context key (for example active sibling tab or ranking
  /// date). Changing [scopeKey] closes any open inspector automatically.
  final Object? scopeKey;

  @override
  ConsumerState<DesktopInspectableGallery> createState() =>
      _DesktopInspectableGalleryState();
}

class _DesktopInspectableGalleryState
    extends ConsumerState<DesktopInspectableGallery>
    with SingleTickerProviderStateMixin {
  final _selectedId = ValueNotifier<int?>(null);
  final _backController = IllustEmbeddedBackController();
  late final AnimationController _panelController = AnimationController(
    vsync: this,
    value: 0,
  );

  DesktopInspectorTarget? _selected;
  DesktopInspectorTarget? _rendered;
  bool _snapCloseScheduled = false;

  @override
  void didUpdateWidget(DesktopInspectableGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((!widget.enabled ||
            !widget.active ||
            widget.scopeKey != oldWidget.scopeKey) &&
        (_selected != null || _rendered != null)) {
      _snapCloseSync();
    }
  }

  @override
  void dispose() {
    DesktopInspectorDismissRegistry.unregister(_dismissFromShortcut);
    _panelController.dispose();
    _selectedId.dispose();
    super.dispose();
  }

  void _snapCloseSync() {
    DesktopInspectorDismissRegistry.unregister(_dismissFromShortcut);
    _selected = null;
    _rendered = null;
    _selectedId.value = null;
    _panelController.value = 0;
  }

  void _scheduleSnapClose() {
    if (_snapCloseScheduled) return;
    _snapCloseScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _snapCloseScheduled = false;
      if (!mounted || (_selected == null && _rendered == null)) return;
      setState(_snapCloseSync);
    });
  }

  bool _isInspectorVisibleForShortcut() {
    if (!mounted || _selected == null) return false;
    if (!TickerMode.getValuesNotifier(context).value.enabled) return false;
    final route = RouteAnimationScope.routeOf(context);
    return route == null || route.isCurrent;
  }

  bool _dismissFromShortcut() {
    if (!_isInspectorVisibleForShortcut()) return false;
    _close();
    return true;
  }

  void _open(DesktopInspectorTarget target) {
    if (!mounted) return;
    DesktopInspectorDismissRegistry.register(
      _dismissFromShortcut,
      isActive: _isInspectorVisibleForShortcut,
    );
    setState(() {
      _selected = target;
      _rendered = target;
      _selectedId.value = target.entity.id;
    });
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.spatialFast,
    );
    if (duration == Duration.zero || !TickerMode.valuesOf(context).enabled) {
      _panelController.value = 1;
      return;
    }
    unawaited(_panelController.animateTo(1, duration: duration, curve: curve));
  }

  void _close() {
    DesktopInspectorDismissRegistry.unregister(_dismissFromShortcut);
    if (_selected == null) return;
    setState(() {
      _selected = null;
      _selectedId.value = null;
    });
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.spatialFast,
    );
    if (duration == Duration.zero || !TickerMode.valuesOf(context).enabled) {
      setState(() {
        _rendered = null;
        _panelController.value = 0;
      });
      return;
    }
    unawaited(
      _panelController.animateBack(0, duration: duration, curve: curve).then((
        _,
      ) {
        if (!mounted || _selected != null) return;
        if (_panelController.isDismissed) {
          setState(() => _rendered = null);
        }
      }),
    );
  }

  void _openFullStage(
    DesktopInspectorTarget target,
    IllustEntity latestEntity,
  ) {
    unawaited(
      openIllust(
        context,
        latestEntity.id,
        initialEntity: latestEntity,
        heroScope: target.heroScope,
        heroImageUrl: target.heroImageUrl,
        heroImageDecodeWidth: target.heroImageDecodeWidth,
        pagerSource: target.pagerSource,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<DesktopDetailMode>(desktopDetailModeProvider, (_, mode) {
      if (mode != DesktopDetailMode.inspector &&
          (_selected != null || _rendered != null)) {
        setState(_snapCloseSync);
      }
    });
    final detailMode = ref.watch(desktopDetailModeProvider);
    final modeEnabled =
        hasDesktopGalleryInspector &&
        widget.enabled &&
        widget.active &&
        canUseDesktopInspector(context, detailMode);

    return LayoutBuilder(
      builder: (context, constraints) {
        final canInspect =
            modeEnabled && constraints.maxWidth >= desktopInspectorHostMinWidth;
        if (!canInspect && (_selected != null || _rendered != null)) {
          _scheduleSnapClose();
        }
        final inspectorWidth = (constraints.maxWidth * 0.40).clamp(
          420.0,
          520.0,
        );
        final isPanelOpen = canInspect && _selected != null;
        final panel = canInspect && _rendered != null
            ? _DesktopInspectorPanel(
                target: _rendered!,
                panelWidth: inspectorWidth,
                isPanelOpen: isPanelOpen,
                panelController: _panelController,
                backController: _backController,
                onClose: _close,
                onOpenStage: (latest) => _openFullStage(_rendered!, latest),
              )
            : null;

        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: Padding(
                // Snap docked gallery space once on open/close instead of
                // relayouting the masonry grid every animation frame.
                padding: EdgeInsetsDirectional.only(
                  end: isPanelOpen ? inspectorWidth : 0,
                ),
                child: DesktopInspectorScope(
                  enabled: canInspect,
                  selectedId: _selectedId,
                  onInspect: _open,
                  onClose: _close,
                  child: widget.child,
                ),
              ),
            ),
            if (panel != null)
              PositionedDirectional(
                top: 0,
                bottom: 0,
                end: 0,
                width: inspectorWidth,
                child: panel,
              ),
          ],
        );
      },
    );
  }
}

/// Mounted only while the desktop inspector panel is open or animating closed,
/// isolating `TickerMode`, `ModalRoute`, and `PopScope` subscriptions so
/// mobile and closed-panel desktop galleries never rebuild on tab/route flips.
class _DesktopInspectorPanel extends StatelessWidget {
  const _DesktopInspectorPanel({
    required this.target,
    required this.panelWidth,
    required this.isPanelOpen,
    required this.panelController,
    required this.backController,
    required this.onClose,
    required this.onOpenStage,
  });

  final DesktopInspectorTarget target;
  final double panelWidth;
  final bool isPanelOpen;
  final AnimationController panelController;
  final IllustEmbeddedBackController backController;
  final VoidCallback onClose;
  final ValueChanged<IllustEntity> onOpenStage;

  @override
  Widget build(BuildContext context) {
    final tickerActive = TickerMode.valuesOf(context).enabled;
    final routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final inspectorWidget = buildDesktopGalleryInspector(
      target: target,
      panelWidth: panelWidth,
      active: isPanelOpen && tickerActive && routeCurrent,
      backController: backController,
      onClose: onClose,
      onOpenStage: onOpenStage,
    );
    return PopScope(
      canPop: !isPanelOpen || !routeCurrent || !tickerActive,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (backController.handleBack()) return;
        onClose();
      },
      child: AnimatedBuilder(
        animation: panelController,
        child: HeroMode(
          enabled: isPanelOpen && tickerActive,
          child: SizedBox(width: panelWidth, child: inspectorWidget),
        ),
        builder: (context, child) {
          final progress = panelController.value.clamp(0.0, 1.0);
          final dirSign = Directionality.of(context) == TextDirection.rtl
              ? -1.0
              : 1.0;
          final widthPx = panelWidth * MediaQuery.devicePixelRatioOf(context);
          return IgnorePointer(
            ignoring: !isPanelOpen,
            child: ClipRect(
              child: FractionalTranslation(
                translation: Offset(
                  snapFractionalAxis(dirSign * (1.0 - progress), widthPx),
                  0,
                ),
                child: DirectOpacity(opacity: progress, child: child!),
              ),
            ),
          );
        },
      ),
    );
  }
}
