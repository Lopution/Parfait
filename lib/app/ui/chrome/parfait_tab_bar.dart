import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/context.dart';
import '../../layout/app_breakpoints.dart';
import '../../layout/form_factor.dart';
import '../../motion/motion_tokens.dart';
import '../../widgets/fit_label.dart';
import '../primitives/parfait_tappable.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_color_engine.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_fade_scrim.dart';

export 'parfait_tab_bar_view.dart' show ParfaitTabBarView;

/// Pure-widgets non-Material tab controller replacing Flutter's Material
/// `TabController` (`0` `material_ui` imports).
class ParfaitTabController extends ChangeNotifier {
  ParfaitTabController({
    int initialIndex = 0,
    required this.length,
    required TickerProvider vsync,
    Duration? animationDuration,
  }) : assert(length >= 0),
       assert(length == 0 || (initialIndex >= 0 && initialIndex < length)),
       _index = initialIndex,
       _previousIndex = initialIndex,
       _animationDuration = animationDuration,
       _animationController = length < 2
           ? null
           : AnimationController.unbounded(
               value: initialIndex.toDouble(),
               vsync: vsync,
             );

  final int length;
  final Duration? _animationDuration;
  AnimationController? _animationController;

  int _index;
  int _previousIndex;
  int _indexIsChangingCount = 0;
  bool _disposed = false;

  int get index => _index;
  int get previousIndex => _previousIndex;
  bool get indexIsChanging => _indexIsChangingCount != 0;

  /// Continuous tab position animation (`0 .. length - 1`), or null when
  /// [length] is less than 2.
  Animation<double>? get animation => _animationController?.view;

  /// Fractional drag offset relative to [index], clamped to `[-1.0, 1.0]`.
  double get offset {
    final controller = _animationController;
    if (controller == null) return 0.0;
    return (controller.value - _index.toDouble()).clamp(-1.0, 1.0);
  }

  set offset(double value) {
    assert(length > 1);
    final clamped = value.clamp(-1.0, 1.0);
    final controller = _animationController;
    if (controller == null) return;
    final next = (_index.toDouble() + clamped).clamp(
      0.0,
      (length - 1).toDouble(),
    );
    if ((controller.value - next).abs() < 1e-6) return;
    controller.value = next;
  }

  set index(int value) {
    _changeIndex(value);
  }

  void animateTo(
    int value, {
    Duration? duration,
    Curve curve = Curves.easeOutCubic,
  }) {
    _changeIndex(
      value,
      duration: duration ?? _animationDuration ?? Duration.zero,
      curve: curve,
    );
  }

  void _changeIndex(int value, {Duration? duration, Curve? curve}) {
    if (_disposed || length == 0) return;
    assert(value >= 0 && value < length);
    if (value == _index && offset == 0.0) return;

    final controller = _animationController;
    if (controller == null) {
      _previousIndex = _index;
      _index = value;
      notifyListeners();
      return;
    }

    final target = value.toDouble();
    final effectiveDuration = duration ?? Duration.zero;
    if (effectiveDuration <= Duration.zero) {
      _previousIndex = _index;
      _index = value;
      controller.value = target;
      notifyListeners();
      return;
    }

    _previousIndex = _index;
    _index = value;
    _indexIsChangingCount += 1;
    notifyListeners();
    controller
        .animateTo(
          target,
          duration: effectiveDuration,
          curve: curve ?? Curves.easeOutCubic,
        )
        .whenCompleteOrCancel(() {
          if (_disposed) return;
          _indexIsChangingCount = math.max(0, _indexIsChangingCount - 1);
          notifyListeners();
        });
  }

  @override
  void dispose() {
    _disposed = true;
    _animationController?.dispose();
    _animationController = null;
    super.dispose();
  }
}

/// Pure-widgets replacement for Material `DefaultTabController`.
class DefaultParfaitTabController extends StatefulWidget {
  const DefaultParfaitTabController({
    super.key,
    required this.length,
    this.initialIndex = 0,
    this.animationDuration,
    required this.child,
  });

  final int length;
  final int initialIndex;
  final Duration? animationDuration;
  final Widget child;

  static ParfaitTabController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_DefaultParfaitTabControllerScope>()
      ?.controller;

