import 'dart:math' as math;
import 'dart:ui' as ui show DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/gestures.dart' show HitTestResult, PointerUpEvent;
import 'package:flutter/widgets.dart';

import '../../core/settings/theme_appearance_settings.dart';
import '../../l10n/context.dart';
import '../layout/app_breakpoints.dart';
import '../layout/form_factor.dart';
import '../layout/input_modality.dart';
import '../ui/glass/liquid_glass_surface.dart';
import '../ui/overlays/parfait_menu.dart';
import '../ui/overlays/parfait_sheet.dart';
import '../ui/primitives/parfait_surface.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/theme/surface_scope.dart';
import '../ui/tokens/parfait_elevation.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import '../widgets/app_date_picker.dart';
import '../widgets/prompt_host.dart';
import '../window/desktop_command_bar_scope.dart'
    show DesktopCommandBarScope, desktopCommandBarHeightFor;
import '../window/desktop_title_bar.dart' show DesktopChromeMetrics;
import 'app_popover_route.dart';
import 'motion_tokens.dart';
import 'overlay_transitions.dart';
import 'page_transitions.dart' show PixelSnappedOffsetAnimation, TurnCurve;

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

Widget _clampingScroll(BuildContext context, Widget child) =>
    ScrollConfiguration(
      behavior: ScrollConfiguration.of(context)
          .copyWith(physics: const ClampingScrollPhysics()),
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
  final dismissLabel = _barrierLabelOf(context);
  final sheetLink = ParfaitSheetRouteLink();
  return navigator.push(
    _SlideOverlayRoute<T>(
      builder: (_) => ParfaitSheet(
        builder: builder,
        backgroundColor: backgroundColor,
        isScrollControlled: isScrollControlled,
        useSafeArea: useSafeArea,
        showDragHandle: showDragHandle,
        routeLink: sheetLink,
      ),
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: ParfaitTheme.colorsOf(context).scrim,
      barrierDismissible: true,
      barrierLabel: dismissLabel,
      barrierOnTapHint: dismissLabel,
      transitionDuration: enterDuration,
      reverseTransitionDuration: exitDuration,
      enterCurve: enterCurve,
      sheetLink: sheetLink,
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

String _barrierLabelOf(BuildContext context, [String? override]) =>
    override ?? context.maybeL10n?.modalBarrierDismissLabel ?? 'Dismiss';

List<BoxShadow> _floatingShadows(ParfaitThemeData parfait) => parfait.isDark
    ? ParfaitElevation.floatingDark
    : ParfaitElevation.floatingLight;

Widget _floatingOverlaySurface({
  Color? backgroundColor,
  required BorderRadiusGeometry borderRadius,
  required WidgetBuilder builder,
  bool removeTop = true,
  bool removeBottom = true,
  bool removeLeft = true,
  bool removeRight = true,
}) => SurfaceScope(
  level: SurfaceLevel.floating,
  elevated: true,
  child: Builder(
    builder: (surfaceContext) {
      final routeTheme = ParfaitTheme.of(surfaceContext);
      return ParfaitSurface(
        color:
            backgroundColor ??
            SurfaceScope.resolveSurface(
              surfaceContext,
              level: SurfaceLevel.floating,
            ),
        borderRadius: borderRadius,
        borderSide: BorderSide(color: routeTheme.colors.specularBorder),
        shadows: _floatingShadows(routeTheme),
        clipContent: true,
        child: DefaultTextStyle.merge(
          style: routeTheme.typography.bodyMedium.copyWith(
            color: routeTheme.colors.textPrimary,
          ),
          child: MediaQuery.removePadding(
            context: surfaceContext,
            removeTop: removeTop,
            removeBottom: removeBottom,
            removeLeft: removeLeft,
            removeRight: removeRight,
            child: _clampingScroll(surfaceContext, builder(surfaceContext)),
          ),
        ),
      );
    },
  ),
);

double _boundedOverlayWidth(BuildContext context, double maxWidth) => math.min(
  maxWidth,
  math.min(MediaQuery.sizeOf(context).width * 0.72, 640.0),
);

Widget _withTopClearance(double t, Widget child) => t > 0
    ? Padding(
        padding: EdgeInsets.only(top: t),
        child: child,
      )
    : child;

Duration _dialogDuration(BuildContext context) => MotionTokens.enabled(context)
    ? MotionTokens.resolve(context, MotionTokens.dialog)
    : Duration.zero;

Color _alertScrimColor(ParfaitThemeData theme) =>
    const Color(0xFF000000).withValues(alpha: theme.isDark ? 0.48 : 0.20);

Future<T?> _pushDialogRoute<T>({
  required BuildContext context,
  required NavigatorState navigator,
  required WidgetBuilder builder,
  required bool barrierDismissible,
  String? barrierLabel,
  Offset? anchorPoint,
  double topClearance = 0,
}) {
  final duration = _dialogDuration(context);
  final isGlass =
      LiquidGlassSurface.resolveEffectiveMode(context) !=
      GlassMaterialMode.none;
  final theme = ParfaitTheme.of(context);
  return navigator.push(
    _AppDialogRoute<T>(
      topClearance: topClearance,
      anchorPoint: anchorPoint ?? _railClearDialogAnchorPoint(context),
      builder: builder,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: isGlass ? _alertScrimColor(theme) : theme.colors.scrim,
      barrierDismissible: barrierDismissible,
      barrierLabel: _barrierLabelOf(context, barrierLabel),
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      transitionDuration: duration,
      reverseTransitionDuration: duration,
      useGlassVeil: isGlass,
    ),
  );
}

/// Adaptive dialog: renders a centered bounded modal dialog when
/// [useWideOverlay] holds, falling back to [showAppBottomSheet] on compact
/// viewports.
Future<T?> showAppAdaptiveDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double maxWidth = 520,
  double maxHeightFactor = 0.85,
  EdgeInsets insetPadding = const EdgeInsets.symmetric(
    horizontal: ParfaitSpacing.xl,
    vertical: ParfaitSpacing.xl,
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
  return _pushDialogRoute<T>(
    context: context,
    navigator: navigator,
    topClearance: topClearance,
    anchorPoint: anchorPoint,
    barrierDismissible: barrierDismissible,
    barrierLabel: barrierLabel,
    builder: (routeContext) {
      final window = MediaQuery.sizeOf(routeContext);
      final keyboardInset = MediaQuery.viewInsetsOf(routeContext).bottom;
      return Padding(
        padding: EdgeInsets.only(top: topClearance, bottom: keyboardInset),
        child: MediaQuery.removeViewInsets(
          context: routeContext,
          removeBottom: true,
          child: Center(
            child: Padding(
              padding: insetPadding,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: _boundedOverlayWidth(routeContext, maxWidth),
                  maxHeight: window.height * maxHeightFactor,
                ),
                child: _floatingOverlaySurface(
                  backgroundColor: backgroundColor,
                  borderRadius: ParfaitShape.dialog,
                  builder: builder,
                ),
              ),
            ),
          ),
        ),
      );
    },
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
  final navigator = Navigator.of(
    context,
    rootNavigator: resolvedUseRootNavigator,
  );
  final resolvedAnchorContext = anchorContext ?? context;
  final anchorRect = resolvePopoverAnchorRect(
    navigator: navigator,
    anchorContext: resolvedAnchorContext,
    position: position,
  );
  final fade = MotionTokens.resolve(context, MotionTokens.stateFade);
  return navigator.push(
    AppAdaptivePopoverRoute<T>(
      builder: (_) => _floatingOverlaySurface(
        backgroundColor: backgroundColor,
        borderRadius: ParfaitShape.menu,
        builder: builder,
      ),
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      anchorNavigator: navigator,
      anchorContext: position == null ? resolvedAnchorContext : null,
      anchorRect: anchorRect,
      preferPointOrigin: position != null,
      minWidth: minWidth,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      barrierDismissible: barrierDismissible,
      barrierLabel: _barrierLabelOf(context, barrierLabel),
      transitionDuration: fade,
      reverseTransitionDuration: fade,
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
  final (enterDuration, curve) = MotionTokens.springCurve(
    context,
    MotionSpring.spatialDefault,
  );
  return navigator.push(
    _SlideOverlayRoute<T>(
      topClearance: topClearance,
      fromTrailingEdge: true,
      builder: (routeContext) {
        final rtl = Directionality.of(routeContext) == TextDirection.rtl;
        return _withTopClearance(
          topClearance,
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: SizedBox(
              width: _boundedOverlayWidth(routeContext, width),
              height: double.infinity,
              child: _floatingOverlaySurface(
                backgroundColor: backgroundColor,
                borderRadius: BorderRadiusDirectional.horizontal(
                  start: ParfaitShape.sheetDocked.topLeft,
                ),
                removeTop: false,
                removeBottom: false,
                removeLeft: !rtl,
                removeRight: rtl,
                builder: builder,
              ),
            ),
          ),
        );
      },
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: ParfaitTheme.colorsOf(context).scrim,
      barrierDismissible: barrierDismissible,
      barrierLabel: _barrierLabelOf(context, barrierLabel),
      transitionDuration: enterDuration,
      reverseTransitionDuration: MotionTokens.resolve(
        context,
        MotionTokens.sheetExit,
      ),
      enterCurve: curve,
    ),
  );
}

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
}) => _pushDialogRoute<T>(
  context: context,
  navigator: Navigator.of(context, rootNavigator: useRootNavigator),
  builder: builder,
  barrierDismissible: barrierDismissible,
  barrierLabel: barrierLabel,
  anchorPoint: anchorPoint,
);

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
      transitionDuration: _dialogDuration(context),
    ),
  );
}

