import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../../core/entity/illust_entity.dart';
import '../../../core/mute/mute_predicate.dart';
import '../../../core/mute/mute_store.dart';
import '../../../l10n/app_localizations.dart';
import '../../icons/app_icons.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../feed/muted_cover.dart';

/// Provider access for a [CardAction]'s icon and label.
///
/// The long-press sheet builds its rows under a [WidgetRef], so [watch]
/// keeps an open sheet following the store (a list still loading lands and
/// the entry renames). A pointer menu is built from a secondary click,
/// outside build, with a [ProviderContainer]; there [watch] is a one-off
/// read of the state at opening — nothing can change under the open menu,
/// since selecting an entry closes it first.
abstract interface class CardActionState {
  factory CardActionState.ofRef(WidgetRef ref) = _RefCardActionState;
  factory CardActionState.ofContainer(ProviderContainer container) =
      _ContainerCardActionState;

  T watch<T>(ProviderListenable<T> provider);
}

final class _RefCardActionState implements CardActionState {
  _RefCardActionState(this.ref);

  final WidgetRef ref;

  @override
  T watch<T>(ProviderListenable<T> provider) => ref.watch(provider);
}

final class _ContainerCardActionState implements CardActionState {
  _ContainerCardActionState(this.container);

  final ProviderContainer container;

  @override
  T watch<T>(ProviderListenable<T> provider) => container.read(provider);
}

/// One entry in the card long-press menu. Actions are thin app-layer
/// adapters over core providers — core domains never know the menu exists,
/// and new domains (mute-system registers its block entries later) only
/// append instances to [illustCardActionsProvider].
abstract class CardAction {
  const CardAction();

  /// Stable identifier for tests and analytics.
  String get id;

  /// Icon for the entity's current state (e.g. filled vs outline heart).
  IconData iconFor(CardActionState state, IllustEntity entity);

  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  );

  /// Runs after the sheet or menu has been popped. [context] is the card's
  /// own — the presentation's context is already unmounted at this point —
  /// and [container] outlives the card, so a refresh landing underneath the
  /// open presentation cannot take the providers away.
  Future<void> run(
    BuildContext context,
    ProviderContainer container,
    IllustEntity entity,
  );
}

/// Stateless [CardAction] with a fixed icon and label.
abstract class StaticCardAction extends CardAction {
  const StaticCardAction();

  IconData get icon;
  String label(AppLocalizations l10n);

  @override
  IconData iconFor(CardActionState state, IllustEntity entity) => icon;

  @override
  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  ) => label(l10n);
}

/// Boolean-toggled [CardAction] switching icon/label on [isActive].
abstract class ToggleCardAction extends CardAction {
  const ToggleCardAction();

  bool isActive(CardActionState state, IllustEntity entity);
  IconData get activeIcon;
  IconData get inactiveIcon;
  String activeLabel(AppLocalizations l10n);
  String inactiveLabel(AppLocalizations l10n);

  @override
  IconData iconFor(CardActionState state, IllustEntity entity) =>
      isActive(state, entity) ? activeIcon : inactiveIcon;

  @override
  String labelFor(
    CardActionState state,
    IllustEntity entity,
    AppLocalizations l10n,
  ) => isActive(state, entity) ? activeLabel(l10n) : inactiveLabel(l10n);
}

/// Whether [entity]'s preview cover must remain hidden in action overlays.
bool watchIllustCoverMuted(WidgetRef ref, IllustEntity entity) =>
    ref.watch(effectiveMutesProvider.select((s) => muteHitFor(entity, s))) !=
        null &&
    !ref.watch(
      revealedMuteIdsProvider.select((ids) => ids.contains(entity.id)),
    );

/// Placeholder surface shown when an illust preview is muted or lacks a URL.
Widget buildCardActionMutedPlaceholder(
  BuildContext context, {
  required bool muted,
}) {
  final colors = ParfaitTheme.colorsOf(context);
  return ColoredBox(
    color: colors.surfaces.inset,
    child: Center(
      child: Icon(
        muted ? AppIcons.eyeOff : AppIcons.illust,
        color: colors.textSecondary,
      ),
    ),
  );
}

/// Shared title + author header block for card action overlays.
class CardActionEntityHeader extends StatelessWidget {
  const CardActionEntityHeader({super.key, required this.entity});

  final IllustEntity entity;

  @override
  Widget build(BuildContext context) {
    final typography = ParfaitTheme.typographyOf(context);
    return MergeSemantics(
      child: Semantics(
        header: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              entity.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: typography.titleMedium,
            ),
            Text(
              entity.user.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: typography.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
