import 'dart:async';
import 'dart:math' as math;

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

  String _text(BuildContext context, String key) => _followText(context, key);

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

    final actions = [
      for (final (icon, key, action) in _followActionSpecs(followed, restrict))
        DisplayAction(
          icon: icon,
          label: _followText(context, key),
          onSelected: () => run(action),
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
    final pending = entry?.pending;
    final effectiveRestrict =
        pending != null &&
            pending.kind == FollowOperationKind.add &&
            entry?.wish == true
        ? pending.restrict
        : entry?.restrict;
    final isPrivate = followed && effectiveRestrict == FollowRestrict.private;
    final unsettled = entry?.isUnsettled ?? false;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final l10n = context.l10n;
    final semanticLabel = isPrivate
        ? l10n.followedPrivately
        : _text(context, followed ? 'followed' : 'follow');
    final baseMinSize = widget.compact
        ? const Size(96, 36)
        : const Size(116, 42);
    final onLongPress = unsettled ? null : () => _showActionsSheet(context);
    final fg = followed ? colors.accentText : colors.onAccent;
    final bg = followed ? colors.accentSoft : colors.accentFill;
    final labelStyle = theme.typography.labelLarge.copyWith(
      fontWeight: FontWeight.w600,
      color: fg,
    );
    final measuredStyle = LabelFit.paintedStyle(context, labelStyle);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final (labelFade, labelCurve) = MotionTokens.springCurve(
      context,
      MotionSpring.effectsFast,
    );
    const lockSize = 13.0;
    const lockGap = ParfaitSpacing.xxs;
    double measure(String text) => LabelFit.measureLabel(
      text,
      measuredStyle,
      textScaler,
      textDirection,
      locale: locale,
    );
    final followWidth = measure(l10n.follow);
    final followedWidth = measure(l10n.followed);
    final privateWidth = measure(l10n.followedPrivately);
    final button = LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = constraints.maxWidth - 2 * _labelPadding;
        final canShowLock =
            !constraints.maxWidth.isFinite ||
            contentWidth >= lockSize + lockGap + 48;
        final showLock = isPrivate && canShowLock;
        final widestContent = math.max(
          followWidth,
          math.max(
            followedWidth,
            privateWidth + (canShowLock ? lockSize + lockGap : 0),
          ),
        );
        final maxCap = widget.compact ? 140.0 : 156.0;
        final naturalWidth = math.max(
          baseMinSize.width,
          (widestContent + 2 * _labelPadding + 1).ceilToDouble(),
        );
        final reservedWidth = math.min(naturalWidth, maxCap);
        final effectiveWidth = constraints.maxWidth.isFinite
            ? math.min(reservedWidth, constraints.maxWidth)
            : reservedWidth;
        final effectiveContentWidth = math.max(
          0.0,
          effectiveWidth - 2 * _labelPadding,
        );
        final minSize = Size(effectiveWidth, baseMinSize.height);
        final label = FitLabel(
          semanticLabel,
          fit: LabelFit.group(
            labels: [semanticLabel],
            style: measuredStyle,
            textScaler: textScaler,
            textDirection: textDirection,
            slotWidth: showLock
                ? effectiveContentWidth - lockSize - lockGap
                : effectiveContentWidth,
            locale: locale,
          ),
        );
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: ParfaitSpacing.touchMin),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: minSize.width,
                maxWidth: minSize.width,
                minHeight: minSize.height,
              ),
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
                            transitionBuilder: DirectFadeTransition.builder,
                            child: DefaultTextStyle.merge(
                              key: ValueKey((followed, isPrivate)),
                              style: labelStyle,
                              child: showLock
                                  ? Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          AppIcons.lock,
                                          size: lockSize,
                                          color: fg,
                                        ),
                                        const SizedBox(width: lockGap),
                                        constraints.maxWidth.isFinite
                                            ? Flexible(child: label)
                                            : label,
                                      ],
                                    )
                                  : label,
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
      },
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

List<(IconData, String, _FollowSheetAction)> _followActionSpecs(
  bool followed,
  FollowRestrict? restrict,
) => followed
    ? [
        if (restrict != FollowRestrict.private)
          (
            AppIcons.lock,
            'followSwitchToPrivate',
            _FollowSheetAction.followPrivate,
          ),
        if (restrict != FollowRestrict.public)
          (
            AppIcons.follow,
            'followSwitchToPublic',
            _FollowSheetAction.followPublic,
          ),
        (AppIcons.userOff, 'unfollow', _FollowSheetAction.unfollow),
      ]
    : const [
        (
          AppIcons.follow,
          'followPublicAction',
          _FollowSheetAction.followPublic,
        ),
        (AppIcons.lock, 'followPrivately', _FollowSheetAction.followPrivate),
      ];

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
    final actions = [
      for (final (_, key, action) in _followActionSpecs(followed, restrict))
        (!followed && action == _FollowSheetAction.followPublic
            ? ParfaitButton.primary
            : ParfaitButton.tonal)(
          expand: true,
          minSize: _buttonSize,
          onPressed: () => pick(action),
          child: Text(_followText(context, key)),
        ),
    ];
    return Align(
      alignment: Alignment.topCenter,
      heightFactor: 1.0,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: contentMaxWidth),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            ParfaitSpacing.lgPlus,
            ParfaitSpacing.lg,
            ParfaitSpacing.lgPlus,
            ParfaitSpacing.lgPlus,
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
