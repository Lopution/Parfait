import 'package:flutter/widgets.dart';

import '../ui/ui.dart';
import '../window/desktop_command_bar_scope.dart' show DesktopCommandBarScope;
import 'master_detail_workspace.dart' show MasterDetailIndexScope;

/// Scrollable display title header paired with compact pushed `AppTopBar`
/// (`largeTitle: true`, `scrollableLargeTitle: true`).
///
/// Automatically collapses to zero size inside [EmbeddedHeaderScope],
/// [DesktopCommandBarScope], and [MasterDetailIndexScope] so wide/desktop
/// panes never duplicate their workspace header. Pass [preserveSpaceOnly]
/// during selection or inline search modes to hold the header height steady
/// and prevent vertical list jumps.
class ParfaitLargeTitleHeader extends StatelessWidget {
  const ParfaitLargeTitleHeader({
    super.key,
    required this.title,
    this.padding = defaultPadding,
    this.preserveSpaceOnly = false,
  });

  static const defaultPadding = EdgeInsets.fromLTRB(
    ParfaitSpacing.lg,
    ParfaitSpacing.xs,
    ParfaitSpacing.lg,
    ParfaitSpacing.sm,
  );

  final Widget title;
  final EdgeInsetsGeometry padding;
  final bool preserveSpaceOnly;

  static bool isSuppressedOf(BuildContext context) =>
      EmbeddedHeaderScope.isActiveOf(context) ||
      DesktopCommandBarScope.isActiveOf(context) ||
      MasterDetailIndexScope.isActiveOf(context);

  @override
  Widget build(BuildContext context) {
    if (isSuppressedOf(context)) return const SizedBox.shrink();
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final content = Padding(
      padding: padding,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Semantics(
          header: true,
          child: DefaultTextStyle.merge(
            style: theme.typography.displayLarge.copyWith(
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            child: title,
          ),
        ),
      ),
    );
    if (!preserveSpaceOnly) return content;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: DirectOpacity(opacity: 0.0, child: content),
      ),
    );
  }
}

/// Sliver convenience wrapper around [ParfaitLargeTitleHeader].
class SliverParfaitLargeTitleHeader extends StatelessWidget {
  const SliverParfaitLargeTitleHeader({
    super.key,
    required this.title,
    this.padding = ParfaitLargeTitleHeader.defaultPadding,
    this.preserveSpaceOnly = false,
  });

  final Widget title;
  final EdgeInsetsGeometry padding;
  final bool preserveSpaceOnly;

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(
    child: ParfaitLargeTitleHeader(
      title: title,
      padding: padding,
      preserveSpaceOnly: preserveSpaceOnly,
    ),
  );
}