  static ParfaitTabController of(BuildContext context) {
    final controller = maybeOf(context);
    assert(
      controller != null,
      'No DefaultParfaitTabController found in context',
    );
    return controller!;
  }

  @override
  State<DefaultParfaitTabController> createState() =>
      _DefaultParfaitTabControllerState();
}

class _DefaultParfaitTabControllerState
    extends State<DefaultParfaitTabController>
    with SingleTickerProviderStateMixin {
  late ParfaitTabController _controller;

  @override
  void initState() {
    super.initState();
    _controller = ParfaitTabController(
      length: widget.length,
      initialIndex: widget.initialIndex,
      animationDuration: widget.animationDuration,
      vsync: this,
    );
  }

  @override
  void didUpdateWidget(DefaultParfaitTabController oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.length != widget.length) {
      final clampedIndex = _controller.index
          .clamp(0, math.max(0, widget.length - 1))
          .toInt();
      _controller.dispose();
      _controller = ParfaitTabController(
        length: widget.length,
        initialIndex: clampedIndex,
        animationDuration: widget.animationDuration,
        vsync: this,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _DefaultParfaitTabControllerScope(
      controller: _controller,
      child: widget.child,
    );
  }
}

class _DefaultParfaitTabControllerScope extends InheritedWidget {
  const _DefaultParfaitTabControllerScope({
    required this.controller,
    required super.child,
  });

  final ParfaitTabController controller;

  @override
  bool updateShouldNotify(_DefaultParfaitTabControllerScope oldWidget) =>
      controller != oldWidget.controller;
}

/// Pure-widgets non-Material top-of-page tab bar (`0` `material_ui` imports).
///
/// Enforces Parfait's tab layout contract (`NAV-14`, `D3`, `H3`):
/// - Labels render at themed size with tabular figures, never shrunk.
/// - Equal-width slots when all fit (capped at [maxEqualSlotWidth] on wide
///   layouts), or smooth start-aligned horizontal scroll with wheel support
///   and zero-`saveLayer` [ParfaitEdgeFadeOverlay] when overflowing.
/// - Sliding rounded pill underline indicator driven directly by
///   [ParfaitTabController.animation].
class ParfaitTabBar extends StatefulWidget implements PreferredSizeWidget {
  const ParfaitTabBar({
    super.key,
    required this.labels,
    this.controller,
    this.onTap,
    this.labelWrapper,
    this.maxEqualSlotWidth,
    this.fadeColor,
  });

  final List<String> labels;
  final ParfaitTabController? controller;
  final ValueChanged<int>? onTap;
  final Widget Function(int index, Widget label)? labelWrapper;
  final double? maxEqualSlotWidth;
  final Color? fadeColor;

  static const double height = 46.0;
  static const double maxSlotWidth = 120.0;
  static const _labelPadding = EdgeInsets.symmetric(
    horizontal: ParfaitSpacing.md + ParfaitSpacing.xxs,
  );
  static const _compactScrollableLabelPadding = EdgeInsets.symmetric(
    horizontal: ParfaitSpacing.md,
  );
  static const double _compactScrollableBreakpoint = 420.0;
  static const _tabular = TextStyle(
    fontFeatures: [FontFeature.tabularFigures()],
  );

  @override
  Size get preferredSize => const Size.fromHeight(height);

  @override
  State<ParfaitTabBar> createState() => _ParfaitTabBarState();
}

class _ParfaitTabBarState extends State<ParfaitTabBar> {
  final _scrollController = ScrollController();
  List<GlobalKey> _tabKeys = const [];
  ParfaitTabController? _controller;
  int? _tracedIndex;
  bool _fadeStart = false;
  bool _fadeEnd = false;

  @override
  void initState() {
    super.initState();
    _syncKeys();
    _scrollController.addListener(_updateEdgeFades);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachController();
  }

  @override
  void didUpdateWidget(ParfaitTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.labels.length != widget.labels.length) {
      _syncKeys();
    }
    _attachController();
  }

  @override
  void dispose() {
    _controller?.removeListener(_onControllerChanged);
    _scrollController.removeListener(_updateEdgeFades);
    _scrollController.dispose();
    super.dispose();
  }

  void _syncKeys() {
    _tabKeys = List<GlobalKey>.generate(
      widget.labels.length,
      (_) => GlobalKey(),
      growable: false,
    );
  }

  void _attachController() {
    final next =
        widget.controller ?? DefaultParfaitTabController.maybeOf(context);
    if (identical(next, _controller)) return;
    _controller?.removeListener(_onControllerChanged);
    _controller = next;
    _controller?.addListener(_onControllerChanged);
    _tracedIndex = _controller?.index;
  }

  void _onControllerChanged() {
    final controller = _controller;
    if (controller == null) return;
    final index = controller.index;
    if (index != _tracedIndex) {
      _tracedIndex = index;
      _scrollTabIntoView(index);
    }
  }

  void _scrollTabIntoView(int index) {
    if (!_scrollController.hasClients ||
        index < 0 ||
        index >= _tabKeys.length) {
      return;
    }
    final tabContext = _tabKeys[index].currentContext;
    if (tabContext == null) return;
    final duration = MotionTokens.resolve(context, MotionTokens.spatial);
    unawaited(
      Scrollable.ensureVisible(
        tabContext,
        alignment: 0.5,
        duration: duration,
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _updateEdgeFades() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    final start = pos.extentBefore > 0.5;
    final end = pos.extentAfter > 0.5;
    if (start != _fadeStart || end != _fadeEnd) {
      setState(() {
        _fadeStart = start;
        _fadeEnd = end;
      });
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.maxScrollExtent <= position.minScrollExtent) return;
    final delta = event.scrollDelta.dx != 0
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    if (delta == 0) return;
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((target - position.pixels).abs() < 0.01) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (_scrollController.hasClients) _scrollController.jumpTo(target);
    });
  }

  void _handleTap(int index) {
    final controller = _controller;
    if (controller != null && index != controller.index) {
      final (duration, curve) = MotionTokens.springCurve(
        context,
        MotionSpring.spatialDefault,
      );
      controller.animateTo(index, duration: duration, curve: curve);
    }
    widget.onTap?.call(index);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.labels.isEmpty) {
      return const SizedBox(height: ParfaitTabBar.height);
    }
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final defaultStyle = DefaultTextStyle.of(context).style;
    final selectedStyle = defaultStyle
        .merge(theme.typography.titleSmall)
        .merge(ParfaitTabBar._tabular)
        .copyWith(fontWeight: FontWeight.w600, color: colors.accentText);
    final unselectedStyle = defaultStyle
        .merge(theme.typography.titleSmall)
        .merge(ParfaitTabBar._tabular)
        .copyWith(fontWeight: FontWeight.w500, color: colors.textSecondary);
    final measuredStyles = [
      LabelFit.paintedStyle(context, selectedStyle),
      LabelFit.paintedStyle(context, unselectedStyle),
    ];
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final controller = _controller;
    final anim = controller?.animation;

    return RepaintBoundary(
      child: SizedBox(
        height: ParfaitTabBar.height,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final labelWidths = <double>[];
            var widest = 0.0;
            for (final label in widget.labels) {
              var w = 0.0;
              for (final style in measuredStyles) {
                w = math.max(
                  w,
                  LabelFit.measureLabel(
                    label,
                    style,
                    textScaler,
                    textDirection,
                    locale: locale,
                  ),
                );
              }
              labelWidths.add(w);
              widest = math.max(widest, w);
            }

            final count = widget.labels.length;
            final fits =
                widest + ParfaitTabBar._labelPadding.horizontal <=
                constraints.maxWidth / count;
            final labelPadding =
                !fits &&
                    constraints.maxWidth <
                        ParfaitTabBar._compactScrollableBreakpoint
                ? ParfaitTabBar._compactScrollableLabelPadding
                : ParfaitTabBar._labelPadding;

            Widget buildRow(double? forcedWidth) {
              final slotWidths = <double>[
                if (fits)
                  for (var i = 0; i < count; i++)
                    (forcedWidth ?? constraints.maxWidth) / count
                else
                  for (var i = 0; i < count; i++)
                    labelWidths[i].ceilToDouble() +
                        2.0 +
                        labelPadding.horizontal,
              ];

              Widget buildStack() {
                return Stack(
                  alignment: Alignment.bottomLeft,
                  children: [
                    Row(
                      mainAxisSize: fits ? MainAxisSize.max : MainAxisSize.min,
                      children: [
                        for (var i = 0; i < count; i++)
                          _buildTabCell(
                            context: context,
                            index: i,
                            label: widget.labels[i],
                            animation: anim,
                            controller: controller,
                            width: fits ? null : slotWidths[i],
                            expanded: fits,
                            padding: labelPadding,
                            selectedStyle: selectedStyle,
                            unselectedStyle: unselectedStyle,
                            colors: colors,
                          ),
                      ],
                    ),
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _TabIndicatorPainter(
                            animation: anim,
                            controller: controller,
                            slotWidths: slotWidths,
                            labelWidths: labelWidths,
                            color: colors.accentGraphic,
                            rtl: textDirection == TextDirection.rtl,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              }

              if (controller != null) {
                // Rebuild cells only on discrete index changes; 120Hz swipe
                // updates run inside _TabIndicatorPainter and _TabLabelText.
                return ListenableBuilder(
                  listenable: controller,
                  builder: (_, _) => buildStack(),
                );
              }
              return buildStack();
            }

            if (!fits) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _updateEdgeFades();
              });
              return Listener(
                onPointerSignal: _handlePointerSignal,
                child: ParfaitEdgeFadeOverlay(
                  axis: Axis.horizontal,
                  fadeStart: _fadeStart,
                  fadeEnd: _fadeEnd,
                  fadeExtent: ParfaitSpacing.xxxl,
                  color: widget.fadeColor,
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsetsDirectional.only(
                      start: ParfaitSpacing.xs,
                    ),
                    child: buildRow(null),
                  ),
                ),
              );
            }

            final slot = math.max(
              widget.maxEqualSlotWidth ?? ParfaitTabBar.maxSlotWidth,
              (widest + ParfaitTabBar._labelPadding.horizontal).ceilToDouble(),
            );
            final cappedWidth = slot * count;
            final isWide = FormFactor.of(
              context,
            ).hasRail(MediaQuery.sizeOf(context).width);
            if ((!isWide && constraints.maxWidth < AppBreakpoints.medium) ||
                constraints.maxWidth <= cappedWidth) {
              return buildRow(constraints.maxWidth);
            }
            return Align(
              alignment: AlignmentDirectional.centerStart,
              child: SizedBox(width: cappedWidth, child: buildRow(cappedWidth)),
            );
          },
        ),
      ),
    );
  }

  Widget _buildTabCell({
    required BuildContext context,
    required int index,
    required String label,
    required Animation<double>? animation,
    required ParfaitTabController? controller,
    required double? width,
    required bool expanded,
    required EdgeInsets padding,
    required TextStyle selectedStyle,
    required TextStyle unselectedStyle,
    required ParfaitColorTokens colors,
  }) {
    final selected = (controller?.index ?? 0) == index;
    final l10n = context.maybeL10n;
    final semanticLabel = l10n == null
        ? label
        : '$label, ${l10n.tabLabel(index + 1, widget.labels.length)}';
    final text = _TabLabelText(
      label: label,
      index: index,
      selected: selected,
      animation: animation,
      selectedStyle: selectedStyle,
      unselectedStyle: unselectedStyle,
    );
    final wrapped = widget.labelWrapper?.call(index, text) ?? text;
    final cell = ParfaitTab(
      key: _tabKeys[index],
      child: ParfaitTappable(
        onTap: () => _handleTap(index),
        selected: selected,
        semanticLabel: semanticLabel,
        borderRadius: ParfaitShape.chip,
        hoverColor: colors.hoverOverlay,
        highlightColor: colors.pressOverlay,
        focusRingColor: colors.focusRing,
        child: SizedBox(
          width: width,
          height: ParfaitTabBar.height,
          child: Padding(
            padding: padding,
            child: Center(child: wrapped),
          ),
        ),
      ),
    );
    return expanded ? Expanded(child: cell) : cell;
  }
}

