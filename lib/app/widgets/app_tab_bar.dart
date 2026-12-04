import 'package:flutter/widgets.dart';

import '../ui/chrome/parfait_tab_bar.dart';

export '../ui/chrome/parfait_tab_bar.dart'
    show
        DefaultParfaitTabController,
        ParfaitTabBar,
        ParfaitTabBarView,
        ParfaitTabController;

/// The single entry point for top-of-page tab rows (D3), backed by pure-widgets
/// [ParfaitTabBar] and [ParfaitTabController] (`0` `material_ui`).
class AppTabBar extends StatelessWidget implements PreferredSizeWidget {
  const AppTabBar({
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

  static const double maxSlotWidth = ParfaitTabBar.maxSlotWidth;

  @override
  Size get preferredSize => const Size.fromHeight(ParfaitTabBar.height);

  @override
  Widget build(BuildContext context) {
    return ParfaitTabBar(
      labels: labels,
      controller: controller,
      onTap: onTap,
      labelWrapper: labelWrapper,
      maxEqualSlotWidth: maxEqualSlotWidth,
      fadeColor: fadeColor,
    );
  }
}
