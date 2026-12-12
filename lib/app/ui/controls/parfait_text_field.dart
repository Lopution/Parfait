import 'package:flutter/semantics.dart' show SemanticsValidationResult;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../motion/motion_tokens.dart';
import '../overlays/parfait_context_menu_bar.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import '../tokens/parfait_typography.dart';

/// Resolves standard [ContextMenuButtonItem] labels (which are `null` in
/// `material_ui`) while preserving custom non-null labels (such as Android
/// `ProcessText` items), converting them into pure-widget
/// [ParfaitContextMenuAction] entries.
List<ParfaitContextMenuAction> resolveParfaitContextMenuActions(
  BuildContext context,
  List<ContextMenuButtonItem> items,
) {
  final actions = <ParfaitContextMenuAction>[];
  for (final item in items) {
    final label =
        item.label ??
        AdaptiveTextSelectionToolbar.getButtonLabel(context, item);
    if (label.isEmpty) continue;
    actions.add(
      ParfaitContextMenuAction(label: label, onPressed: item.onPressed),
    );
  }
  return actions;
}

/// Terminal Level-2 input host (#3 of the 5 allowed `material_ui` files).
///
/// Wraps [TextField] / [TextFormField] inside a transparent [Material] (safe
/// without an ancestor [Scaffold]) and a non-Material [ParfaitSurface] inset
/// container with animated focus/error border rings and pure-widget
/// [ParfaitContextMenuBar].
class ParfaitTextField extends StatefulWidget {
  const ParfaitTextField({
    super.key,
    this.controller,
    this.focusNode,
    this.initialValue,
    this.labelText,
    this.hintText,
    this.hintMaxLines,
    this.helperText,
    this.errorText,
    this.prefix,
    this.suffix,
    this.keyboardType,
    this.textInputAction,
    this.textCapitalization = TextCapitalization.none,
    this.style,
    this.textAlign = TextAlign.start,
    this.autofocus = false,
    this.readOnly = false,
    this.obscureText = false,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.enabled = true,
    this.maxLines = 1,
    this.minLines,
    this.maxLength,
    this.expands = false,
    this.inputFormatters,
    this.onChanged,
    this.onSubmitted,
    this.onTap,
    this.validator,
    this.autovalidateMode,
    this.autofillHints,
    this.contentPadding,
    this.borderRadius = ParfaitShape.control,
    this.dense = false,
    this.borderless = false,
    this.fillColor,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? initialValue;
  final String? labelText;
  final String? hintText;
  final int? hintMaxLines;
  final String? helperText;
  final String? errorText;
  final Widget? prefix;
  final Widget? suffix;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextCapitalization textCapitalization;
  final TextStyle? style;
  final TextAlign textAlign;
  final bool autofocus;
  final bool readOnly;
  final bool obscureText;
  final bool autocorrect;
  final bool enableSuggestions;
  final bool enabled;
  final int? maxLines;
  final int? minLines;
  final int? maxLength;
  final bool expands;
  final List<TextInputFormatter>? inputFormatters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onTap;
  final FormFieldValidator<String>? validator;
  final AutovalidateMode? autovalidateMode;
  final Iterable<String>? autofillHints;
  final EdgeInsetsGeometry? contentPadding;
  final BorderRadiusGeometry borderRadius;
  final bool dense;
  final bool borderless;
  final Color? fillColor;

  @override
  State<ParfaitTextField> createState() => _ParfaitTextFieldState();
}

class _ParfaitTextFieldState extends State<ParfaitTextField> {
  final GlobalKey _shellKey = GlobalKey();
  FocusNode? _ownFocusNode;
  TextEditingController? _ownController;
  bool _focused = false;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownFocusNode ??= FocusNode());

  TextEditingController? get _effectiveController {
    if (widget.controller != null) return widget.controller;
    if (widget.initialValue != null || widget.maxLength != null) {
      return _ownController ??= TextEditingController(
        text: widget.initialValue ?? '',
      );
    }
    return _ownController;
  }

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
    _focused = _focusNode.hasFocus;
  }