/// Interpolates a single tab's label style against [animation], skipping
/// rebuilds on swipe frames where this tab's proximity remains `0`.
class _TabLabelText extends StatefulWidget {
  const _TabLabelText({
    required this.label,
    required this.index,
    required this.selected,
    required this.animation,
    required this.selectedStyle,
    required this.unselectedStyle,
  });

  final String label;
  final int index;
  final bool selected;
  final Animation<double>? animation;
  final TextStyle selectedStyle;
  final TextStyle unselectedStyle;

  @override
  State<_TabLabelText> createState() => _TabLabelTextState();
}

class _TabLabelTextState extends State<_TabLabelText> {
  double _proximity = 0.0;

  double _computeProximity() => widget.animation == null
      ? (widget.selected ? 1.0 : 0.0)
      : (1.0 - (widget.animation!.value - widget.index).abs()).clamp(0.0, 1.0);

  void _onTick() {
    final next = _computeProximity();
    if (next == _proximity) return;
    _proximity = next;
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _proximity = _computeProximity();
    widget.animation?.addListener(_onTick);
  }

  @override
  void didUpdateWidget(covariant _TabLabelText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.animation, widget.animation)) {
      oldWidget.animation?.removeListener(_onTick);
      widget.animation?.addListener(_onTick);
    }
    _proximity = _computeProximity();
  }

  @override
  void dispose() {
    widget.animation?.removeListener(_onTick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Lerp color smoothly and snap fontWeight at midpoint to avoid variable-font
    // GlyphAtlas churn on every tab swipe frame.
    final sel = widget.selectedStyle, unsel = widget.unselectedStyle;
    final base = _proximity >= 0.5 ? sel : unsel;
    return Text(
      widget.label,
      style: _proximity <= 0.0 || _proximity >= 1.0
          ? base
          : base.copyWith(
              color: Color.lerp(unsel.color, sel.color, _proximity),
            ),
      softWrap: false,
      overflow: TextOverflow.fade,
    );
  }
}

