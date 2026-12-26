import 'package:flutter/widgets.dart';

import '../../format/app_format.dart';
import '../../icons/ui_icons.dart';
import '../../motion/hero_chrome.dart' show DirectFadeTransition;
import '../../motion/motion_tokens.dart';
import '../primitives/parfait_tappable.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

enum _CalendarView { days, yearMonth }

/// Native Parfait localized calendar grid with quick year/month jump.
///
/// Operates purely on local calendar dates (`year, month, day`), enforces
/// `[firstDate, lastDate]` bounds, and renders with continuous superellipse
/// cells and tabular numerals across all four app locales.
class ParfaitCalendar extends StatefulWidget {
  const ParfaitCalendar({
    super.key,
    required this.firstDate,
    required this.lastDate,
    required this.selectedDate,
    required this.onSelected,
    required this.accentColor,
    required this.onAccentColor,
    required this.textPrimary,
    required this.textSecondary,
    required this.textDisabled,
    required this.hoverColor,
    required this.highlightColor,
    required this.headerStyle,
    required this.weekdayStyle,
    required this.dayStyle,
    required this.previousMonthLabel,
    required this.nextMonthLabel,
    this.today,
  });

  final DateTime firstDate;
  final DateTime lastDate;
  final DateTime selectedDate;
  final DateTime? today;
  final ValueChanged<DateTime> onSelected;
  final Color accentColor;
  final Color onAccentColor;
  final Color textPrimary;
  final Color textSecondary;
  final Color textDisabled;
  final Color hoverColor;
  final Color highlightColor;
  final TextStyle headerStyle;
  final TextStyle weekdayStyle;
  final TextStyle dayStyle;
  final String previousMonthLabel;
  final String nextMonthLabel;

  @override
  State<ParfaitCalendar> createState() => _ParfaitCalendarState();
}

class _ParfaitCalendarState extends State<ParfaitCalendar> {
  late DateTime _displayedMonth;
  _CalendarView _view = _CalendarView.days;
  int _stepDirection = 1;
  bool _wasViewSwitch = false;

  static DateTime _dayOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  DateTime get _first => _dayOnly(widget.firstDate);
  DateTime get _last => _dayOnly(widget.lastDate);
  DateTime get _selected => _clamp(_dayOnly(widget.selectedDate));
  DateTime? get _today => widget.today == null ? null : _dayOnly(widget.today!);

