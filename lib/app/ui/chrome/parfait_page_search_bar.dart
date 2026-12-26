import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../../l10n/context.dart';
import '../../icons/app_icons.dart';
import '../../icons/ui_icons.dart';
import '../../layout/form_factor.dart';
import '../controls/parfait_button.dart';
import '../controls/parfait_text_field.dart';
import '../glass/liquid_glass_surface.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_top_bar.dart' show BarItemPresence;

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
  final _glassPointer = ValueNotifier<int?>(null);

  FocusNode get _focusNode => widget.focusNode ?? (_ownedFocus ??= FocusNode());

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onStateChanged);
    _focusNode.addListener(_onStateChanged);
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
    widget.controller.removeListener(_onStateChanged);
    _focusNode.removeListener(_onStateChanged);
    _ownedFocus?.dispose();
    _glassPointer.dispose();
    super.dispose();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_glassPointer.value == null && event.buttons & kPrimaryButton != 0) {
      _glassPointer.value = event.pointer;
    }
  }

  void _handlePointerEnd(PointerEvent event) {
    if (event.pointer == _glassPointer.value) {
      _glassPointer.value = null;
    }
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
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
    final colors = ParfaitTheme.colorsOf(context);
    final l10n = context.maybeL10n;
    return Row(
      children: [
        Icon(
          AppIcons.search,
          size: compact ? 18 : 19,
          color: focused ? colors.accentGraphic : colors.textTertiary,
        ),
        const SizedBox(width: ParfaitSpacing.sm),
        Expanded(
          child: ParfaitTextField(
            controller: widget.controller,
            focusNode: _focusNode,
            hintText: widget.hintText ?? l10n?.pageSearchHint ?? 'Search',
            borderless: true,
            dense: true,
            contentPadding: EdgeInsets.symmetric(
              vertical: compact ? ParfaitSpacing.sm : ParfaitSpacing.md,
            ),
            autofocus: widget.autofocus,
            textInputAction: TextInputAction.search,
            onChanged: widget.onChanged,
            onSubmitted: widget.onSubmitted,
          ),
        ),
        BarItemPresence(
          visible: hasText,
          child: ParfaitButton.iconCircle(
            icon: UiIcons.close,
            tooltip: l10n?.clearSearchTooltip ?? 'Clear search',
            diameter: compact ? 32 : 34,
            iconSize: 16,
            onPressed: () => _handleClear(keepFocus: true),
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
          padding: EdgeInsetsDirectional.only(
            start: ParfaitSpacing.md,
            end: hasText ? ParfaitSpacing.xs : ParfaitSpacing.md,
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
        padding: EdgeInsetsDirectional.only(
          start: ParfaitSpacing.lg,
          end: hasText ? ParfaitSpacing.xs : ParfaitSpacing.lg,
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
        : ElasticPress(
            enabled: isGlass,
            child: Listener(
              onPointerDown: isGlass ? _handlePointerDown : null,
              onPointerUp: isGlass ? _handlePointerEnd : null,
              onPointerCancel: isGlass ? _handlePointerEnd : null,
              child: ValueListenableBuilder<int?>(
                valueListenable: _glassPointer,
                child: pillContent,
                builder: (_, pointer, child) => LiquidGlassSurface(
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
                  pressed: isGlass && pointer != null,
                  child: child!,
                ),
              ),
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