abstract class _BaseAppOverlayRoute<T> extends PopupRoute<T> {
  _BaseAppOverlayRoute({
    required this.builder,
    required this.themes,
    required this.barrierColor,
    required this.barrierDismissible,
    required this.barrierLabel,
    required this.transitionDuration,
    Duration? reverseTransitionDuration,
    this.topClearance = 0,
    this.barrierOnTapHint,
    super.traversalEdgeBehavior,
  }) : reverseTransitionDuration =
           reverseTransitionDuration ?? transitionDuration;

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
  final String? barrierOnTapHint;

  Widget buildContent(BuildContext context) =>
      themes.wrap(Builder(builder: builder));

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Semantics(
    scopesRoute: true,
    explicitChildNodes: true,
    child: buildContent(context),
  );

  @override
  Widget buildModalBarrier() => _withTopClearance(
    topClearance,
    PromptCover(
      animation: animation!,
      child: _ReleaseDismissBarrier(route: this, onTapHint: barrierOnTapHint),
    ),
  );
}

class _AppPanelRoute<T> extends _BaseAppOverlayRoute<T> {
  _AppPanelRoute({
    required super.builder,
    required super.themes,
    required super.barrierLabel,
    required super.barrierColor,
    required super.transitionDuration,
  }) : super(barrierDismissible: true);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => DirectFadeTransition(
    opacity: animation.drive(CurveTween(curve: Curves.easeOut)),
    child: child,
  );
}