  DateTime _clamp(DateTime d) {
    if (d.isBefore(_first)) return _first;
    if (d.isAfter(_last)) return _last;
    return d;
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  bool _isInRange(DateTime day) => !day.isBefore(_first) && !day.isAfter(_last);

  bool _canStepMonth(int delta) {
    final candidate = DateTime(
      _displayedMonth.year,
      _displayedMonth.month + delta,
    );
    final candidateEnd = DateTime(candidate.year, candidate.month + 1, 0);
    return !candidateEnd.isBefore(_first) && !candidate.isAfter(_last);
  }

  bool _isMonthInRange(int year, int month) {
    final start = DateTime(year, month);
    final end = DateTime(year, month + 1, 0);
    return !end.isBefore(_first) && !start.isAfter(_last);
  }

  void _stepMonth(int delta) {
    if (!_canStepMonth(delta)) return;
    setState(() {
      _stepDirection = delta < 0 ? -1 : 1;
      _wasViewSwitch = false;
      _displayedMonth = DateTime(
        _displayedMonth.year,
        _displayedMonth.month + delta,
      );
    });
  }

  void _stepYear(int delta) {
    final nextYear = (_displayedMonth.year + delta).clamp(
      _first.year,
      _last.year,
    );
    if (nextYear == _displayedMonth.year) return;
    final minMonth = nextYear == _first.year ? _first.month : 1;
    final maxMonth = nextYear == _last.year ? _last.month : 12;
    final nextMonth = _displayedMonth.month.clamp(minMonth, maxMonth);
    setState(() {
      _stepDirection = delta < 0 ? -1 : 1;
      _wasViewSwitch = false;
      _displayedMonth = DateTime(nextYear, nextMonth);
    });
  }

  @override
  void initState() {
    super.initState();
    final initial = _selected;
    _displayedMonth = DateTime(initial.year, initial.month);
  }

  @override
  void didUpdateWidget(covariant ParfaitCalendar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isSameDay(oldWidget.selectedDate, widget.selectedDate)) {
      final next = _selected;
      final diff =
          (next.year * 12 + next.month) -
          (_displayedMonth.year * 12 + _displayedMonth.month);
      if (diff != 0) {
        _stepDirection = diff > 0 ? 1 : -1;
        _wasViewSwitch = false;
      }
      _displayedMonth = DateTime(next.year, next.month);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canPrev = _view == _CalendarView.days
        ? _canStepMonth(-1)
        : _displayedMonth.year > _first.year;
    final canNext = _view == _CalendarView.days
        ? _canStepMonth(1)
        : _displayedMonth.year < _last.year;

    final headerLabel = _view == _CalendarView.days
        ? AppFormat.monthYear(context, _displayedMonth)
        : AppFormat.year(context, _displayedMonth.year);
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.spatialFast,
    );
    final bodyKey = _view == _CalendarView.days
        ? ValueKey((_view, _displayedMonth.year, _displayedMonth.month))
        : ValueKey((_view, _displayedMonth.year));
    final dir =
        (Directionality.of(context) == TextDirection.rtl ? -1 : 1) *
        _stepDirection;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: ParfaitTappable(
                  onTap: () => setState(() {
                    _wasViewSwitch = true;
                    _view = _view == _CalendarView.days
                        ? _CalendarView.yearMonth
                        : _CalendarView.days;
                  }),
                  borderRadius: ParfaitShape.control,
                  hoverColor: widget.hoverColor,
                  highlightColor: widget.highlightColor,
                  focusRingColor: widget.accentColor,
                  scaleOnPress: true,
                  minSize: const Size(0, ParfaitSpacing.touchMin),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: ParfaitSpacing.sm,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            headerLabel,
                            style: widget.headerStyle.copyWith(
                              color: widget.textPrimary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: ParfaitSpacing.xs),
                        AnimatedRotation(
                          turns: _view == _CalendarView.days ? 0.0 : 0.5,
                          duration: duration,
                          curve: curve,
                          child: Icon(
                            UiIcons.expandMore,
                            size: 16,
                            color: widget.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: ParfaitSpacing.xs),
            _NavIconButton(
              icon: UiIcons.chevronLeft,
              label: widget.previousMonthLabel,
              enabled: canPrev,
              color: widget.textPrimary,
              disabledColor: widget.textDisabled,
              hoverColor: widget.hoverColor,
              highlightColor: widget.highlightColor,
              focusRingColor: widget.accentColor,
              onTap: () =>
                  _view == _CalendarView.days ? _stepMonth(-1) : _stepYear(-1),
            ),
            _NavIconButton(
              icon: UiIcons.chevronRight,
              label: widget.nextMonthLabel,
              enabled: canNext,
              color: widget.textPrimary,
              disabledColor: widget.textDisabled,
              hoverColor: widget.hoverColor,
              highlightColor: widget.highlightColor,
              focusRingColor: widget.accentColor,
              onTap: () =>
                  _view == _CalendarView.days ? _stepMonth(1) : _stepYear(1),
            ),
          ],
        ),
        const SizedBox(height: ParfaitSpacing.sm),
        ClipRect(
          child: AnimatedSwitcher(
            duration: duration,
            switchInCurve: Curves.linear,
            switchOutCurve: Curves.linear,
            transitionBuilder: (child, animation) {
              final isIncoming = child.key == bodyKey;
              final fade = animation.drive(CurveTween(curve: Curves.easeOut));
              final Widget transitioned;
              if (_wasViewSwitch) {
                transitioned = ScaleTransition(
                  scale: Tween<double>(
                    begin: 0.96,
                    end: 1.0,
                  ).chain(CurveTween(curve: curve)).animate(animation),
                  child: DirectFadeTransition(
                    opacity: fade,
                    alwaysIncludeSemantics: true,
                    child: child,
                  ),
                );
              } else {
                final slideBegin = Offset((isIncoming ? 0.08 : -0.08) * dir, 0);
                transitioned = DirectFadeTransition(
                  opacity: fade,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: slideBegin,
                      end: Offset.zero,
                    ).chain(CurveTween(curve: curve)).animate(animation),
                    child: child,
                  ),
                );
              }
              return isIncoming
                  ? transitioned
                  : IgnorePointer(child: ExcludeSemantics(child: transitioned));
            },
            child: KeyedSubtree(
              key: bodyKey,
              child: _view == _CalendarView.days
                  ? _buildDayGrid(context)
                  : _buildMonthGrid(context),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDayGrid(BuildContext context) {
    final headers = AppFormat.weekdayHeaders(context);
    final firstOfMonth = DateTime(_displayedMonth.year, _displayedMonth.month);
    final daysInMonth = DateTime(
      _displayedMonth.year,
      _displayedMonth.month + 1,
      0,
    ).day;
    final firstWeekdaySundayZero = firstOfMonth.weekday % 7;
    final leadingBlanks =
        (firstWeekdaySundayZero - headers.firstDayOfWeek + 7) % 7;
    final totalCells = leadingBlanks + daysInMonth;
    final rowCount = (totalCells + 6) ~/ 7;
    final selected = _selected;
    final today = _today;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (final label in headers.labels)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: ParfaitSpacing.xs,
                  ),
                  child: Center(
                    child: Text(
                      label,
                      style: widget.weekdayStyle.copyWith(
                        color: widget.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: ParfaitSpacing.xs),
        for (var row = 0; row < rowCount; row++)
          Row(
            children: [
              for (var col = 0; col < 7; col++)
                Expanded(
                  child: _buildDayCell(
                    context,
                    dayNumber: row * 7 + col - leadingBlanks + 1,
                    daysInMonth: daysInMonth,
                    selected: selected,
                    today: today,
                  ),
                ),
            ],
          ),
      ],
    );
  }

  Widget _buildDayCell(
    BuildContext context, {
    required int dayNumber,
    required int daysInMonth,
    required DateTime selected,
    required DateTime? today,
  }) {
    if (dayNumber < 1 || dayNumber > daysInMonth) {
      return const SizedBox(height: 40);
    }
    final date = DateTime(
      _displayedMonth.year,
      _displayedMonth.month,
      dayNumber,
    );
    final inRange = _isInRange(date);
    final isSelected = _isSameDay(date, selected);
    final isToday = today != null && _isSameDay(date, today);

    final textColor = isSelected
        ? widget.onAccentColor
        : inRange
        ? widget.textPrimary
        : widget.textDisabled;

    return Padding(
      padding: const EdgeInsets.all(ParfaitSpacing.xxs),
      child: ParfaitTappable(
        enabled: inRange,
        selected: isSelected,
        semanticLabel: AppFormat.date(context, date),
        borderRadius: ParfaitShape.control,
        hoverColor: widget.hoverColor,
        highlightColor: widget.highlightColor,
        focusRingColor: widget.accentColor,
        scaleOnPress: true,
        onTap: inRange ? () => widget.onSelected(date) : null,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: isSelected ? widget.accentColor : null,
            shape: ParfaitShape.superellipse(
              ParfaitShape.control,
              side: isToday && !isSelected
                  ? BorderSide(color: widget.accentColor, width: 1.5)
                  : BorderSide.none,
            ),
          ),
          child: SizedBox(
            height: 36,
            child: Center(
              child: Text(
                '$dayNumber',
                style: widget.dayStyle.copyWith(
                  color: textColor,
                  fontWeight: isSelected || isToday ? FontWeight.w600 : null,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMonthGrid(BuildContext context) {
    final year = _displayedMonth.year;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var row = 0; row < 4; row++)
          Row(
            children: [
              for (var col = 0; col < 3; col++)
                Expanded(
                  child: _buildMonthCell(
                    context,
                    year: year,
                    month: row * 3 + col + 1,
                  ),
                ),
            ],
          ),
      ],
    );
  }

  Widget _buildMonthCell(
    BuildContext context, {
    required int year,
    required int month,
  }) {
    final enabled = _isMonthInRange(year, month);
    final isCurrent =
        _displayedMonth.year == year && _displayedMonth.month == month;
    return Padding(
      padding: const EdgeInsets.all(ParfaitSpacing.xs),
      child: ParfaitTappable(
        enabled: enabled,
        selected: isCurrent,
        borderRadius: ParfaitShape.control,
        hoverColor: widget.hoverColor,
        highlightColor: widget.highlightColor,
        focusRingColor: widget.accentColor,
        scaleOnPress: true,
        minSize: const Size(0, ParfaitSpacing.touchMin),
        onTap: enabled
            ? () => setState(() {
                _wasViewSwitch = true;
                _displayedMonth = DateTime(year, month);
                _view = _CalendarView.days;
              })
            : null,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: isCurrent ? widget.accentColor : null,
            shape: ParfaitShape.superellipse(ParfaitShape.control),
          ),
          child: Center(
            child: Text(
              AppFormat.shortMonth(context, month),
              style: widget.dayStyle.copyWith(
                color: isCurrent
                    ? widget.onAccentColor
                    : enabled
                    ? widget.textPrimary
                    : widget.textDisabled,
                fontWeight: isCurrent ? FontWeight.w600 : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavIconButton extends StatelessWidget {
  const _NavIconButton({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.color,
    required this.disabledColor,
    required this.hoverColor,
    required this.highlightColor,
    required this.focusRingColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final Color color;
  final Color disabledColor;
  final Color hoverColor;
  final Color highlightColor;
  final Color focusRingColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ParfaitTappable(
      enabled: enabled,
      semanticLabel: label,
      borderRadius: ParfaitShape.pill,
      hoverColor: hoverColor,
      highlightColor: highlightColor,
      focusRingColor: focusRingColor,
      scaleOnPress: true,
      minSize: const Size(ParfaitSpacing.touchMin, ParfaitSpacing.touchMin),
      onTap: enabled ? onTap : null,
      child: Center(
        child: Icon(icon, size: 18, color: enabled ? color : disabledColor),
      ),
    );
  }
}
