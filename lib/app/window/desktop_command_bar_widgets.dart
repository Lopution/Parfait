import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/account_store.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/settings_controller.dart';
import '../../l10n/context.dart';
import '../icons/app_icons.dart';
import '../icons/ui_icons.dart';
import '../navigation/forward_history.dart';
import '../navigation/route_facade.dart';
import '../person_avatar.dart';
import '../ui/ui.dart';
import '../widgets/settings/persist_settings.dart';
import '../widgets/settings/settings_control.dart';
import 'desktop_drag_region.dart';
import 'desktop_title_bar.dart';
import 'desktop_workspace_tabs.dart';

/// Draggable title-bar spacer between command-bar clusters.
class DesktopCommandDragSpacer extends StatelessWidget {
  const DesktopCommandDragSpacer({
    super.key,
    required this.height,
    required this.actions,
  });

  final double height;
  final DesktopWindowActions? actions;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: DesktopDragRegion(
        behavior: HitTestBehavior.opaque,
        onStartDragging: actions?.onStartDragging,
        onDoubleTap: actions?.onTitleBarDoubleClick,
        child: SizedBox(height: height),
      ),
    );
  }
}

/// Centered command-bar search capsule with shortcut hint and reverse-search
/// trigger.
class DesktopCommandSearchPill extends StatelessWidget {
  const DesktopCommandSearchPill({
    super.key,
    required this.height,
    required this.hint,
    required this.keyword,
    required this.reverseTooltip,
    required this.showShortcutBadge,
    required this.onTapPill,
    required this.onTapReverse,
  });

