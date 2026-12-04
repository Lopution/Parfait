import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/context.dart';
import '../ui/chrome/parfait_scaffold.dart';
import '../window/desktop_command_bar_scope.dart' show DesktopCommandBarScope;
import 'app_top_bar.dart';

class ReplicaScaffold extends StatelessWidget {
  const ReplicaScaffold({
    super.key,
    required this.child,
    this.title,
    this.actions,
    this.bottom,
    this.floatingActionButton,
    this.floatingSearchBar,
    this.upLocation,
    this.contentWidth,
    this.largeTitle = false,
  });

  final Widget child;
  final Widget? title;
  final List<Widget>? actions;
  final PreferredSizeWidget? bottom;
  final Widget? floatingActionButton;
  final Widget? floatingSearchBar;
  final double? contentWidth;
  final String? upLocation;
  final bool largeTitle;

  @override
  Widget build(BuildContext context) {
    final canPop = Navigator.of(context).canPop();
    final up = canPop ? null : upLocation;
    final desktopOwned =
        DesktopCommandBarScope.isActiveOf(context) &&
        !EmbeddedHeaderScope.isActiveOf(context);
    final showBack = (!desktopOwned && canPop) || up != null;
    final scaffold = ParfaitScaffold(
      appBar: AppTopBar(
        title: title,
        automaticallyImplyLeading: false,
        actions: actions,
        bottom: bottom,
        contentWidth: contentWidth,
        largeTitle: largeTitle,
        leading: showBack
            ? ParfaitBackButton(
                tooltip: context.l10n.backButtonTooltip,
                onPressed: up == null
                    ? () => Navigator.of(context).maybePop()
                    : () => context.go(up),
              )
            : null,
      ),
      body: SafeArea(top: false, child: child),
      floatingActionButton: floatingActionButton,
      floatingSearchBar: floatingSearchBar,
    );
    if (up == null) return scaffold;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) context.go(up);
      },
      child: scaffold,
    );
  }
}