  @override
  void didUpdateWidget(covariant ParfaitTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownFocusNode)?.removeListener(_onFocusChanged);
      if (widget.focusNode != null && _ownFocusNode != null) {
        _ownFocusNode!.dispose();
        _ownFocusNode = null;
      }
      _focusNode.addListener(_onFocusChanged);
      _focused = _focusNode.hasFocus;
    }
    if (widget.controller != null && _ownController != null) {
      _ownController!.dispose();
      _ownController = null;
    }
  }

  void _onFocusChanged() {
    final next = _focusNode.hasFocus;
    if (_focused != next && mounted) {
      setState(() => _focused = next);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    _ownFocusNode?.dispose();
    _ownController?.dispose();
    super.dispose();
  }

  Widget _buildContextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    final anchors = editableTextState.contextMenuAnchors;
    return ParfaitContextMenuBar(
      primaryAnchor: anchors.primaryAnchor,
      secondaryAnchor: anchors.secondaryAnchor,
      actions: resolveParfaitContextMenuActions(
        context,
        editableTextState.contextMenuButtonItems,
      ),
    );
  }

  Widget _buildFooter(
    ParfaitThemeData theme, {
    required String? error,
    required TextEditingController? controller,
  }) {
    final colors = theme.colors;
    final showError = error != null && error.isNotEmpty;
    final hasCounter = widget.maxLength != null;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: showError
              ? Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(
                    error,
                    style: theme.typography.bodySmall.copyWith(
                      color: colors.danger,
                    ),
                  ),
                )
              : widget.helperText != null
              ? Text(
                  widget.helperText!,
                  style: theme.typography.bodySmall.copyWith(
                    color: colors.textSecondary,
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (hasCounter) ...[
          const SizedBox(width: ParfaitSpacing.sm),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller!,
            builder: (_, value, _) {
              final count = value.text.characters.length;
              return Text(
                '$count / ${widget.maxLength}',
                style: ParfaitTypography.tabular(
                  theme.typography.bodySmall.copyWith(
                    color: count > widget.maxLength!
                        ? colors.danger
                        : colors.textSecondary,
                  ),
                ),
              );
            },
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final hasError = widget.errorText != null && widget.errorText!.isNotEmpty;
    final surfaceColor =
        widget.fillColor ??
        (widget.borderless
            ? const Color(0x00000000)
            : SurfaceScope.resolveSurface(context, level: SurfaceLevel.inset));
    final borderSide = hasError
        ? BorderSide(color: colors.danger, width: 1.5)
        : _focused
        ? BorderSide(color: colors.focusRing, width: 1.5)
        : BorderSide(color: colors.divider);

    final effectiveStyle = (widget.style ?? theme.typography.bodyLarge)
        .copyWith(
          color: widget.enabled ? colors.textPrimary : colors.textTertiary,
        );
    final hintStyle = theme.typography.bodyLarge.copyWith(
      color: colors.textTertiary,
    );
    final innerPadding =
        widget.contentPadding ??
        EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.md,
          vertical: widget.dense ? ParfaitSpacing.sm : ParfaitSpacing.md,
        );

    final decoration = InputDecoration(
      isDense: true,
      border: InputBorder.none,
      filled: false,
      contentPadding: innerPadding,
      hintText: widget.hintText,
      hintMaxLines: widget.hintMaxLines,
      hintStyle: hintStyle,
      counterText: '',
      errorStyle: const TextStyle(height: 0.01, fontSize: 0.01),
    );

    Widget buildField(FormFieldState<String>? fieldState) {
      final effectiveError = widget.errorText ?? fieldState?.errorText;
      final showError = effectiveError != null && effectiveError.isNotEmpty;
      final hasCounter = widget.maxLength != null;
      final controller = _effectiveController;
      final effectiveBorder = widget.borderless
          ? BorderSide.none
          : showError
          ? BorderSide(color: colors.danger, width: 1.5)
          : borderSide;

      final editable = Semantics(
        container: true,
        label: widget.labelText,
        validationResult: showError
            ? SemanticsValidationResult.invalid
            : SemanticsValidationResult.none,
        child: Material(
          type: MaterialType.transparency,
          child: TextField(
            controller: controller,
            focusNode: _focusNode,
            decoration: decoration,
            keyboardType: widget.keyboardType,
            textInputAction: widget.textInputAction,
            textCapitalization: widget.textCapitalization,
            style: effectiveStyle,
            textAlign: widget.textAlign,
            autofocus: widget.autofocus,
            readOnly: widget.readOnly,
            obscureText: widget.obscureText,
            autocorrect: widget.autocorrect,
            enableSuggestions: widget.enableSuggestions,
            enabled: widget.enabled,
            maxLines: widget.obscureText ? 1 : widget.maxLines,
            minLines: widget.minLines,
            maxLength: widget.maxLength,
            expands: widget.expands,
            inputFormatters: widget.inputFormatters,
            autofillHints: widget.autofillHints,
            cursorColor: colors.accentGraphic,
            onChanged: (value) {
              fieldState?.didChange(value);
              widget.onChanged?.call(value);
            },
            onSubmitted: widget.onSubmitted,
            onTap: widget.onTap,
            contextMenuBuilder: _buildContextMenu,
          ),
        ),
      );

      Widget? affix(Widget? child, {required bool start}) => child == null
          ? null
          : Padding(
              padding: start
                  ? const EdgeInsetsDirectional.only(start: ParfaitSpacing.md)
                  : const EdgeInsetsDirectional.only(end: ParfaitSpacing.sm),
              child: IconTheme.merge(
                data: IconThemeData(color: colors.textSecondary, size: 18),
                child: child,
              ),
            );

      final shell = KeyedSubtree(
        key: _shellKey,
        child: AnimatedContainer(
          duration: MotionTokens.resolve(context, MotionTokens.stateFade),
          curve: MotionTokens.stateFadeCurve,
          decoration: ShapeDecoration(
            color: widget.enabled
                ? surfaceColor
                : surfaceColor.withValues(alpha: 0.55),
            shape: ParfaitShape.superellipse(
              widget.borderRadius,
              side: effectiveBorder,
            ),
          ),
          child: Row(
            children: [
              ?affix(widget.prefix, start: true),
              Expanded(child: editable),
              ?affix(widget.suffix, start: false),
            ],
          ),
        ),
      );

      final showFooter = showError || widget.helperText != null || hasCounter;
      if (widget.labelText == null && !showFooter) {
        return shell;
      }

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.labelText != null) ...[
            ExcludeSemantics(
              child: Text(
                widget.labelText!,
                style: theme.typography.labelLarge.copyWith(
                  color: showError ? colors.danger : colors.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: ParfaitSpacing.xs),
          ],
          shell,
          if (showFooter) ...[
            const SizedBox(height: ParfaitSpacing.xs),
            _buildFooter(theme, error: effectiveError, controller: controller),
          ],
        ],
      );
    }

    if (widget.validator != null || widget.initialValue != null) {
      return FormField<String>(
        initialValue: widget.controller?.text ?? widget.initialValue ?? '',
        validator: widget.validator,
        autovalidateMode: widget.autovalidateMode,
        enabled: widget.enabled,
        builder: buildField,
      );
    }
    return buildField(null);
  }
}