  final double height;
  final String hint;
  final String keyword;
  final String reverseTooltip;
  final bool showShortcutBadge;
  final VoidCallback onTapPill;
  final VoidCallback onTapReverse;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final hasKeyword = keyword.isNotEmpty;
    final shortcutLabel = theme.platform == TargetPlatform.macOS
        ? '⌘K'
        : 'Ctrl K';
    return ParfaitSurface(
      key: const Key('desktop-command-search-pill'),
      color: colors.surfaces.inset,
      borderRadius: ParfaitShape.pill,
      clipContent: true,
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            Expanded(
              child: ParfaitTappable(
                onTap: onTapPill,
                semanticLabel: hasKeyword ? keyword : hint,
                borderRadius: ParfaitShape.pill,
                hoverColor: colors.hoverOverlay,
                highlightColor: colors.pressOverlay,
                focusRingColor: colors.focusRing,
                child: SizedBox.expand(
                  child: Row(
                    children: [
                      const SizedBox(width: ParfaitSpacing.md),
                      Icon(
                        AppIcons.search,
                        size: 15,
                        color: colors.textSecondary,
                      ),
                      const SizedBox(width: ParfaitSpacing.sm),
                      Expanded(
                        child: Text(
                          hasKeyword ? keyword : hint,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.bodySmall.copyWith(
                            color: hasKeyword
                                ? colors.textPrimary
                                : colors.textSecondary,
                          ),
                        ),
                      ),
                      if (showShortcutBadge && !hasKeyword) ...[
                        const SizedBox(width: ParfaitSpacing.xs),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surfaces.floating,
                            borderRadius: ParfaitShape.chip,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: ParfaitSpacing.xs,
                              vertical: ParfaitSpacing.xxs,
                            ),
                            child: Text(
                              shortcutLabel,
                              style: theme.typography.labelSmall.copyWith(
                                fontWeight: FontWeight.w500,
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            desktopCommandIconButton(
              context,
              key: const Key('desktop-command-reverse-search'),
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              padding: const EdgeInsets.all(ParfaitSpacing.xs),
              iconSize: 16,
              tooltip: reverseTooltip,
              onPressed: onTapReverse,
              icon: const Icon(AppIcons.imageSearch),
            ),
            const SizedBox(width: ParfaitSpacing.xxs),
          ],
        ),
      ),
    );
  }
}

/// Content-filter popover body (local R-18 and AI-work toggles).
class DesktopCommandFilterPopover extends ConsumerWidget {
  const DesktopCommandFilterPopover({
    super.key,
    required this.fallbackSettings,
  });

  final AppSettings fallbackSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final filters = ref.watch(
      settingsProvider.select((async) {
        final s = async.value ?? fallbackSettings;
        return (r18: s.enableLocalBlockR18, ai: s.enableLocalBlockAI);
      }),
    );
    const tilePadding = EdgeInsets.symmetric(
      horizontal: ParfaitSpacing.md,
      vertical: ParfaitSpacing.xs,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: SettingsControl(
            key: const Key('desktop-command-filter-r18'),
            contentPadding: tilePadding,
            title: Text(l10n.blockR18),
            value: filters.r18,
            onChanged: (next) => unawaited(
              persistSettings(
                context,
                () => ref
                    .read(settingsProvider.notifier)
                    .patch((s) => s.copyWith(enableLocalBlockR18: next)),
              ),
            ),
          ),
        ),
        const ParfaitDivider(),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: SettingsControl(
            key: const Key('desktop-command-filter-ai'),
            contentPadding: tilePadding,
            title: Text(l10n.blockAI),
            value: filters.ai,
            onChanged: (next) => unawaited(
              persistSettings(
                context,
                () => ref
                    .read(settingsProvider.notifier)
                    .patch((s) => s.copyWith(enableLocalBlockAI: next)),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Account-switcher popover body for `DesktopCommandBar`.
class DesktopCommandAccountPopover extends ConsumerWidget {
  const DesktopCommandAccountPopover({super.key, required this.router});

  final GoRouter router;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final accountSummary = ref.watch(
      accountStoreProvider.select(
        (async) => (
          accounts: async.value?.accounts ?? const [],
          currentId: async.value?.current?.id,
        ),
      ),
    );
    final accounts = accountSummary.accounts;
    final currentId = accountSummary.currentId;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            ParfaitSpacing.lg,
            ParfaitSpacing.md,
            ParfaitSpacing.lg,
            ParfaitSpacing.xs,
          ),
          child: Text(
            l10n.accountSignedIn,
            style: theme.typography.labelMedium.copyWith(
              color: colors.textSecondary,
            ),
          ),
        ),
        if (accounts.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: ParfaitSpacing.lg,
              vertical: ParfaitSpacing.md,
            ),
            child: Text(l10n.noAccounts),
          )
        else
          for (final account in accounts)
            ParfaitRow(
              key: Key('desktop-command-account-${account.id}'),
              dense: true,
              leading: PersonAvatar(
                imageUrl: account.profileImageUrl,
                radius: 14,
              ),
              title: Text(
                account.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '@${account.userId}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: account.id == currentId
                  ? Icon(UiIcons.check, color: colors.accentGraphic)
                  : null,
              onTap: () {
                Navigator.of(context).pop();
                if (account.id != currentId) {
                  unawaited(
                    ref
                        .read(accountStoreProvider.notifier)
                        .switchAccount(account.id),
                  );
                }
              },
            ),
        const ParfaitDivider(),
        ParfaitRow(
          key: const Key('desktop-command-account-settings'),
          dense: true,
          leading: const Icon(AppIcons.accountManage),
          title: Text(l10n.accountSettings),
          onTap: () {
            Navigator.of(context).pop();
            DesktopWorkspaceTabsController.active?.selectTab(0);
            final currentUri = liveRouterUri(router);
            if (currentUri.path == settingsAccountPath) {
              ForwardHistoryStack.ofRouter(
                router,
              ).syncSettingsDetail(settingsAccountPath);
            } else {
              router.go(settingsAccountPath);
            }
          },
        ),
      ],
    );
  }
}

/// Command bar buttons mount in `MaterialApp.router(builder: ...)` above
/// `Router`'s `Overlay`; only wire Material tooltips when an `Overlay` exists,
/// mirroring `DesktopWindowCaptionButtons` semantics fallback.
Widget desktopCommandIconButton(
  BuildContext context, {
  required Key key,
  required BoxConstraints constraints,
  required EdgeInsetsGeometry padding,
  required double iconSize,
  required String tooltip,
  required VoidCallback? onPressed,
  required Widget icon,
}) {
  final colors = ParfaitTheme.colorsOf(context);
  final enabled = onPressed != null;
  final fg = enabled ? colors.textPrimary : colors.textTertiary;
  final core = ConstrainedBox(
    constraints: constraints,
    child: ParfaitTappable(
      key: key,
      onTap: onPressed,
      enabled: enabled,
      semanticLabel: tooltip,
      borderRadius: ParfaitShape.pill,
      hoverColor: colors.hoverOverlay,
      highlightColor: colors.pressOverlay,
      focusRingColor: colors.focusRing,
      child: Padding(
        padding: padding,
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: IconTheme.merge(
            data: IconThemeData(size: iconSize, color: fg),
            child: icon,
          ),
        ),
      ),
    ),
  );
  return maybeWrapCommandTooltip(context, message: tooltip, child: core);
}

Widget maybeWrapCommandTooltip(
  BuildContext context, {
  required String message,
  bool excludeFromSemantics = false,
  required Widget child,
}) {
  if (Overlay.maybeOf(context) != null) {
    return ParfaitTooltip(
      message: message,
      excludeFromSemantics: excludeFromSemantics,
      child: child,
    );
  }
  if (excludeFromSemantics) return child;
  return Semantics(tooltip: message, child: child);
}
