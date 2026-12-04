import 'package:material_ui/material_ui.dart';

import '../ui/controls/parfait_button.dart';
import '../ui/controls/parfait_calendar.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/theme/surface_scope.dart';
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
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;

    return SurfaceScope(
      level: SurfaceLevel.floating,
      elevated: true,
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
                accentColor: colors.accentFill,
                onAccentColor: colors.onAccent,
                textPrimary: colors.textPrimary,
                textSecondary: colors.textSecondary,
                textDisabled: colors.textTertiary,
                hoverColor: colors.hoverOverlay,
                highlightColor: colors.pressOverlay,
                headerStyle: theme.typography.titleSmall.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                weekdayStyle: theme.typography.labelSmall,
                dayStyle: theme.typography.bodyMedium,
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
                  ParfaitButton.quiet(
                    compact: true,
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(l10n.cancelButtonLabel),
                  ),
                  ParfaitButton.primary(
                    compact: true,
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
