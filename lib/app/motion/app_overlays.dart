import 'dart:math' as math;
import '../../l10n/context.dart';
import 'dart:ui' as ui show DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show HitTestResult, PointerUpEvent;
import 'package:flutter/widgets.dart';

import '../../core/debug/frame_probe.dart';
import '../layout/app_breakpoints.dart';
import '../layout/form_factor.dart';
import '../layout/input_modality.dart';
import '../theme/func_semantic_tokens.dart';
import '../ui/overlays/parfait_menu.dart';
import '../ui/primitives/parfait_surface.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/theme/surface_scope.dart';
import '../ui/tokens/parfait_elevation.dart';
import '../widgets/app_date_picker.dart';
import '../widgets/prompt_host.dart';
import '../window/desktop_command_bar_scope.dart'
    show DesktopCommandBarScope, desktopCommandBarHeightFor;
import '../window/desktop_title_bar.dart' show DesktopChromeMetrics;
import 'app_bottom_sheet.dart';
import 'app_popover_route.dart';
import 'motion_tokens.dart';
import 'overlay_transitions.dart';
import 'page_transitions.dart' show TurnCurve;

export 'app_bottom_sheet.dart' show AppBottomSheet;

/// Whether secondary overlays should use bounded container presentations
/// (centered dialog or side sheet) rather than full-width bottom sheets.
///
/// Requires at least medium width (600dp) and non-compact height (480dp)
/// so touch tablets and desktop windows gain bounded dialogs and side
/// sheets while turned phones (`isPhoneLandscape`) keep bottom sheets.
bool useWideOverlay(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width >= AppBreakpoints.medium &&
      size.height >= AppBreakpoints.compactHeight;
}

/// Whether secondary overlays should use pointer-anchored presentations
/// (popovers) rather than centered modals or bottom sheets.
bool usePointerOverlay(BuildContext context) {
  final modality =
      InputModalityScope.maybeOf(context) ??
      defaultInputModalityFor(ParfaitTheme.of(context).platform);
  return modality == InputModality.pointer && useWideOverlay(context);
}

/// Alias of [usePointerOverlay] preserved for callers checking pointer-driven
/// desktop overlays.
bool useDesktopOverlay(BuildContext context) => usePointerOverlay(context);

Widget _clampingScroll(BuildContext context, Widget child) =>
    ScrollConfiguration(
      behavior: ScrollConfiguration.of(
        context,
      ).copyWith(physics: const ClampingScrollPhysics()),
      child: child,
    );

/// App-wide modal bottom sheet entry: one presentation spring and one
/// reduced-motion gate for every sheet. Under reduced motion the sheet
/// snaps open with [ClampingSheetPhysics] and zero duration — the state change
/// still lands, only the slide and bounce are removed.
///
/// The scrim closes the sheet when a touch outside it is released there —
/// a drag counts, not just a tap (see [_ReleaseDismissBarrier]).
Future<T?> showAppBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool showDragHandle = false,
  bool useRootNavigator = false,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final (enterDuration, enterCurve) = MotionTokens.springCurve(
    context,
    MotionSpring.spatialDefault,
  );
  final exitDuration = enterDuration == Duration.zero
      ? Duration.zero
      : MotionTokens.resolve(context, MotionTokens.sheetExit);
  return navigator.push(
    _AppBottomSheetRoute<T>(
      builder: builder,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      isScrollControlled: isScrollControlled,
      barrierLabel: context.maybeL10n?.modalBarrierDismissLabel ?? 'Dismiss',
      barrierOnTapHint:
          context.maybeL10n?.modalBarrierDismissLabel ?? 'Dismiss',
      backgroundColor: backgroundColor,
      modalBarrierColor: ParfaitTheme.colorsOf(context).scrim,
      showDragHandle: showDragHandle,
      useSafeArea: useSafeArea,
      transitionDuration: enterDuration,
      reverseTransitionDuration: exitDuration,
      enterCurve: enterCurve,
    ),
  );
}

bool _resolveUseRootNavigator(BuildContext context, bool? useRootNavigator) =>
    useRootNavigator ??
    FormFactor.of(context).hasRail(MediaQuery.sizeOf(context).width);