/// One tab slot inside [ParfaitTabBar] (non-Material counterpart to `Tab`).
class ParfaitTab extends StatelessWidget {
  const ParfaitTab({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

class _TabIndicatorPainter extends CustomPainter {
  _TabIndicatorPainter({
    required this.animation,
    required this.controller,
    required this.slotWidths,
    required this.labelWidths,
    required this.color,
    required this.rtl,
  }) : super(repaint: animation ?? controller);

  final Animation<double>? animation;
  final ParfaitTabController? controller;
  final List<double> slotWidths;
  final List<double> labelWidths;
  final Color color;
  final bool rtl;
  final Paint _paint = Paint()..style = PaintingStyle.fill;

  static const _thickness = 3.0;
  static const _bottomInset = 4.0;

  double get _position =>
      animation?.value ?? controller?.index.toDouble() ?? 0.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (slotWidths.isEmpty) return;
    final clamped = _position.clamp(0.0, (slotWidths.length - 1).toDouble());
    final lo = clamped.floor();
    final hi = clamped.ceil();
    final t = clamped - lo;

    double centerOf(int index) {
      var x = 0.0;
      for (var i = 0; i < index; i++) {
        x += slotWidths[i];
      }
      final logicalCenter = x + slotWidths[index] / 2;
      return rtl ? size.width - logicalCenter : logicalCenter;
    }

    double widthOf(int i) =>
        math.min(labelWidths[i], slotWidths[i] - 12.0).clamp(16.0, 96.0);
    final center = centerOf(lo) + (centerOf(hi) - centerOf(lo)) * t;
    final width = widthOf(lo) + (widthOf(hi) - widthOf(lo)) * t;

    final rect = Rect.fromCenter(
      center: Offset(center, size.height - _bottomInset - _thickness / 2),
      width: width,
      height: _thickness,
    );
    _paint.color = color;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, ParfaitShape.pill.topLeft),
      _paint,
    );
  }

  @override
  bool shouldRepaint(_TabIndicatorPainter oldDelegate) =>
      !identical(oldDelegate.animation, animation) ||
      !identical(oldDelegate.controller, controller) ||
      oldDelegate.color != color ||
      oldDelegate.rtl != rtl ||
      (!identical(oldDelegate.slotWidths, slotWidths) &&
          !listEquals(oldDelegate.slotWidths, slotWidths)) ||
      (!identical(oldDelegate.labelWidths, labelWidths) &&
          !listEquals(oldDelegate.labelWidths, labelWidths));
}
