import 'package:material_ui/material_ui.dart';

import '../theme/func_semantic_tokens.dart';
import '../ui/controls/parfait_calendar.dart';
import '../ui/tokens/parfait_spacing.dart';

/// Shared native calendar dialog returned by `showAppDatePicker`.
///
/// Operates on local calendar dates and returns a non-UTC local [DateTime].
class AppDatePickerDialog extends StatefulWidget {
  const AppDatePickerDialog({
    super.key,
    required this.firstDate,
    required this.lastDate,
    required this.initialDate,
  });

  final DateTime firstDate;
  final DateTime lastDate;
  final DateTime initialDate;

  @override
  State<AppDatePickerDialog> createState() => _AppDatePickerDialogState();
}

class _AppDatePickerDialogState extends State<AppDatePickerDialog> {
  late final DateTime _first = _dayOnly(widget.firstDate);
  late final DateTime _last = _dayOnly(widget.lastDate);
  late final DateTime _today = _clamp(_dayOnly(DateTime.now()));
  late DateTime _selected = _clamp(_dayOnly(widget.initialDate));

  static DateTime _dayOnly(DateTime date) =>
      DateTime(date.year, date.month, date.day);

  DateTime _clamp(DateTime day) {
    if (day.isBefore(_first)) return _first;
    if (day.isAfter(_last)) return _last;
    return day;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = FuncSemanticTokens.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final hoverColor = tokens.contentPrimary.withValues(
      alpha: dark ? 0.08 : 0.05,
    );
    final highlightColor = tokens.contentPrimary.withValues(
      alpha: dark ? 0.14 : 0.09,
    );

    return Material(
      type: MaterialType.transparency,
      child: SingleChildScrollView(
        child: Padding(
          padding: ParfaitSpacing.allLg,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ParfaitCalendar(
                firstDate: _first,
                lastDate: _last,
                selectedDate: _selected,
                today: _today,
                accentColor: scheme.primary,
                onAccentColor: scheme.onPrimary,
                textPrimary: tokens.contentPrimary,
                textSecondary: tokens.contentSecondary,
                textDisabled: tokens.contentTertiary,
                hoverColor: hoverColor,
                highlightColor: highlightColor,
                headerStyle: (theme.textTheme.titleSmall ?? tokens.title)
                    .copyWith(fontWeight: FontWeight.w600),
                weekdayStyle: theme.textTheme.labelSmall ?? tokens.caption,
                dayStyle: theme.textTheme.bodyMedium ?? tokens.body,
                previousMonthLabel: l10n.previousMonthTooltip,
                nextMonthLabel: l10n.nextMonthTooltip,
                onSelected: (picked) => setState(() => _selected = picked),
              ),
              const SizedBox(height: ParfaitSpacing.md),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: ParfaitSpacing.sm,
                overflowSpacing: ParfaitSpacing.sm,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(l10n.cancelButtonLabel),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(
                      DateTime(_selected.year, _selected.month, _selected.day),
                    ),
                    child: Text(l10n.okButtonLabel),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
