import 'package:flutter/widgets.dart';

import '../../app/format/app_format.dart';
import '../../app/motion/app_overlays.dart';
import '../../app/ui/ui.dart';
import '../../core/illust/ranking_repository.dart';
import '../../l10n/context.dart';

/// Opens the ranking date picker on [date] (null is the latest). Days
/// outside pixiv's ranking history (before the first ranking, today or
/// later in Japan) cannot be picked.
Future<void> pickRankingDate(
  BuildContext context, {
  required DateTime? date,
  required ValueChanged<DateTime> onPicked,
}) async {
  final lastDate = rankingLastDate();
  final picked = await showAppDatePicker(
    context: context,
    firstDate: rankingFirstDate,
    lastDate: lastDate,
    initialDate: date ?? lastDate,
  );
  if (picked != null) onPicked(picked);
}

/// The sheet's date row value: "latest" or the ranking day on screen.
String rankingDateText(BuildContext context, DateTime? date) => switch (date) {
  null => context.l10n.rankingLatest,
  final date => AppFormat.date(context, date),
};

/// The bar under the mode tabs while a past ranking is shown: which day it
/// is, and the way back to the latest ranking. It sits at the top of the
/// page body rather than in the app bar so a long label (large text, narrow
/// screens) can wrap instead of being cut.
class RankingDateBar extends StatelessWidget {
  const RankingDateBar({
    super.key,
    required this.date,
    required this.onBackToLatest,
    this.onPickDate,
  });

  static const minHeight = 40.0;

  final DateTime date;
  final VoidCallback onBackToLatest;
  final VoidCallback? onPickDate;

  @override
  Widget build(BuildContext context) {
    final parfait = ParfaitTheme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: double.infinity,
        minHeight: minHeight,
      ),
      child: Padding(
        // The button's label, not its 8dp quiet padding, ends on the margin.
        padding: const EdgeInsetsDirectional.only(
          start: ParfaitSpacing.lg,
          end: ParfaitSpacing.sm,
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          runAlignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: ParfaitSpacing.sm,
          children: [
            Text(
              context.l10n.rankingDateLabel(AppFormat.date(context, date)),
              style: parfait.typography.bodyMedium.copyWith(
                color: parfait.colors.textSecondary,
              ),
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (onPickDate != null)
                  ParfaitButton.quiet(
                    onPressed: onPickDate,
                    child: Text(context.l10n.rankingPickDate),
                  ),
                ParfaitButton.quiet(
                  onPressed: onBackToLatest,
                  child: Text(context.l10n.rankingBackToLatest),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
