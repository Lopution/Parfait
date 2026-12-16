import 'dart:async' show unawaited;

import 'package:flutter/semantics.dart'
    show SemanticsService, SemanticsValidationResult;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../motion/motion_tokens.dart';
import '../overlays/parfait_context_menu_bar.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import '../tokens/parfait_typography.dart';

/// Scrolls to, focuses, and announces a form validation error while honoring
/// reduced motion (`MOTION-01`, `MOTION-02`).
// Reusable form-error helper wired by Wave 2 feature forms.
// ignore: unreachable_from_main
Future<void> revealFormError(
  BuildContext context, {
  GlobalKey? key,
  FocusNode? focusNode,
  String? announcement,
  double alignment = 0.25,
}) async {
  final target = key?.currentContext ?? focusNode?.context;
  if (target != null && target.mounted) {
    await Scrollable.ensureVisible(
      target,
      alignment: alignment,
      duration: MotionTokens.resolve(context, MotionTokens.spatial),
      curve: MotionTokens.spatialCurve,
    );
  }
  if (!context.mounted) return;
  if (focusNode != null &&
      focusNode.canRequestFocus &&
      focusNode.context != null) {
    focusNode.requestFocus();
  }
  if (announcement case final msg? when msg.isNotEmpty) {
    final view = View.maybeOf(context);
    if (view == null) return;
    await SemanticsService.sendAnnouncement(
      view,
      msg,
      Directionality.maybeOf(context) ?? TextDirection.ltr,
    );
  }
}

/// Reveals the first entry in [fields] with a non-empty `error`, returning
/// `true` when an invalid field was found.
// Reusable form-error helper wired by Wave 2 feature forms.
// ignore: unreachable_from_main
bool focusFirstFormError(
  BuildContext context,
  List<({GlobalKey? key, FocusNode? focusNode, String? error})> fields,
) {
  for (final (:key, :focusNode, :error) in fields) {
    if (error != null && error.isNotEmpty) {
      unawaited(
        revealFormError(
          context,
          key: key,
          focusNode: focusNode,
          announcement: error,
        ),
      );
      return true;
    }
  }
  return false;
}

