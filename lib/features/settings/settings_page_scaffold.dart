import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/layout/content_widths.dart';
import '../../app/motion/removal.dart';
import '../../app/motion/state_fade.dart';
import '../../app/ui/ui.dart';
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
    this.scrollableLargeTitle = false,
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
  final bool scrollableLargeTitle;
  final List<Widget>? actions;
  final bool? dirty;
  final RemovalController? removals;
  final bool wrapNarrowBody;

  @override
  Widget build(BuildContext context) {
    final paperSurface = settingsPageSurface(context);
    final effectiveContentWidth = wrapNarrowBody
        ? ContentWidths.settings
        : contentWidth;
    Widget resolvedBody = body ?? settingsScrollList(children: children!);
    if (wrapNarrowBody) resolvedBody = settingsNarrowBody(resolvedBody);
    if (removals case final controller?) {
      resolvedBody = RemovalScope(controller: controller, child: resolvedBody);
    }
    final scaffold = ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: effectiveContentWidth,
        largeTitle: largeTitle,
        scrollableLargeTitle: scrollableLargeTitle,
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

/// Zero-`saveLayer` bottom-to-top paper-fade scrim behind the mobile floating
/// settings search pill so scrolling cards dissolve cleanly underneath it.
Widget settingsBottomSearchScrimBody({required Widget child}) =>
    _SettingsBottomSearchScrimBody(child: child);

class _SettingsBottomSearchScrimBody extends StatelessWidget {
  const _SettingsBottomSearchScrimBody({required this.child});

  final Widget child;

  static const double _scrimHeightAboveInset = 64.0 + ParfaitSpacing.xxl;

  @override
  Widget build(BuildContext context) {
    if (LiquidGlassSurface.resolveEffectiveMode(context) !=
        GlassMaterialMode.none) {
      return child;
    }
    final base =
        settingsPageSurface(context) ??
        SurfaceScope.resolveSurface(context, level: SurfaceLevel.page);
    final bottomInset = math.max(
      MediaQuery.paddingOf(context).bottom,
      MediaQuery.viewInsetsOf(context).bottom,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (bottomInset > 0)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: bottomInset,
            child: IgnorePointer(child: ColoredBox(color: base)),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: bottomInset,
          height: _scrimHeightAboveInset,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  stops: const [0.0, 0.55, 0.80, 1.0],
                  colors: [
                    base,
                    base.withValues(alpha: base.a * 0.90),
                    base.withValues(alpha: base.a * 0.50),
                    base.withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
