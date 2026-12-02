import 'package:material_ui/material_ui.dart';
import 'package:smooth_sheets/smooth_sheets.dart';

import '../theme/func_semantic_tokens.dart';
import 'motion_tokens.dart';

Widget _transparentSheetDecoration(BuildContext _, Widget child) =>
    Material(type: MaterialType.transparency, child: child);

Widget _clampingSheetScroll(BuildContext context, Widget child) =>
    ScrollConfiguration(
      behavior: ScrollConfiguration.of(
        context,
      ).copyWith(physics: const ClampingScrollPhysics()),
      child: child,
    );

BorderSide _sheetOverlayBorder(BuildContext context) {
  final theme = Theme.of(context);
  final hairline =
      theme.extension<FuncSemanticTokens>()?.neutralHairline ??
      theme.colorScheme.outlineVariant;
  return BorderSide(color: hairline);
}

/// Shared modal bottom sheet surface powered by `smooth_sheets`' [Sheet].
class AppBottomSheet extends StatelessWidget {
  const AppBottomSheet({
    super.key,
    required this.builder,
    this.backgroundColor,
    this.isScrollControlled = false,
    this.showDragHandle = false,
  });

  final WidgetBuilder builder;
  final Color? backgroundColor;
  final bool isScrollControlled;
  final bool showDragHandle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sheetTheme = theme.bottomSheetTheme;
    final dark = theme.brightness == Brightness.dark;
    final resolvedBg =
        backgroundColor ??
        sheetTheme.modalBackgroundColor ??
        sheetTheme.backgroundColor ??
        (dark
            ? theme.colorScheme.surfaceContainerHigh
            : theme.colorScheme.surfaceContainerLowest);
    final floating = resolvedBg.a != 0;
    final decoration = !floating
        ? const SheetDecorationBuilder(
            size: SheetSize.fit,
            builder: _transparentSheetDecoration,
          )
        : MaterialSheetDecoration(
            size: SheetSize.fit,
            color: resolvedBg,
            shadowColor: sheetTheme.shadowColor ?? theme.colorScheme.shadow,
            elevation: sheetTheme.modalElevation ?? 6,
            shape:
                sheetTheme.shape ??
                RoundedSuperellipseBorder(
                  borderRadius: FuncShape.sheetFloating,
                  side: _sheetOverlayBorder(context),
                ),
            clipBehavior: Clip.antiAlias,
          );

    Widget content = _clampingSheetScroll(context, builder(context));
    if (floating) {
      content = MediaQuery.removePadding(
        context: context,
        removeBottom: true,
        child: content,
      );
    }
    if (showDragHandle) {
      final handleColor =
          sheetTheme.dragHandleColor ??
          theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4);
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(
              top: FuncSpacing.md,
              bottom: FuncSpacing.xs,
            ),
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: handleColor,
                  borderRadius: FuncShape.pill,
                ),
                child: const SizedBox(width: 32, height: 4),
              ),
            ),
          ),
          Flexible(child: content),
        ],
      );
    }
    if (!isScrollControlled) {
      content = ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 9 / 16,
        ),
        child: content,
      );
    }

    return Sheet(
      initialOffset: const SheetOffset(1),
      snapGrid: const SheetSnapGrid.single(snap: SheetOffset(1)),
      scrollConfiguration: const SheetScrollConfiguration(
        scrollSyncMode: SheetScrollHandlingBehavior.always,
      ),
      physics: MotionTokens.enabled(context)
          ? const BouncingSheetPhysics(bounceExtent: 48, resistance: 6)
          : const ClampingSheetPhysics(),
      decoration: decoration,
      child: content,
    );
  }
}
