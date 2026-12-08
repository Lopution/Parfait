import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/layout/content_widths.dart';
import '../../app/motion/removal.dart';
import '../../app/motion/state_fade.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/chrome/parfait_scaffold.dart';
import '../../app/ui/controls/parfait_spinner.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/settings_controller.dart';
import 'settings_helpers.dart';

/// Standard grouped-paper scaffold shared across settings subpages.
///
/// Provide either [children] (wrapped in the standard settings [ListView]) or a
/// custom [body]. When [dirty] is non-null, wraps the page in [guardDraft].
class SettingsPageScaffold extends StatelessWidget {
  const SettingsPageScaffold({
    super.key,
    required this.title,
    this.children,
    this.body,
    this.contentWidth = ContentWidths.settings,
    this.largeTitle = false,
    this.actions,
    this.dirty,
    this.removals,
    this.wrapNarrowBody = true,
  }) : assert(
         (children == null) != (body == null),
         'Provide exactly one of children or body.',
       );

  final String title;
  final List<Widget>? children;
  final Widget? body;
  final double contentWidth;
  final bool largeTitle;
  final List<Widget>? actions;
  final bool? dirty;
  final RemovalController? removals;
  final bool wrapNarrowBody;

  @override
  Widget build(BuildContext context) {
    final paperSurface = settingsPageSurface(context);
    Widget resolvedBody =
        body ??
        ListView(
          padding: const EdgeInsets.only(
            top: FuncSpacing.sm,
            bottom: FuncSpacing.xl,
          ),
          children: children!,
        );
    if (wrapNarrowBody) resolvedBody = settingsNarrowBody(resolvedBody);
    if (removals case final controller?) {
      resolvedBody = RemovalScope(controller: controller, child: resolvedBody);
    }
    final scaffold = ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: contentWidth,
        largeTitle: largeTitle,
        title: Text(title),
        actions: actions,
      ),
      body: resolvedBody,
    );
    return dirty == null
        ? scaffold
        : guardDraft(dirty: dirty!, child: scaffold);
  }
}

/// Watches [settingsProvider], renders [settingsUnavailable] until loaded, and
/// hosts the loaded page inside [SettingsPageScaffold].
class SettingsLoadedPage extends ConsumerWidget {
  const SettingsLoadedPage({
    super.key,
    required this.titleKey,
    this.childrenBuilder,
    this.bodyBuilder,
    this.dirty,
  }) : assert(
         (childrenBuilder == null) != (bodyBuilder == null),
         'Provide exactly one of childrenBuilder or bodyBuilder.',
       );

  final String titleKey;
  final List<Widget> Function(
    BuildContext context,
    WidgetRef ref,
    AppSettings settings,
  )?
  childrenBuilder;
  final Widget Function(
    BuildContext context,
    WidgetRef ref,
    AppSettings settings,
  )?
  bodyBuilder;
  final bool? dirty;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(settingsProvider);
    final settings = state.value;
    if (settings == null) {
      return settingsUnavailable(context, ref, state, titleKey: titleKey);
    }
    return SettingsPageScaffold(
      title: settingsText(context, titleKey),
      dirty: dirty,
      body: bodyBuilder?.call(context, ref, settings),
      children: childrenBuilder?.call(context, ref, settings),
    );
  }
}

/// Fading footer text shown under an empty settings group.
class SettingsEmptyHint extends StatelessWidget {
  const SettingsEmptyHint(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => StateFade.onMount(child: Text(text));
}

/// Compact 24×24 spinner slot for trailing row busy states in settings lists.
class SettingsRowSpinner extends StatelessWidget {
  const SettingsRowSpinner({super.key, this.semanticsLabel});

  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 24,
    child: Center(
      child: ParfaitSpinner(
        size: 18,
        strokeWidth: 2,
        semanticsLabel: semanticsLabel,
      ),
    ),
  );
}
