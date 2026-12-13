import 'package:flutter/widgets.dart';

import '../../l10n/context.dart';
import '../icons/ui_icons.dart';
import '../navigation/route_facade.dart';
import '../ui/ui.dart';
import '../window/desktop_workspace_tabs.dart';
import 'author_summary.dart';
import 'middle_click_region.dart';

/// An inline byline: the avatar and name, then a chevron that says the row
/// opens the author's profile. The whole row is one target at least 48dp
/// tall, announced as a button. [AuthorSummary] owns the avatar and name
/// layout; this row owns the target, the navigation and the semantics. An
/// author that stands as its own block is a `PersonCard` instead.
class AuthorRow extends StatelessWidget {
  const AuthorRow({
    super.key,
    required this.userId,
    required this.name,
    this.avatarUrl,
    this.onTap,
  });

  /// Minimum height of the tap target (Material's 48dp touch target).
  static const double minHeight = ParfaitSpacing.touchMin;

  /// The chevron, as tall as the name's line.
  static const double _chevronSize = 20;

  final int userId;
  final String name;
  final String? avatarUrl;

  /// Replaces opening the profile, for a host that must leave first.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final open = onTap ?? () => openUser(context, userId);
    return Semantics(
      container: true,
      button: true,
      label: name,
      hint: context.l10n.openAuthorProfile,
      onTap: open,
      excludeSemantics: true,
      child: MiddleClickRegion(
        onMiddleClick: () => DesktopWorkspaceTabsScope.maybeOf(
          context,
          listen: false,
        )?.openTargetInBackground(UserTabTarget(userId: userId, name: name)),
        child: ParfaitTappable(
          onTap: open,
          borderRadius: ParfaitShape.control,
          hoverColor: ParfaitTheme.colorsOf(context).hoverOverlay,
          highlightColor: ParfaitTheme.colorsOf(context).pressOverlay,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: minHeight),
            child: Row(
              children: [
                Flexible(
                  child: AuthorSummary(
                    name: name,
                    imageUrl: avatarUrl,
                    avatarRadius: 16,
                    compact: true,
                  ),
                ),
                Icon(
                  UiIcons.chevronRight,
                  size: _chevronSize,
                  color: ParfaitTheme.colorsOf(context).textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