class _AppDialogRoute<T> extends _BaseAppOverlayRoute<T> {
  _AppDialogRoute({
    required super.builder,
    required super.themes,
    required super.barrierColor,
    required super.barrierDismissible,
    required super.barrierLabel,
    required super.transitionDuration,
    required super.reverseTransitionDuration,
    super.topClearance = 0,
    this.anchorPoint,
    this.useGlassVeil = false,
    super.traversalEdgeBehavior,
  });

  final Offset? anchorPoint;
  final bool useGlassVeil;

  @override
  Widget buildContent(BuildContext context) => DisplayFeatureSubScreen(
    anchorPoint: anchorPoint,
    child: super.buildContent(context),
  );

  @override
  Widget buildModalBarrier() => _withTopClearance(
    topClearance,
    PromptCover(
      animation: animation!,
      child: _ReleaseDismissBarrier(
        route: this,
        onTapHint: barrierOnTapHint,
        useGlassVeil: useGlassVeil,
      ),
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
    final isGlass =
        useGlassVeil ||
        LiquidGlassSurface.resolveEffectiveMode(context) !=
            GlassMaterialMode.none;
    return buildDialogSpringTransition(
      context,
      animation,
      child,
      useGlassFade: isGlass,
    );
  }
}

class _SlideOverlayRoute<T> extends _BaseAppOverlayRoute<T> {
  _SlideOverlayRoute({
    required super.builder,
    required super.themes,
    required super.barrierColor,
    required super.barrierDismissible,
    required super.barrierLabel,
    super.barrierOnTapHint,
    super.topClearance = 0,
    required super.transitionDuration,
    required super.reverseTransitionDuration,
    required this.enterCurve,
    this.fromTrailingEdge = false,
    this.sheetLink,
  });

