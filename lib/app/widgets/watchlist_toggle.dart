import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/watchlist/watchlist_actions.dart';
import '../../core/watchlist/watchlist_models.dart';
import '../../core/watchlist/watchlist_store.dart';
import '../../l10n/context.dart';
import '../haptics/app_haptics.dart';
import '../icons/app_icons.dart';
import '../motion/state_icon_switcher.dart';
import '../ui/controls/parfait_button.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'errors/error_details.dart';
import 'fit_label.dart';

/// Shared 追更/取消追更 toggle for series surfaces (`0` `material_ui`).
class WatchlistToggle extends ConsumerWidget {
  const WatchlistToggle({
    super.key,
    required this.seriesKey,
    this.detailAdded,
    this.iconOnly = false,
  });

  final WatchlistKey seriesKey;
  final bool? detailAdded;
  final bool iconOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = seriesKey;
    final entry = ref.watch(
      watchlistStoreProvider.select((state) => state[key]),
    );
    if (detailAdded != null && entry == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref
            .read(watchlistStoreProvider.notifier)
            .observeRemote(key, added: detailAdded);
      });
    }
    final added = entry?.shown ?? detailAdded ?? false;
    final label = added
        ? context.l10n.watchlistRemove
        : context.l10n.watchlistAdd;
    final iconData = added ? AppIcons.watchlistAdded : AppIcons.watchlistAdd;

    if (iconOnly) {
      return ParfaitButton.iconCircle(
        icon: iconData,
        tooltip: label,
        highlighted: added,
        onPressed: () => _toggle(context, ref, key),
      );
    }
    final l10n = context.l10n;
    final reservedLabelWidth = LabelFit.maxWidth(context, [
      l10n.watchlistAdd,
      l10n.watchlistRemove,
    ], ParfaitTheme.typographyOf(context).labelLarge);
    return ParfaitButton.tonal(
      onPressed: () => _toggle(context, ref, key),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          StateIconSwitcher(value: added, child: Icon(iconData, size: 18)),
          const SizedBox(width: ParfaitSpacing.sm),
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: reservedLabelWidth),
              child: Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggle(
    BuildContext context,
    WidgetRef ref,
    WatchlistKey key,
  ) async {
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.watchlistFailed,
    );
    final store = ref.read(watchlistStoreProvider.notifier);
    final shown = store.entryOf(key)?.shown ?? detailAdded ?? false;
    shown ? AppHaptics.toggleOff() : AppHaptics.toggleOn();
    await ref.read(watchlistActionsProvider).toggle(key);
    if (store.entryOf(key)?.error case final error?) {
      AppHaptics.error();
      reportFailure(error);
    }
  }
}