/// On foldable book postures with a vertical full-height hinge and a side
/// `ShellRail`, anchors dialogs in the sub-screen opposite the rail so the
/// dialog never overlaps the start-side navigation rail.
Offset? _railClearDialogAnchorPoint(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  if (!FormFactor.of(context).hasRail(size.width)) return null;
  final features = MediaQuery.displayFeaturesOf(context);
  if (features.isEmpty) return null;
  final rtl = Directionality.maybeOf(context) == TextDirection.rtl;
  for (final feature in features) {
    final isHinge =
        feature.type == ui.DisplayFeatureType.hinge ||
        feature.type == ui.DisplayFeatureType.fold;
    if (!isHinge) continue;
    final obstructs =
        feature.bounds.shortestSide > 0 ||
        feature.state == ui.DisplayFeatureState.postureHalfOpened;
    if (!obstructs) continue;
    final bounds = feature.bounds;
    final fullHeight = bounds.top <= 1 && bounds.bottom >= size.height - 1;
    if (!fullHeight || bounds.left <= 0 || bounds.right >= size.width) {
      continue;
    }
    final centerX = rtl ? bounds.left / 2 : (bounds.right + size.width) / 2;
    return Offset(centerX, size.height / 2);
  }
  return null;
}

double _desktopCommandBarTopClearance(
  BuildContext context,
  NavigatorState navigator,
) {
  if (!DesktopCommandBarScope.isActiveOf(context)) return 0;
  final chrome = DesktopChromeMetrics.maybeOf(context);
  if (chrome?.isFullScreen ?? false) return 0;
  final commandBar = DesktopCommandBarScope.controllerOf(context);
  if (commandBar != null && commandBar.hidden.value) return 0;
  final overlayRo = navigator.overlay?.context.findRenderObject();
  final overlayTop = overlayRo is RenderBox && overlayRo.hasSize
      ? overlayRo.localToGlobal(Offset.zero).dy
      : 0.0;
  return math.max(0.0, desktopCommandBarHeightFor(chrome) - overlayTop);
}

BorderSide _overlayBorder(BuildContext context) =>
    BorderSide(color: ParfaitTheme.colorsOf(context).specularBorder);

Widget _withTopClearance(double topClearance, Widget child) => topClearance > 0
    ? Padding(
        padding: EdgeInsets.only(top: topClearance),
        child: child,
      )
    : child;

