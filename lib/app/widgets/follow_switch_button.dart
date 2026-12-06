import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/user/follow_actions.dart';
import '../../core/user/follow_models.dart';
import '../../core/user/follow_store.dart';
import '../../l10n/context.dart';
import '../../l10n/lookup.dart';
import '../haptics/app_haptics.dart';
import '../icons/app_icons.dart';
import '../layout/app_breakpoints.dart';
import '../layout/content_widths.dart';
import '../motion/app_overlays.dart';
import '../motion/motion_tokens.dart';
import '../motion/press_scale.dart';
import '../motion/spring_pop.dart';
import '../ui/controls/parfait_button.dart';
import '../ui/primitives/parfait_surface.dart';
import '../ui/primitives/parfait_tappable.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'display_actions.dart';
import 'errors/error_details.dart';
import 'fit_label.dart';
import 'keyed_store_subscription.dart';
import 'undo_snack_bar.dart';

/// Toggles the follow of [userId]. The button flips on this frame
/// (optimistic), so the haptic plays now too, as the bookmark's does:
/// follow → success, unfollow → select. A failure rolls it back with an
/// error haptic and says why, also once the button is gone. A confirmed
/// unfollow offers Undo, which follows again with the old visibility.
Future<void> toggleFollowWithUndo(BuildContext context, int userId) async {
  // Read up front: the toggle may outlive the widget that started it.
  final container = ProviderScope.containerOf(context, listen: false);
  final reportFailure = deferErrorSnackBar(
    context,
    action: context.l10n.followFailed,
  );
  final store = container.read(followStoreProvider.notifier);
  final wish = !(store.entryOf(userId)?.shown ?? false);
  wish ? AppHaptics.success() : AppHaptics.select();
  final removed = await container.read(followActionsProvider).toggle(userId);
  if (store.entryOf(userId)?.error case final error?) {
    AppHaptics.error();
    reportFailure(error);
    return;
  }
  if (removed != null && context.mounted) {
    showUndoSnackBar(
      context,
      context.l10n.followRemoved,
      onUndo: (container) async {
        await container
            .read(followActionsProvider)
            .addWithRestrict(removed.userId, removed.restrict);
        // The store took the failure; the Undo prompt reports what throws.
        if (store.entryOf(removed.userId)?.error case final error?) {
          throw error;
        }
      },
    );
  }
}

/// Horizontal padding around the follow button's label.
const _labelPadding = ParfaitSpacing.md;

/// The follow pop's overshoot: the button is wide, so far less than the
/// bookmark heart's.
const _followPopPeak = 0.08;

/// Shared beta56-style follow button for profile/user-preview surfaces.
///
/// It shows the user's wish at once ([FollowEntry.shown]); the canonical
/// [FollowStore] owns rollback and cross-page updates. A follow from this
/// button pops it ([SpringPop]); a follow from elsewhere only recolours it.
class FollowSwitchButton extends ConsumerStatefulWidget {
  const FollowSwitchButton({
    super.key,
    required this.userId,
    required this.userName,
    this.userAccount = '',
    this.compact = false,
  });

  final int userId;
  final String userName;
  final String userAccount;
  final bool compact;

  @override
  ConsumerState<FollowSwitchButton> createState() => _FollowSwitchButtonState();
}

