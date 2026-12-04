import 'package:flutter/widgets.dart';

import '../ui/overlays/parfait_sheet.dart';

/// Shared modal bottom sheet surface backed by [ParfaitSheet] (2-detent
/// floating superellipse island morphing smoothly into an edge-docked sheet
/// with continuous scroll handoff, `0` `material_ui`, `0` `smooth_sheets`).
class AppBottomSheet extends StatelessWidget {
  const AppBottomSheet({
    super.key,
    required this.builder,
    this.backgroundColor,
    this.isScrollControlled = false,
    this.useSafeArea = false,
    this.showDragHandle = false,
  });

  final WidgetBuilder builder;
  final Color? backgroundColor;
  final bool isScrollControlled;
  final bool useSafeArea;
  final bool showDragHandle;

  @override
  Widget build(BuildContext context) {
    return ParfaitSheet(
      builder: builder,
      backgroundColor: backgroundColor,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      showDragHandle: showDragHandle,
    );
  }
}
