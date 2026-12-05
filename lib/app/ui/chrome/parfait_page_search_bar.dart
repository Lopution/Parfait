import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/context.dart';
import '../../icons/app_icons.dart';
import '../../icons/ui_icons.dart';
import '../../layout/app_breakpoints.dart';
import '../../layout/form_factor.dart';
import '../controls/parfait_button.dart';
import '../controls/parfait_text_field.dart';
import '../glass/liquid_glass_surface.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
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

  /// Whether [context] should dock secondary page search in the top-right bar
  /// instead of a mobile floating bottom pill.
  static bool useDesktopDock(BuildContext context) =>
      MediaQuery.widthOf(context) >= AppBreakpoints.medium;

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
        child: Focus(autofocus: true, canRequestFocus: true, child: child),
      ),
    );
  }

  @override
  State<ParfaitPageSearchBar> createState() => _ParfaitPageSearchBarState();
}

class _ParfaitPageSearchBarState extends State<ParfaitPageSearchBar> {
  FocusNode? _ownedFocus;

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
    super.dispose();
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

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final l10n = context.maybeL10n;
    final hint = widget.hintText ?? l10n?.pageSearchHint ?? 'Search';
    final clearTip = l10n?.clearSearchTooltip ?? 'Clear search';
    final hasText = widget.controller.text.isNotEmpty;
    final focused = _focusNode.hasFocus;

    if (widget.dockTopRight) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxWidth, minHeight: 38),
        child: ParfaitSurface(
          color: colors.surfaces.inset,
          borderRadius: ParfaitShape.pill,
          borderSide: BorderSide(
            color: focused ? colors.focusRing : colors.divider,
          ),
          padding: EdgeInsetsDirectional.only(
            start: ParfaitSpacing.md,
            end: hasText ? ParfaitSpacing.xs : ParfaitSpacing.md,
          ),
          child: Row(
            children: [
              Icon(
                AppIcons.search,
                size: 18,
                color: focused ? colors.accentGraphic : colors.textTertiary,
              ),
              const SizedBox(width: ParfaitSpacing.sm),
              Expanded(
                child: ParfaitTextField(
                  controller: widget.controller,
                  focusNode: _focusNode,
                  hintText: hint,
                  borderless: true,
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    vertical: ParfaitSpacing.sm,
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
                  tooltip: clearTip,
                  diameter: 32,
                  iconSize: 16,
                  onPressed: () => _handleClear(keepFocus: true),
                ),
              ),
            ],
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
        child: Row(
          children: [
            Icon(
              AppIcons.search,
              size: 19,
              color: focused ? colors.accentGraphic : colors.textTertiary,
            ),
            const SizedBox(width: ParfaitSpacing.sm),
            Expanded(
              child: ParfaitTextField(
                controller: widget.controller,
                focusNode: _focusNode,
                hintText: hint,
                borderless: true,
                dense: true,
                contentPadding: const EdgeInsets.symmetric(
                  vertical: ParfaitSpacing.md,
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
                tooltip: clearTip,
                diameter: 34,
                iconSize: 16,
                onPressed: () => _handleClear(keepFocus: true),
              ),
            ),
          ],
        ),
      ),
    );

    final borderSide = BorderSide(
      color: focused
          ? colors.focusRing
          : (widget.searchInBar ? colors.divider : colors.specularBorder),
      width: focused ? 1.5 : 1.0,
    );
    final Widget pill = widget.searchInBar
        ? ParfaitSurface(
            color: colors.surfaces.inset,
            borderRadius: ParfaitShape.pill,
            borderSide: borderSide,
            shadows: ParfaitElevation.none,
            child: pillContent,
          )
        : LiquidGlassSurface(
            borderRadius: ParfaitShape.pill,
            opaqueColor: colors.surfaces.floating,
            borderSide: borderSide,
            shadows: theme.isDark
                ? ParfaitElevation.floatingDark
                : ParfaitElevation.floatingLight,
            child: pillContent,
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