class _FollowSwitchButtonState extends ConsumerState<FollowSwitchButton>
    with KeyedStoreSubscription<int, FollowEntry, FollowSwitchButton> {
  var _pops = 0;

  int get userId => widget.userId;

  String _text(BuildContext context, String key) =>
      l10nLookup(context.l10n, key);

  Future<void> _showActionsSheet(BuildContext context) async {
    AppHaptics.longPress();
    await showFollowActionsSheet(
      context,
      userId: userId,
      userName: widget.userName,
      userAccount: widget.userAccount,
    );
  }

  void _toggle(bool followed) {
    if (!followed) setState(() => _pops++);
    unawaited(toggleFollowWithUndo(context, userId));
  }

  void _showSecondaryMenu(
    BuildContext context,
    Offset position,
    PointerDeviceKind kind,
  ) {
    final entry = ref.read(followStoreProvider)[userId];
    if (entry?.isUnsettled ?? false) return;
    final followed = entry?.shown ?? false;
    final restrict = entry?.restrict;
    final container = ProviderScope.containerOf(context, listen: false);
    final navigator = Navigator.of(context).context;
    void run(_FollowSheetAction action) {
      final host = context.mounted ? context : navigator;
      if (!host.mounted) return;
      if (!followed && action != _FollowSheetAction.unfollow && mounted) {
        setState(() => _pops++);
      }
      unawaited(_applyFollowSheetAction(host, container, userId, action));
    }

    final actions = followed
        ? [
            if (restrict != FollowRestrict.private)
              DisplayAction(
                icon: AppIcons.lock,
                label: _followText(context, 'followSwitchToPrivate'),
                onSelected: () => run(_FollowSheetAction.followPrivate),
              ),
            if (restrict != FollowRestrict.public)
              DisplayAction(
                icon: AppIcons.follow,
                label: _followText(context, 'followSwitchToPublic'),
                onSelected: () => run(_FollowSheetAction.followPublic),
              ),
            DisplayAction(
              icon: AppIcons.userOff,
              label: _followText(context, 'unfollow'),
              onSelected: () => run(_FollowSheetAction.unfollow),
            ),
          ]
        : [
            DisplayAction(
              icon: AppIcons.follow,
              label: _followText(context, 'followPublicAction'),
              onSelected: () => run(_FollowSheetAction.followPublic),
            ),
            DisplayAction(
              icon: AppIcons.lock,
              label: _followText(context, 'followPrivately'),
              onSelected: () => run(_FollowSheetAction.followPrivate),
            ),
          ];
    unawaited(
      showDisplayActions(
        context,
        position: position,
        kind: kind,
        onLongPress: () => unawaited(_showActionsSheet(context)),
        actions: actions,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.read(followStoreProvider.notifier);
    final entry = watchKeyedEntry(store, userId, store.entryOf);
    final followed = entry?.shown ?? false;
    final unsettled = entry?.isUnsettled ?? false;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final semanticLabel = _text(context, followed ? 'followed' : 'follow');
    final minSize = widget.compact ? const Size(96, 36) : const Size(116, 42);
    final onLongPress = unsettled ? null : () => _showActionsSheet(context);
    final fg = followed ? colors.accentText : colors.onAccent;
    final bg = followed ? colors.accentSoft : colors.accentFill;
    final labelStyle = theme.typography.labelLarge.copyWith(
      fontWeight: FontWeight.w600,
      color: fg,
    );
    final (labelFade, labelCurve) = MotionTokens.springCurve(
      context,
      MotionSpring.effectsFast,
    );
    final button = LayoutBuilder(
      builder: (context, constraints) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: ParfaitSpacing.touchMin),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: minSize.width,
              minHeight: minSize.height,
            ),
            child: IntrinsicWidth(
              child: Semantics(
                container: true,
                button: true,
                toggled: followed,
                label: semanticLabel,
                onTap: () => _toggle(followed),
                onLongPress: onLongPress,
                child: ExcludeSemantics(
                  child: ParfaitSurface(
                    color: bg,
                    borderRadius: ParfaitShape.pill,
                    borderSide: followed
                        ? BorderSide(color: colors.accentSoftBorder)
                        : BorderSide.none,
                    child: ParfaitTappable(
                      onTap: () => _toggle(followed),
                      onLongPress: onLongPress,
                      borderRadius: ParfaitShape.pill,
                      hoverColor: colors.hoverOverlay,
                      highlightColor: colors.pressOverlay,
                      focusRingColor: colors.focusRing,
                      minSize: minSize,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: _labelPadding,
                        ),
                        child: Center(
                          widthFactor: 1,
                          heightFactor: 1,
                          child: AnimatedSwitcher(
                            duration: labelFade,
                            switchInCurve: labelCurve,
                            child: DefaultTextStyle.merge(
                              key: ValueKey(followed),
                              style: labelStyle,
                              child: FitLabel(
                                semanticLabel,
                                fit: LabelFit.group(
                                  labels: [semanticLabel],
                                  style: LabelFit.paintedStyle(
                                    context,
                                    labelStyle,
                                  ),
                                  textScaler: MediaQuery.textScalerOf(context),
                                  textDirection: Directionality.of(context),
                                  slotWidth:
                                      constraints.maxWidth - 2 * _labelPadding,
                                  locale: Localizations.maybeLocaleOf(context),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return PressScale(
      scale: MotionTokens.pillPressScale,
      child: SpringPop(
        pops: _pops,
        peak: _followPopPeak,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onSecondaryTapUp: unsettled
              ? null
              : (details) => _showSecondaryMenu(
                  context,
                  details.globalPosition,
                  details.kind,
                ),
          child: button,
        ),
      ),
    );
  }
}

enum _FollowSheetAction { followPublic, followPrivate, unfollow }

Future<void> _applyFollowSheetAction(
  BuildContext host,
  ProviderContainer container,
  int userId,
  _FollowSheetAction action,
) async {
  final store = container.read(followStoreProvider.notifier);
  switch (action) {
    case _FollowSheetAction.unfollow:
      // The entry may have changed while the sheet was open; a toggle on
      // an unfollowed user would follow instead.
      if (store.entryOf(userId)?.shown ?? false) {
        await toggleFollowWithUndo(host, userId);
      }
    case _FollowSheetAction.followPublic || _FollowSheetAction.followPrivate:
      final reportFailure = deferErrorSnackBar(
        host,
        action: host.l10n.followFailed,
      );
      AppHaptics.select();
      await container
          .read(followActionsProvider)
          .addWithRestrict(
            userId,
            action == _FollowSheetAction.followPrivate
                ? FollowRestrict.private
                : FollowRestrict.public,
          );
      if (store.entryOf(userId)?.error case final error?) {
        AppHaptics.error();
        reportFailure(error);
      }
  }
}

/// The follow sheet of [FollowSwitchButton]'s long press and the profile
/// header: direct actions for the current state — follow publicly or
/// privately; once followed, switch the visibility or unfollow (with Undo).
Future<void> showFollowActionsSheet(
  BuildContext context, {
  required int userId,
  required String userName,
  String userAccount = '',
}) async {
  // A refresh landing under the open sheet can take the button away: the
  // pick then runs on its Navigator, which outlives it.
  final navigator = Navigator.of(context).context;
  final container = ProviderScope.containerOf(context, listen: false);
  final action = await showAppAdaptivePopover<_FollowSheetAction>(
    context: context,
    anchorContext: context,
    builder: (_) => _FollowActionsSheet(
      userId: userId,
      userName: userName,
      userAccount: userAccount,
    ),
  );
  final host = context.mounted ? context : navigator;
  if (action == null || !host.mounted) return;
  await _applyFollowSheetAction(host, container, userId, action);
}

class _FollowActionsSheet extends ConsumerWidget {
  const _FollowActionsSheet({
    required this.userId,
    required this.userName,
    required this.userAccount,
  });

  static const _buttonSize = Size.fromHeight(ParfaitSpacing.touchMin);

  final int userId;
  final String userName;
  final String userAccount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entry = ref.watch(
      followStoreProvider.select((state) => state[userId]),
    );
    final followed = entry?.shown ?? false;
    final restrict = entry?.restrict;
    final theme = ParfaitTheme.of(context);
    final contentMaxWidth = MediaQuery.widthOf(context) >= AppBreakpoints.large
        ? ContentWidths.form
        : double.infinity;
    void pick(_FollowSheetAction action) => Navigator.of(context).pop(action);
    Widget tonal(String key, _FollowSheetAction action) => ParfaitButton.tonal(
      expand: true,
      minSize: _buttonSize,
      onPressed: () => pick(action),
      child: Text(_followText(context, key)),
    );
    final actions = followed
        ? [
            if (restrict != FollowRestrict.private)
              tonal('followSwitchToPrivate', _FollowSheetAction.followPrivate),
            if (restrict != FollowRestrict.public)
              tonal('followSwitchToPublic', _FollowSheetAction.followPublic),
            tonal('unfollow', _FollowSheetAction.unfollow),
          ]
        : [
            ParfaitButton.primary(
              expand: true,
              minSize: _buttonSize,
              onPressed: () => pick(_FollowSheetAction.followPublic),
              child: Text(_followText(context, 'followPublicAction')),
            ),
            tonal('followPrivately', _FollowSheetAction.followPrivate),
          ];
    return Align(
      alignment: Alignment.topCenter,
      heightFactor: 1.0,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: contentMaxWidth),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            ParfaitSpacing.xl,
            ParfaitSpacing.lg,
            ParfaitSpacing.xl,
            ParfaitSpacing.xl,
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MergeSemantics(
                  child: Semantics(
                    header: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(userName, style: theme.typography.titleMedium),
                        if (userAccount.isNotEmpty)
                          Text(
                            userAccount,
                            style: theme.typography.bodySmall.copyWith(
                              color: theme.colors.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: ParfaitSpacing.lg),
                for (final (index, action) in actions.indexed) ...[
                  if (index > 0) const SizedBox(height: ParfaitSpacing.sm),
                  action,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _followText(BuildContext context, String key) =>
    l10nLookup(context.l10n, key);