/// Adaptive dialog: renders a centered bounded modal dialog when
/// [useWideOverlay] holds, falling back to [showAppBottomSheet] on compact
/// viewports.
Future<T?> showAppAdaptiveDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double maxWidth = 520,
  double maxHeightFactor = 0.85,
  EdgeInsets insetPadding = const EdgeInsets.symmetric(
    horizontal: FuncSpacing.xl,
    vertical: FuncSpacing.xl,
  ),
  Color? backgroundColor,
  bool isScrollControlled = true,
  bool useSafeArea = true,
  bool showDragHandle = false,
  bool barrierDismissible = true,
  String? barrierLabel,
  bool? useRootNavigator,
  Offset? anchorPoint,
}) {
  final resolvedUseRootNavigator = _resolveUseRootNavigator(
    context,
    useRootNavigator,
  );
  if (!useWideOverlay(context)) {
    return showAppBottomSheet<T>(
      context: context,
      builder: builder,
      backgroundColor: backgroundColor,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      showDragHandle: showDragHandle,
      useRootNavigator: resolvedUseRootNavigator,
    );
  }
  final navigator = Navigator.of(
    context,
    rootNavigator: resolvedUseRootNavigator,
  );
  final topClearance = _desktopCommandBarTopClearance(context, navigator);
  final resolvedAnchorPoint =
      anchorPoint ?? _railClearDialogAnchorPoint(context);
  final parfait = ParfaitTheme.of(context);
  final surfaceColor = backgroundColor ?? parfait.colors.surfaces.floating;
  final shadows = parfait.isDark
      ? ParfaitElevation.floatingDark
      : ParfaitElevation.floatingLight;
  final duration = MotionTokens.enabled(context)
      ? MotionTokens.resolve(context, MotionTokens.dialog)
      : Duration.zero;
  return navigator.push(
    _AppDialogRoute<T>(
      topClearance: topClearance,
      anchorPoint: resolvedAnchorPoint,
      builder: (routeContext) {
        final window = MediaQuery.sizeOf(routeContext);
        final keyboardInset = MediaQuery.viewInsetsOf(routeContext).bottom;
        final boundedMaxWidth = math.min(
          maxWidth,
          math.min(window.width * 0.72, 640.0),
        );
        final routeTheme = ParfaitTheme.of(routeContext);
        return Padding(
          padding: EdgeInsets.only(top: topClearance, bottom: keyboardInset),
          child: Center(
            child: Padding(
              padding: insetPadding,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: boundedMaxWidth,
                  maxHeight: window.height * maxHeightFactor,
                ),
                child: SurfaceScope(
                  level: SurfaceLevel.floating,
                  elevated: true,
                  child: ParfaitSurface(
                    color: surfaceColor,
                    borderRadius: FuncShape.dialog,
                    borderSide: _overlayBorder(routeContext),
                    shadows: shadows,
                    clipContent: true,
                    child: DefaultTextStyle.merge(
                      style: routeTheme.typography.bodyMedium.copyWith(
                        color: routeTheme.colors.textPrimary,
                      ),
                      child: MediaQuery.removePadding(
                        context: routeContext,
                        removeTop: true,
                        removeBottom: true,
                        removeLeft: true,
                        removeRight: true,
                        child: _clampingScroll(
                          routeContext,
                          builder(routeContext),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: parfait.colors.scrim,
      barrierDismissible: barrierDismissible,
      barrierLabel:
          barrierLabel ??
          context.maybeL10n?.modalBarrierDismissLabel ??
          'Dismiss',
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      transitionDuration: duration,
      reverseTransitionDuration: duration,
    ),
  );
}

/// Adaptive Forui calendar date picker rendered in an adaptive dialog/sheet
/// through [showAppAdaptiveDialog] so desktop, tablet and phone share one look.
Future<DateTime?> showAppDatePicker({
  required BuildContext context,
  required DateTime firstDate,
  required DateTime lastDate,
  required DateTime initialDate,
}) {
  return showAppAdaptiveDialog<DateTime>(
    context: context,
    maxWidth: 400,
    builder: (_) => AppDatePickerDialog(
      firstDate: firstDate,
      lastDate: lastDate,
      initialDate: initialDate,
    ),
  );
}

/// Adaptive popover: anchors a bounded floating panel beside [position] or
/// [anchorContext] (with screen-edge clamping) when [usePointerOverlay] holds,
/// falling back to a bounded [showAppAdaptiveDialog] on wide touch viewports
/// and to [showAppBottomSheet] on compact screens.
Future<T?> showAppAdaptivePopover<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  BuildContext? anchorContext,
  Offset? position,
  double minWidth = 260,
  double maxWidth = 340,
  double maxHeight = 440,
  Color? backgroundColor,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool showDragHandle = false,
  bool barrierDismissible = true,
  String? barrierLabel,
  bool? useRootNavigator,
}) {
  final resolvedUseRootNavigator = _resolveUseRootNavigator(
    context,
    useRootNavigator,
  );
  if (!usePointerOverlay(context)) {
    if (useWideOverlay(context)) {
      return showAppAdaptiveDialog<T>(
        context: context,
        builder: builder,
        maxWidth: math.max(maxWidth, 380),
        backgroundColor: backgroundColor,
        isScrollControlled: isScrollControlled,
        useSafeArea: useSafeArea,
        showDragHandle: showDragHandle,
        barrierDismissible: barrierDismissible,
        barrierLabel: barrierLabel,
        useRootNavigator: resolvedUseRootNavigator,
      );
    }
    return showAppBottomSheet<T>(
      context: context,
      builder: builder,
      backgroundColor: backgroundColor,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      showDragHandle: showDragHandle,
      useRootNavigator: resolvedUseRootNavigator,
    );
  }
  final navigator = Navigator.of(
    context,
    rootNavigator: resolvedUseRootNavigator,
  );
  final parfait = ParfaitTheme.of(context);
  final surfaceColor = backgroundColor ?? parfait.colors.surfaces.floating;
  final shadows = parfait.isDark
      ? ParfaitElevation.floatingDark
      : ParfaitElevation.floatingLight;
  final resolvedAnchorContext = anchorContext ?? context;
  final anchorRect = resolvePopoverAnchorRect(
    navigator: navigator,
    anchorContext: resolvedAnchorContext,
    position: position,
  );
  return navigator.push(
    AppAdaptivePopoverRoute<T>(
      builder: (routeContext) {
        final routeTheme = ParfaitTheme.of(routeContext);
        return SurfaceScope(
          level: SurfaceLevel.floating,
          elevated: true,
          child: ParfaitSurface(
            color: surfaceColor,
            borderRadius: FuncShape.panel,
            borderSide: _overlayBorder(routeContext),
            shadows: shadows,
            clipContent: true,
            child: DefaultTextStyle.merge(
              style: routeTheme.typography.bodyMedium.copyWith(
                color: routeTheme.colors.textPrimary,
              ),
              child: MediaQuery.removePadding(
                context: routeContext,
                removeTop: true,
                removeBottom: true,
                removeLeft: true,
                removeRight: true,
                child: _clampingScroll(routeContext, builder(routeContext)),
              ),
            ),
          ),
        );
      },
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      anchorNavigator: navigator,
      anchorContext: position == null ? resolvedAnchorContext : null,
      anchorRect: anchorRect,
      preferPointOrigin: position != null,
      minWidth: minWidth,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      barrierDismissible: barrierDismissible,
      barrierLabel:
          barrierLabel ??
          context.maybeL10n?.modalBarrierDismissLabel ??
          'Dismiss',
      transitionDuration: MotionTokens.resolve(context, MotionTokens.stateFade),
      reverseTransitionDuration: MotionTokens.resolve(
        context,
        MotionTokens.stateFade,
      ),
      barrierBuilder: (route) => _ReleaseDismissBarrier(route: route),
    ),
  );
}

/// Adaptive side sheet: slides in from the trailing edge when [useWideOverlay]
/// holds, falling back to [showAppBottomSheet] on compact viewports.
Future<T?> showAppAdaptiveSideSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double width = 400,
  Color? backgroundColor,
  bool isScrollControlled = true,
  bool useSafeArea = true,
  bool showDragHandle = false,
  bool barrierDismissible = true,
  String? barrierLabel,
  bool? useRootNavigator,
}) {
  final resolvedUseRootNavigator = _resolveUseRootNavigator(
    context,
    useRootNavigator,
  );
  if (!useWideOverlay(context)) {
    return showAppBottomSheet<T>(
      context: context,
      builder: builder,
      backgroundColor: backgroundColor,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      showDragHandle: showDragHandle,
      useRootNavigator: resolvedUseRootNavigator,
    );
  }
  final navigator = Navigator.of(
    context,
    rootNavigator: resolvedUseRootNavigator,
  );
  final topClearance = _desktopCommandBarTopClearance(context, navigator);
  final parfait = ParfaitTheme.of(context);
  final surfaceColor = backgroundColor ?? parfait.colors.surfaces.floating;
  final shadows = parfait.isDark
      ? ParfaitElevation.floatingDark
      : ParfaitElevation.floatingLight;
  final (enterDuration, curve) = MotionTokens.springCurve(
    context,
    MotionSpring.spatialDefault,
  );
  return navigator.push(
    _AppAdaptiveSideSheetRoute<T>(
      topClearance: topClearance,
      builder: (routeContext) {
        final rtl = Directionality.of(routeContext) == TextDirection.rtl;
        final sheetWidth = math.min(
          width,
          math.min(MediaQuery.sizeOf(routeContext).width * 0.72, 640.0),
        );
        final routeTheme = ParfaitTheme.of(routeContext);
        return _withTopClearance(
          topClearance,
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: SizedBox(
              width: sheetWidth,
              height: double.infinity,
              child: SurfaceScope(
                level: SurfaceLevel.floating,
                elevated: true,
                child: ParfaitSurface(
                  color: surfaceColor,
                  borderRadius: BorderRadiusDirectional.horizontal(
                    start: FuncShape.sheet.topLeft,
                  ),
                  borderSide: _overlayBorder(routeContext),
                  shadows: shadows,
                  clipContent: true,
                  child: DefaultTextStyle.merge(
                    style: routeTheme.typography.bodyMedium.copyWith(
                      color: routeTheme.colors.textPrimary,
                    ),
                    child: MediaQuery.removePadding(
                      context: routeContext,
                      removeLeft: !rtl,
                      removeRight: rtl,
                      child: _clampingScroll(
                        routeContext,
                        builder(routeContext),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: parfait.colors.scrim,
      barrierDismissible: barrierDismissible,
      barrierLabel:
          barrierLabel ??
          context.maybeL10n?.modalBarrierDismissLabel ??
          'Dismiss',
      transitionDuration: enterDuration,
      reverseTransitionDuration: MotionTokens.resolve(
        context,
        MotionTokens.sheetExit,
      ),
      curve: curve,
    ),
  );
}

/// Pointer-anchored menu entry: the context menu a secondary click opens
/// on a PC (PAGE-18). The M3 popup menu at [position], with the app's own
/// width cap applied by the caller.
///
/// This one keeps Material's own popup route: its barrier closes on an
/// Pointer-anchored context menu backed by [showParfaitMenu] (`FB-02`).
Future<T?> showAppContextMenu<T>({
  required BuildContext context,
  required Rect anchorRect,
  required List<ParfaitMenuItem<T>> items,
  double minWidth = 200,
  double maxWidth = kParfaitMenuMaxWidth,
}) => showParfaitMenu<T>(
  context: context,
  anchorRect: anchorRect,
  items: items,
  edge: ParfaitMenuEdge.start,
  minWidth: minWidth,
  maxWidth: maxWidth,
  useRootNavigator: true,
);

/// Alert/confirm dialog counterpart of [showAppBottomSheet]: one entry so
/// every dialog shares [MotionTokens.dialog] and the same reduced-motion
/// gate (zero duration, no transition), and the same release-to-dismiss
/// barrier.
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  String? barrierLabel,
  bool useRootNavigator = true,
  Offset? anchorPoint,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final resolvedAnchorPoint =
      anchorPoint ?? _railClearDialogAnchorPoint(context);
  final duration = MotionTokens.enabled(context)
      ? MotionTokens.resolve(context, MotionTokens.dialog)
      : Duration.zero;
  return navigator.push(
    _AppDialogRoute<T>(
      builder: builder,
      anchorPoint: resolvedAnchorPoint,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: ParfaitTheme.colorsOf(context).scrim,
      barrierDismissible: barrierDismissible,
      barrierLabel:
          barrierLabel ??
          context.maybeL10n?.modalBarrierDismissLabel ??
          'Dismiss',
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      transitionDuration: duration,
      reverseTransitionDuration: duration,
    ),
  );
}

/// A modal surface that places itself — the docked search input (NAV-25).
/// It is a transparent popup over the root navigator, under the app's
/// release-to-dismiss scrim and the same reduced-motion gate as a dialog;
/// [builder] lays out the page, which positions its own panel.
Future<T?> showAppPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required String barrierLabel,
  Color? barrierColor,
  bool useRootNavigator = true,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  return navigator.push(
    _AppPanelRoute<T>(
      builder: builder,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierLabel: barrierLabel,
      barrierColor: barrierColor ?? ParfaitTheme.colorsOf(context).scrim,
      transitionDuration: MotionTokens.enabled(context)
          ? MotionTokens.resolve(context, MotionTokens.dialog)
          : Duration.zero,
    ),
  );
}

class _AppPanelRoute<T> extends PopupRoute<T> {
  _AppPanelRoute({
    required this.builder,
    required this.themes,
    required this.barrierLabel,
    required this.barrierColor,
    required this.transitionDuration,
  });

  final WidgetBuilder builder;
  final CapturedThemes themes;
  @override
  final String barrierLabel;
  @override
  final Color barrierColor;
  @override
  final Duration transitionDuration;

  @override
  bool get barrierDismissible => true;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(builder(context));

  @override
  Widget buildModalBarrier() => PromptCover(
    animation: animation!,
    child: _ReleaseDismissBarrier(route: this),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(
    opacity: animation.drive(CurveTween(curve: Curves.easeOut)),
    child: child,
  );

  var _probed = false;

  @override
  void install() {
    super.install();
    animation?.addStatusListener(_probeFade);
  }

  /// QUAL-05: the panel's fade is a scene a recording should name, in and
  /// out alike. Paired enter/exit, so the scene never leaks into the next
  /// frame's timing.
  void _probeFade(AnimationStatus status) {
    final active =
        status == AnimationStatus.forward || status == AnimationStatus.reverse;
    if (!FrameProbe.available || active == _probed) return;
    _probed = active;
    final probe = FrameProbe.instance;
    if (active) {
      probe
        ..enter('panel')
        ..mark('panel ${status == AnimationStatus.forward ? 'in' : 'out'}');
    } else {
      probe.exit('panel');
    }
  }

  @override
  void dispose() {
    animation?.removeStatusListener(_probeFade);
    super.dispose();
  }
}

class _AppDialogRoute<T> extends PopupRoute<T> {
  _AppDialogRoute({
    required this.builder,
    required this.themes,
    required this.barrierColor,
    required this.barrierDismissible,
    required this.barrierLabel,
    required this.transitionDuration,
    required this.reverseTransitionDuration,
    this.topClearance = 0,
    this.anchorPoint,
    super.traversalEdgeBehavior,
  });

  final WidgetBuilder builder;
  final CapturedThemes themes;
  @override
  final Color barrierColor;
  @override
  final bool barrierDismissible;
  @override
  final String? barrierLabel;
  @override
  final Duration transitionDuration;
  @override
  final Duration reverseTransitionDuration;
  final double topClearance;
  final Offset? anchorPoint;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Semantics(
    scopesRoute: true,
    explicitChildNodes: true,
    child: DisplayFeatureSubScreen(
      anchorPoint: anchorPoint,
      child: themes.wrap(builder(context)),
    ),
  );

  @override
  Widget buildModalBarrier() => _withTopClearance(
    topClearance,
    PromptCover(
      animation: animation!,
      child: _ReleaseDismissBarrier(route: this),
    ),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => transitionDuration == Duration.zero
      ? child
      : buildDialogSpringTransition(context, animation, child);
}

class _AppBottomSheetRoute<T> extends PopupRoute<T> {
  _AppBottomSheetRoute({
    required this.builder,
    required this.capturedThemes,
    required this.barrierLabel,
    this.barrierOnTapHint,
    this.backgroundColor,
    this.modalBarrierColor,
    required this.showDragHandle,
    required this.isScrollControlled,
    required this.useSafeArea,
    required this.transitionDuration,
    required this.reverseTransitionDuration,
    required this.enterCurve,
  });

  final WidgetBuilder builder;
  final CapturedThemes capturedThemes;
  @override
  final String? barrierLabel;
  final String? barrierOnTapHint;
  final Color? backgroundColor;
  final Color? modalBarrierColor;
  final bool showDragHandle;
  final bool isScrollControlled;
  final bool useSafeArea;
  @override
  final Duration transitionDuration;
  @override
  final Duration reverseTransitionDuration;
  final Curve enterCurve;

  @override
  bool get barrierDismissible => true;

  @override
  Color get barrierColor => modalBarrierColor ?? const Color(0x8A000000);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return capturedThemes.wrap(
      AppBottomSheet(
        builder: builder,
        backgroundColor: backgroundColor,
        isScrollControlled: isScrollControlled,
        useSafeArea: useSafeArea,
        showDragHandle: showDragHandle,
      ),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (transitionDuration == Duration.zero) return child;
    final position = TurnCurve.drive(
      animation,
      curve: enterCurve,
      reverseCurve: Curves.easeInCubic,
    ).drive(Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero));
    return SlideTransition(position: position, child: child);
  }

  @override
  Widget buildModalBarrier() => PromptCover(
    animation: animation!,
    child: _ReleaseDismissBarrier(route: this, onTapHint: barrierOnTapHint),
  );
}

/// Modal scrim that closes its route the way a native Android dialog does:
/// a touch that started on the scrim closes the route when it is released
/// outside the route's content — a tap or a drag alike. `ModalBarrier`
/// only reacts to a tap, so a drag outside left the dialog open.
///
/// It replaces the stock barrier rather than wrapping it: the stock tap
/// recognizer pops on the same release, and two pops would also close the
/// page below. The route is only popped while it is the current one, so a
/// single touch never closes two layers.
class _ReleaseDismissBarrier extends StatelessWidget {
  const _ReleaseDismissBarrier({required this.route, this.onTapHint});

  final ModalRoute<Object?> route;
  final String? onTapHint;

  void _dismiss() {
    if (route.isCurrent && !(route.navigator?.userGestureInProgress ?? false)) {
      route.navigator?.maybePop();
    }
  }

  /// Whether the release landed on the scrim itself. Outside the route's
  /// content the overlay hit test falls through the content entry to the
  /// barrier entry; over the content (a drag that ended inside the dialog)
  /// the barrier is not hit at all.
  bool _releasedOnBarrier(BuildContext context, PointerUpEvent event) {
    final self = context.findRenderObject();
    if (self == null) return false;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      event.position,
      View.of(context).viewId,
    );
    return result.path.any((entry) => entry.target == self);
  }

  @override
  Widget build(BuildContext context) {
    final dismissible = route.barrierDismissible;
    final label = route.barrierLabel;
    final semanticsDismissible =
        dismissible &&
        route.semanticsDismissible &&
        switch (defaultTargetPlatform) {
          TargetPlatform.android ||
          TargetPlatform.iOS ||
          TargetPlatform.macOS => true,
          TargetPlatform.fuchsia ||
          TargetPlatform.linux ||
          TargetPlatform.windows => false,
        };
    final color = route.barrierColor;
    final animation = route.animation!;
    Widget scrim = const SizedBox.expand();
    if (color != null && color.a != 0 && !route.offstage) {
      final transparent = color.withValues(alpha: 0);
      scrim = AnimatedBuilder(
        animation: animation,
        builder: (context, child) => ColoredBox(
          color: Color.lerp(
            transparent,
            color,
            route.barrierCurve.transform(animation.value),
          )!,
          child: child,
        ),
        child: scrim,
      );
    }
    return BlockSemantics(
      child: ExcludeSemantics(
        excluding: !semanticsDismissible,
        child: Semantics(
          label: semanticsDismissible ? label : null,
          onTap: semanticsDismissible && label != null ? _dismiss : null,
          onDismiss: semanticsDismissible && label != null ? _dismiss : null,
          onTapHint: onTapHint,
          textDirection: semanticsDismissible && label != null
              ? Directionality.of(context)
              : null,
          child: MouseRegion(
            cursor: SystemMouseCursors.basic,
            // Opaque either way: the page below never sees these touches.
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerUp: dismissible
                  ? (event) {
                      if (_releasedOnBarrier(context, event)) _dismiss();
                    }
                  : null,
              child: scrim,
            ),
          ),
        ),
      ),
    );
  }
}

class _AppAdaptiveSideSheetRoute<T> extends PopupRoute<T> {
  _AppAdaptiveSideSheetRoute({
    required this.builder,
    required this.themes,
    required this.barrierColor,
    required this.barrierDismissible,
    required this.barrierLabel,
    required this.transitionDuration,
    required this.reverseTransitionDuration,
    required this.curve,
    this.topClearance = 0,
  });

  final WidgetBuilder builder;
  final CapturedThemes themes;
  @override
  final Color barrierColor;
  @override
  final bool barrierDismissible;
  @override
  final String barrierLabel;
  @override
  final Duration transitionDuration;
  @override
  final Duration reverseTransitionDuration;
  final Curve curve;
  final double topClearance;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(builder(context));

  @override
  Widget buildModalBarrier() => _withTopClearance(
    topClearance,
    PromptCover(
      animation: animation!,
      child: _ReleaseDismissBarrier(route: this),
    ),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (transitionDuration == Duration.zero) return child;
    final begin = Directionality.of(context) == TextDirection.rtl
        ? const Offset(-1, 0)
        : const Offset(1, 0);
    return SlideTransition(
      position: TurnCurve.drive(
        animation,
        curve: curve,
        reverseCurve: Curves.easeInCubic,
      ).drive(Tween<Offset>(begin: begin, end: Offset.zero)),
      child: child,
    );
  }
}
