import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../ui/chrome/parfait_scaffold.dart';
import '../ui/chrome/parfait_top_bar.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../window/desktop_command_bar_scope.dart' show DesktopCommandBarScope;
import 'app_tab_bar.dart';
import 'artwork_controls.dart';

export '../ui/chrome/parfait_top_bar.dart'
    show
        BarItemPresence,
        EmbeddedHeaderScope,
        ParfaitBackButton,
        ParfaitTonalButtonGroup,
        ScrollEdgeShadow;

/// Fixed height of a flat desktop or embedded workspace header bar (`NAV-20`
/// / `MasterDetailWorkspace`).
const double kDesktopPageHeaderHeight = kParfaitDesktopHeaderHeight;

/// The single entry point for page top bars, backed by pure-widgets
/// [ParfaitTopBar] (zero Material `AppBar`).
class AppTopBar extends StatelessWidget
    implements PreferredSizeWidget, ParfaitTopBarMetrics {
  const AppTopBar({
    super.key,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.title,
    this.titleSpacing,
    this.actions,
    this.bottom,
    this.tabsBesideTitle = false,
    this.backgroundColor,
    this.foregroundColor,
    this.contentWidth,
    this.notificationPredicate = defaultScrollNotificationPredicate,
    this.immersion,
    this.overArtwork = true,
    this.entrance,
    this.largeTitle = false,
    this.floatingActions = false,
  }) : assert(
         !tabsBesideTitle || (title != null && bottom is AppTabBar),
         'tabsBesideTitle puts the bottom AppTabBar beside the title: '
         'pass a title and an AppTabBar as bottom',
       );

  final Widget? leading;
  final bool automaticallyImplyLeading;
  final Widget? title;
  final double? titleSpacing;
  final List<Widget>? actions;
  final PreferredSizeWidget? bottom;
  final bool tabsBesideTitle;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final double? contentWidth;
  final ScrollNotificationPredicate notificationPredicate;
  final ValueListenable<double>? immersion;
  final bool overArtwork;
  final Animation<double>? entrance;
  final bool largeTitle;
  final bool floatingActions;

  bool get occludesContent => (immersion?.value ?? 1) > 0;

  @override
  double get topBarExtensionHeight =>
      tabsBesideTitle ? 0.0 : (bottom?.preferredSize.height ?? 0.0);

  @override
  double resolvedBarHeight(BuildContext context) => resolvedHeight(context);

  /// Rendered chrome height of this bar in [context], excluding the status bar
  /// inset: desktop/embedded flat headers (`52dp`) or unified compact mobile
  /// bars (`48dp`), plus any large-title row or stacked [bottom] extension.
  double resolvedHeight(BuildContext context) {
    final flatWorkspace =
        (EmbeddedHeaderScope.isActiveOf(context) ||
            DesktopCommandBarScope.isActiveOf(context)) &&
        immersion == null;
    final toolbar = flatWorkspace
        ? kDesktopPageHeaderHeight
        : kParfaitToolbarHeight;
    final largeExtra = largeTitle && !flatWorkspace && immersion == null
        ? 44.0
        : 0.0;
    return toolbar + largeExtra + topBarExtensionHeight;
  }

  @override
  Size get preferredSize => Size.fromHeight(
    kParfaitToolbarHeight +
        (largeTitle ? 44.0 : 0.0) +
        (tabsBesideTitle ? 0.0 : (bottom?.preferredSize.height ?? 0.0)),
  );

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final foreground = foregroundColor ?? colors.textPrimary;
    final barIconButtonTheme = IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: foreground,
        disabledForegroundColor: foreground.withValues(alpha: 0.48),
      ).merge(Theme.of(context).iconButtonTheme.style),
    );

    Widget wrapAction(Widget child) {
      final themed = IconButtonTheme(data: barIconButtonTheme, child: child);
      if (immersion != null && overArtwork) {
        return ArtworkControls(glyph: foreground, child: themed);
      }
      return themed;
    }

    final wrappedLeading = leading == null ? null : wrapAction(leading!);
    final wrappedActions = actions == null
        ? null
        : [for (final action in actions!) wrapAction(action)];

    return ParfaitTopBar(
      leading: wrappedLeading,
      automaticallyImplyLeading: automaticallyImplyLeading,
      title: title,
      titleSpacing: titleSpacing,
      actions: wrappedActions,
      bottom: bottom,
      tabsBesideTitle: tabsBesideTitle,
      backgroundColor: backgroundColor,
      foregroundColor: foregroundColor,
      contentWidth: contentWidth,
      notificationPredicate: notificationPredicate,
      immersion: immersion,
      overArtwork: overArtwork,
      entrance: entrance,
      largeTitle: largeTitle,
      floatingActions: floatingActions,
      titleIsTabs: title is AppTabBar,
    );
  }
}