  final Curve enterCurve;
  final bool fromTrailingEdge;
  final ParfaitSheetRouteLink? sheetLink;
  @override
  void install() {
    super.install();
    if (sheetLink != null && animation != null) {
      ParfaitSheet.attachCover(this, animation!, sheetLink);
    }
  }

  @override
  void didChangeNext(Route<dynamic>? nextRoute) {
    super.didChangeNext(nextRoute);
    if (sheetLink != null) ParfaitSheet.syncCover();
  }

  @override
  void dispose() {
    if (sheetLink != null) ParfaitSheet.detachCover(this);
    sheetLink?.dispose();
    super.dispose();
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (transitionDuration == Duration.zero ||
        (sheetLink?.handedOffDismiss ?? false)) {
      return child;
    }
    final begin = !fromTrailingEdge
        ? const Offset(0, 1)
        : Directionality.of(context) == TextDirection.rtl
        ? const Offset(-1, 0)
        : const Offset(1, 0);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final size = MediaQuery.sizeOf(context);
    return SlideTransition(
      position: PixelSnappedOffsetAnimation(
        TurnCurve.drive(
          animation,
          curve: enterCurve,
          reverseCurve: Curves.easeInCubic,
        ).drive(Tween<Offset>(begin: begin, end: Offset.zero)),
        widthPx: fromTrailingEdge ? size.width * dpr : 0,
        heightPx: fromTrailingEdge ? 0 : size.height * dpr,
      ),
      child: child,
    );
  }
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
  const _ReleaseDismissBarrier({
    required this.route,
    this.onTapHint,
    this.useGlassVeil = false,
  });

  final ModalRoute<Object?> route;
  final String? onTapHint;
  final bool useGlassVeil;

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
    final semanticsDismissible = dismissible && route.semanticsDismissible;
    final color = route.barrierColor;
    final animation = route.animation!;
    Widget scrim = const SizedBox.expand();
    if (color != null && color.a != 0 && !route.offstage) {
      final transparent = color.withValues(alpha: 0);
      final link = route is _SlideOverlayRoute
          ? (route as _SlideOverlayRoute).sheetLink
          : null;
      scrim = useGlassVeil
          ? LiquidGlassVeil(
              color: animation.drive(
                ColorTween(
                  begin: transparent,
                  end: color,
                ).chain(CurveTween(curve: route.barrierCurve)),
              ),
              child: scrim,
            )
          : AnimatedBuilder(
              animation: link?.listenable(animation) ?? animation,
              builder: (context, child) => ColoredBox(
                color: Color.lerp(
                  transparent,
                  color,
                  route.barrierCurve.transform(
                    link?.mask(animation.value) ?? animation.value,
                  ),
                )!,
                child: child,
              ),
              child: scrim,
            );
    }
    final announce = semanticsDismissible && label != null;
    return BlockSemantics(
      child: ExcludeSemantics(
        excluding: !semanticsDismissible,
        child: Semantics(
          label: announce ? label : null,
          onTap: announce ? _dismiss : null,
          onDismiss: announce ? _dismiss : null,
          onTapHint: onTapHint,
          textDirection: announce ? Directionality.of(context) : null,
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
