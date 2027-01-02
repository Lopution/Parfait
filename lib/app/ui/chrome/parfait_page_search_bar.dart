import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../../l10n/context.dart';
import '../../icons/app_icons.dart';
import '../../icons/ui_icons.dart';
import '../../layout/form_factor.dart';
import '../../navigation/route_animation.dart' show RouteAnimationScope;
import '../controls/parfait_button.dart';
import '../controls/parfait_text_field.dart';
import '../glass/liquid_glass_surface.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import '../../motion/hero_chrome.dart' show DirectOpacity;

/// Intent triggered by `Ctrl+F` / `Cmd+F` on wide desktop layouts to focus the
/// page's [ParfaitPageSearchBar] and select its existing query.
class _FocusPageSearchIntent extends Intent {
  const _FocusPageSearchIntent();
}

/// Bottom-docked floating search pill on compact mobile screens and compact
/// top-right search pill with `Ctrl/Cmd+F` support on wide/desktop layouts.
///
/// Named distinctly from desktop global [DockedSearchPanel].
class ParfaitPageSearchBar extends StatefulWidget {
  const ParfaitPageSearchBar({
    super.key,
    required this.controller,
    this.focusNode,
    this.hintText,
    this.onChanged,
    this.onSubmitted,
    this.onClear,
    this.dockTopRight = false,
    this.searchInBar = false,
    this.autofocus = false,
    this.maxWidth = 280.0,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String? hintText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onClear;

  /// When true (or when rendered inside a desktop top header), renders compact
  /// inline styling without floating outer shadow margins.
  final bool dockTopRight;

  /// Opt-in flag for pages that already host a bottom bar so the search pill
  /// sits flush inside that bar rather than floating over the viewport.
  final bool searchInBar;

  final bool autofocus;
  final double maxWidth;

  /// Wraps a page subtree to bind `Ctrl/Cmd+F` to [focusNode] and select any
  /// existing text in [controller].
  static Widget shortcutHost({
    required BuildContext context,
    required FocusNode focusNode,
    required TextEditingController controller,
    required Widget child,
  }) {
    final isMac = FormFactor.targetPlatformOf(context) == TargetPlatform.macOS;
    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.keyF, control: !isMac, meta: isMac):
            const _FocusPageSearchIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _FocusPageSearchIntent: CallbackAction<_FocusPageSearchIntent>(
            onInvoke: (_) {
              focusNode.requestFocus();
              if (controller.text.isNotEmpty) {
                controller.selection = TextSelection(
                  baseOffset: 0,
                  extentOffset: controller.text.length,
                );
              }
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: FormFactor.of(context) == FormFactor.pc,
          canRequestFocus: true,
          child: child,
        ),
      ),
    );
  }

  @override
  State<ParfaitPageSearchBar> createState() => _ParfaitPageSearchBarState();
}

class _ParfaitPageSearchBarState extends State<ParfaitPageSearchBar> {
  FocusNode? _ownedFocus;
  Animation<double>? _routeAnimation;
  bool _fieldActivated = false;