/// Resolves standard [ContextMenuButtonItem] labels (which are `null` in
/// `material_ui`) while preserving custom non-null labels (such as Android
/// `ProcessText` items), converting them into pure-widget
/// [ParfaitContextMenuAction] entries.
List<ParfaitContextMenuAction> resolveParfaitContextMenuActions(
  BuildContext context,
  List<ContextMenuButtonItem> items,
) => [
  for (final item in items)
    if ((item.label ??
            AdaptiveTextSelectionToolbar.getButtonLabel(context, item))
        case final label when label.isNotEmpty)
      ParfaitContextMenuAction(label: label, onPressed: item.onPressed),
];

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
  final GlobalKey<FormFieldState<String>> _fieldKey = GlobalKey();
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
    widget.controller?.addListener(_onControllerChanged);
    _focused = _focusNode.hasFocus;
  }

  @override
  void didUpdateWidget(covariant ParfaitTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownFocusNode)?.removeListener(_onFocusChanged);
      if (widget.focusNode != null) {
        _ownFocusNode?.dispose();
        _ownFocusNode = null;
      }
      _focusNode.addListener(_onFocusChanged);
      _focused = _focusNode.hasFocus;
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_onControllerChanged);
      widget.controller?.addListener(_onControllerChanged);
      if (widget.controller case final ctrl?) {
        _ownController?.dispose();
        _ownController = null;
        final next = ctrl.text;
        if (_fieldKey.currentState?.value != next) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && widget.controller?.text == next) {
              _onControllerChanged();
            }
          });
        }
      }
    }
  }

  void _onControllerChanged() {
    final field = _fieldKey.currentState;
    final text = widget.controller?.text;
    if (field != null && text != null && field.value != text) {
      field.didChange(text);
    }
  }

  void _onFocusChanged() {
    final next = _focusNode.hasFocus;
    if (_focused != next && mounted) setState(() => _focused = next);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    widget.controller?.removeListener(_onControllerChanged);
    _ownFocusNode?.dispose();
    _ownController?.dispose();
    super.dispose();
  }

  Widget _buildContextMenu(BuildContext context, EditableTextState state) =>
      ParfaitContextMenuBar(
        primaryAnchor: state.contextMenuAnchors.primaryAnchor,
        secondaryAnchor: state.contextMenuAnchors.secondaryAnchor,
        actions: resolveParfaitContextMenuActions(
          context,
          state.contextMenuButtonItems,
        ),
      );

  Widget _buildFooter(
    ParfaitThemeData theme, {
    required String? error,
    required TextEditingController? controller,
  }) {
    final colors = theme.colors;
    final bodySmall = theme.typography.bodySmall;
    final maxLen = widget.maxLength;
    final lead = error != null && error.isNotEmpty
        ? Semantics(
            container: true,
            liveRegion: true,
            child: Text(error, style: bodySmall.copyWith(color: colors.danger)),
          )
        : widget.helperText != null
        ? Text(
            widget.helperText!,
            style: bodySmall.copyWith(color: colors.textSecondary),
          )
        : const SizedBox.shrink();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: ParfaitSpacing.sm,
      children: [
        Expanded(child: lead),
        if (maxLen != null)
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller!,
            builder: (_, value, _) {
              final count = value.text.characters.length;
              final fg = count > maxLen ? colors.danger : colors.textSecondary;
              return Text(
                '$count / $maxLen',
                style: ParfaitTypography.tabular(bodySmall.copyWith(color: fg)),
              );
            },
          ),
      ],
    );
  }

  Widget _buildField(BuildContext context, FormFieldState<String>? fieldState) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final surfaceColor =
        widget.fillColor ??
        (widget.borderless
            ? const Color(0x00000000)
            : SurfaceScope.resolveSurface(context, level: SurfaceLevel.inset));
    final effectiveError = widget.errorText ?? fieldState?.errorText;
    final showError = effectiveError != null && effectiveError.isNotEmpty;
    final controller = _effectiveController;
    final border = widget.borderless
        ? BorderSide.none
        : showError
        ? BorderSide(color: colors.danger, width: 1.5)
        : _focused
        ? BorderSide(color: colors.focusRing, width: 1.5)
        : BorderSide(color: colors.divider);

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
          decoration: InputDecoration(
            isDense: true,
            border: InputBorder.none,
            filled: false,
            contentPadding:
                widget.contentPadding ??
                EdgeInsets.symmetric(
                  horizontal: ParfaitSpacing.md,
                  vertical: widget.dense
                      ? ParfaitSpacing.sm
                      : ParfaitSpacing.md,
                ),
            hintText: widget.hintText,
            hintMaxLines: widget.hintMaxLines,
            hintStyle: theme.typography.bodyLarge.copyWith(
              color: colors.textTertiary,
            ),
            counterText: '',
            errorStyle: const TextStyle(height: 0.01, fontSize: 0.01),
          ),
          keyboardType: widget.keyboardType,
          textInputAction: widget.textInputAction,
          textCapitalization: widget.textCapitalization,
          style: (widget.style ?? theme.typography.bodyLarge).copyWith(
            color: widget.enabled ? colors.textPrimary : colors.textTertiary,
          ),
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

    Widget? affix(Widget? child, bool start) => child == null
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
          shape: ParfaitShape.superellipse(widget.borderRadius, side: border),
        ),
        child: Row(
          children: [
            ?affix(widget.prefix, true),
            Expanded(child: editable),
            ?affix(widget.suffix, false),
          ],
        ),
      ),
    );

    final showFooter =
        showError || widget.helperText != null || widget.maxLength != null;
    if (widget.labelText == null && !showFooter) return shell;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: ParfaitSpacing.xs,
      children: [
        if (widget.labelText case final label?)
          ExcludeSemantics(
            child: Text(
              label,
              style: theme.typography.labelLarge.copyWith(
                color: showError ? colors.danger : colors.textSecondary,
              ),
            ),
          ),
        shell,
        if (showFooter)
          _buildFooter(theme, error: effectiveError, controller: controller),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.validator != null || widget.initialValue != null) {
      return FormField<String>(
        key: _fieldKey,
        initialValue: widget.controller?.text ?? widget.initialValue ?? '',
        validator: widget.validator == null
            ? null
            : (v) => widget.validator!(widget.controller?.text ?? v),
        autovalidateMode: widget.autovalidateMode,
        enabled: widget.enabled,
        builder: (state) => _buildField(context, state),
      );
    }
    return _buildField(context, null);
  }
}
