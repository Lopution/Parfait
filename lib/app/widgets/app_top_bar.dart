import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../ui/chrome/parfait_scaffold.dart';
import '../ui/chrome/parfait_top_bar.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/chrome/parfait_tab_bar.dart';
import '../window/desktop_command_bar_scope.dart' show DesktopCommandBarScope;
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
    this.scrollableLargeTitle = false,
    this.floatingActions = false,
  }) : assert(
         !tabsBesideTitle || (title != null && bottom is ParfaitTabBar),
         'tabsBesideTitle puts the bottom ParfaitTabBar beside the title: '
         'pass a title and an ParfaitTabBar as bottom',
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
  final bool scrollableLargeTitle;
  final bool floatingActions;

  bool get occludesContent => (immersion?.value ?? 1) > 0;

  @override
  double get topBarExtensionHeight =>
      tabsBesideTitle ? 0.0 : (bottom?.preferredSize.height ?? 0.0);

  @override
  double resolvedBarHeight(BuildContext context) => resolvedHeight(context);

  /// Rendered chrome height of this bar in [context], excluding the status bar
  /// inset: desktop/embedded flat headers (`52dp`), inline top-level large
  /// titles (`56dp`), or unified compact mobile bars (`48dp`), plus any stacked
  /// [bottom] extension.
  double resolvedHeight(BuildContext context) => ParfaitTopBar.computeBarHeight(
    context,
    largeTitle: largeTitle,
    scrollableLargeTitle: scrollableLargeTitle,
    hasTitle: title != null,
    hasLeadingWidget: leading != null,
    automaticallyImplyLeading: automaticallyImplyLeading,
    hasActions: actions != null && actions!.isNotEmpty,
    hasImmersion: immersion != null,
    extensionHeight: topBarExtensionHeight,
  );

  @override
  Size get preferredSize => Size.fromHeight(
    kParfaitToolbarHeight +
        (tabsBesideTitle ? 0.0 : (bottom?.preferredSize.height ?? 0.0)),
  );

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final foreground = foregroundColor ?? colors.textPrimary;

    Widget wrapAction(Widget child) {
      final themed = IconTheme.merge(
        data: IconThemeData(color: foreground),
        child: child,
      );
      if (immersion != null && overArtwork) {
        return ArtworkControls(glyph: foreground, child: themed);
      }
      return themed;
    }

    final desktopOwned = DesktopCommandBarScope.isActiveOf(context);
    final embedded = EmbeddedHeaderScope.isActiveOf(context);
    final implyBack = automaticallyImplyLeading && !(desktopOwned && !embedded);
    final Widget? effectiveLeading =
        leading ??
        (implyBack &&
                immersion != null &&
                overArtwork &&
                (ModalRoute.of(context)?.impliesAppBarDismissal ?? false)
            ? ParfaitBackButton(
                color: foregroundColor,
                floating: floatingActions,
              )
            : null);
    final wrappedLeading = effectiveLeading == null
        ? null
        : wrapAction(effectiveLeading);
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
      entrance: entrance,
      largeTitle: largeTitle,
      scrollableLargeTitle: scrollableLargeTitle,
      floatingActions: floatingActions,
      titleIsTabs: title is ParfaitTabBar,
    );
  }
}