  FocusNode get _focusNode => widget.focusNode ?? (_ownedFocus ??= FocusNode());

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onStateChanged);
    _focusNode.addListener(_onStateChanged);
  }

  void _detachRouteAnimation() {
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    _routeAnimation = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_fieldActivated ||
        widget.autofocus ||
        widget.controller.text.isNotEmpty) {
      _fieldActivated = true;
      _detachRouteAnimation();
      return;
    }
    final next = RouteAnimationScope.maybeAnimationOf(context);
    if (next == null || next.isCompleted) {
      _fieldActivated = true;
      _detachRouteAnimation();
      return;
    }
    if (identical(next, _routeAnimation)) return;
    _detachRouteAnimation();
    _routeAnimation = next..addStatusListener(_onRouteStatus);
  }

  void _onRouteStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _detachRouteAnimation();
    if (mounted && !_fieldActivated) setState(() => _fieldActivated = true);
  }

  @override
  void didUpdateWidget(ParfaitPageSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onStateChanged);
      widget.controller.addListener(_onStateChanged);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedFocus)?.removeListener(_onStateChanged);
      _focusNode.addListener(_onStateChanged);
    }
  }

  @override
  void dispose() {
    _detachRouteAnimation();
    widget.controller.removeListener(_onStateChanged);
    _focusNode.removeListener(_onStateChanged);
    _ownedFocus?.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    if (!_fieldActivated && _focusNode.hasFocus) {
      // Handoff from placeholder Focus to EditableText: unfocus first so the
      // mounted EditableText receives a false -> true focus transition and
      // opens its TextInputConnection cleanly (e.g. Ctrl/Cmd+F mid-push).
      _activateAndFocus(reacquireFocus: true);
      return;
    }
    if (widget.controller.text.isNotEmpty && !_fieldActivated) {
      _fieldActivated = true;
      _detachRouteAnimation();
    }
    if (mounted) setState(() {});
  }

  void _activateAndFocus({bool reacquireFocus = false}) {
    _detachRouteAnimation();
    final changed = !_fieldActivated;
    _fieldActivated = true;
    if (reacquireFocus && _focusNode.hasFocus) _focusNode.unfocus();
    if (changed && mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_focusNode.hasFocus) _focusNode.requestFocus();
    });
  }

  void _handleClear({bool keepFocus = false}) {
    widget.controller.clear();
    widget.onChanged?.call('');
    widget.onClear?.call();
    if (!keepFocus) _focusNode.unfocus();
  }

  Widget _buildSearchRow(
    BuildContext context, {
    required bool compact,
    required bool hasText,
    required bool focused,
  }) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final l10n = context.maybeL10n;
    final hint = widget.hintText ?? l10n?.pageSearchHint ?? 'Search';
    final pad = EdgeInsets.symmetric(
      vertical: compact ? ParfaitSpacing.sm : ParfaitSpacing.md,
    );
    final mountField =
        _fieldActivated || widget.autofocus || hasText || focused;
    return Row(
      children: [
        Icon(
          AppIcons.search,
          size: compact ? 18 : 19,
          color: focused ? colors.accentGraphic : colors.textTertiary,
        ),
        const SizedBox(width: ParfaitSpacing.sm),
        Expanded(
          child: mountField
              ? ParfaitTextField(
                  controller: widget.controller,
                  focusNode: _focusNode,
                  hintText: hint,
                  borderless: true,
                  dense: true,
                  contentPadding: pad,
                  autofocus: widget.autofocus,
                  textInputAction: TextInputAction.search,
                  onChanged: widget.onChanged,
                  onSubmitted: widget.onSubmitted,
                )
              : Focus(
                  focusNode: _focusNode,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _activateAndFocus,
                    child: Padding(
                      padding: pad,
                      child: Text(
                        hint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.bodyLarge.copyWith(
                          color: colors.textTertiary,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        IgnorePointer(
          ignoring: !hasText,
          child: ExcludeSemantics(
            excluding: !hasText,
            child: DirectOpacity(
              opacity: hasText ? 1.0 : 0.0,
              child: ParfaitButton.iconCircle(
                icon: UiIcons.close,
                tooltip: l10n?.clearSearchTooltip ?? 'Clear search',
                diameter: compact ? 32 : 34,
                iconSize: 16,
                onPressed: hasText ? () => _handleClear(keepFocus: true) : null,
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final hasText = widget.controller.text.isNotEmpty;
    final focused = _focusNode.hasFocus;

    if (widget.dockTopRight) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxWidth, minHeight: 38),
        child: ParfaitSurface(
          color: SurfaceScope.resolveSurface(
            context,
            level: SurfaceLevel.inset,
          ),
          borderRadius: ParfaitShape.pill,
          borderSide: BorderSide(
            color: focused ? colors.focusRing : colors.divider,
          ),
          padding: const EdgeInsetsDirectional.only(
            start: ParfaitSpacing.md,
            end: ParfaitSpacing.xs,
          ),
          child: _buildSearchRow(
            context,
            compact: true,
            hasText: hasText,
            focused: focused,
          ),
        ),
      );
    }

    final pillContent = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          start: ParfaitSpacing.lg,
          end: ParfaitSpacing.xs,
        ),
        child: _buildSearchRow(
          context,
          compact: false,
          hasText: hasText,
          focused: focused,
        ),
      ),
    );

    final borderSide = BorderSide(
      color: focused
          ? colors.focusRing
          : (widget.searchInBar ? colors.divider : colors.specularBorder),
      width: focused ? 1.5 : 1.0,
    );
    final isGlass =
        !widget.searchInBar &&
        LiquidGlassSurface.resolveEffectiveMode(context) !=
            GlassMaterialMode.none;
    final Widget pill = widget.searchInBar
        ? ParfaitSurface(
            color: SurfaceScope.resolveSurface(
              context,
              level: SurfaceLevel.inset,
            ),
            borderRadius: ParfaitShape.pill,
            borderSide: borderSide,
            shadows: ParfaitElevation.none,
            child: pillContent,
          )
        : ParfaitGlassInteractive(
            enabled: isGlass,
            child: pillContent,
            builder: (_, pressed, child) => LiquidGlassSurface(
              borderRadius: ParfaitShape.pill,
              style: LiquidGlassStyle.pill(colors),
              opaqueColor: SurfaceScope.resolveSurface(
                context,
                level: SurfaceLevel.floating,
              ),
              borderSide: borderSide,
              shadows: isGlass
                  ? ParfaitElevation.none
                  : (theme.isDark
                        ? ParfaitElevation.floatingDark
                        : ParfaitElevation.floatingLight),
              pressed: pressed,
              child: child!,
            ),
          );

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: widget.searchInBar ? 0.0 : ParfaitSpacing.lg,
      ),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: pill,
        ),
      ),
    );
  }
}
