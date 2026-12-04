import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../../l10n/context.dart';

/// Locale-aware display formats. Every user-visible date and number goes
/// through here; data formats (search parameters, file names) do not.
abstract final class AppFormat {
  /// `DateFormat.yMMMd` in the app locale: zh「2026年10月4日」,
  /// en "Oct 4, 2026". [withTime] appends `Hm`.
  static String date(
    BuildContext context,
    DateTime value, {
    bool withTime = false,
  }) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final pattern = _dates[(locale, withTime)] ??= withTime
        ? DateFormat.yMMMd(locale).add_Hm()
        : DateFormat.yMMMd(locale);
    return pattern.format(value.toLocal());
  }

  /// 刚刚 / N 分钟前 / N 小时前 / N 天前, then [date]. [now] is for tests.
  static String relative(
    BuildContext context,
    DateTime value, {
    DateTime? now,
  }) {
    final l10n = context.l10n;
    final diff = (now ?? DateTime.now()).difference(value);
    if (diff < const Duration(minutes: 1)) return l10n.timeJustNow;
    if (diff < const Duration(hours: 1)) {
      return l10n.timeMinutesAgo(diff.inMinutes);
    }
    if (diff < const Duration(days: 1)) {
      return l10n.timeHoursAgo(diff.inHours);
    }
    if (diff < const Duration(days: 7)) {
      return l10n.timeDaysAgo(diff.inDays);
    }
    return date(context, value);
  }

  /// `NumberFormat.compact` at two significant digits: zh「1.2万」,
  /// en "12K", ru "12 тыс.".
  static String count(BuildContext context, int value) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final format = _counts[locale] ??= NumberFormat.compact(locale: locale)
      ..significantDigits = 2;
    return format.format(value);
  }

  /// [value] to one decimal in the locale's separator: en "0.8", ru "0,8".
  static String decimal(BuildContext context, double value) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final format = _decimals[locale] ??= NumberFormat.decimalPatternDigits(
      locale: locale,
      decimalDigits: 1,
    );
    return format.format(value);
  }

  /// Localized month & year header: zh「2026年10月」, en "October 2026".
  static String monthYear(BuildContext context, DateTime value) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final format = _monthYears[locale] ??= DateFormat.yMMMM(locale);
    return format.format(DateTime(value.year, value.month));
  }

  /// Localized 4-digit year label.
  static String year(BuildContext context, int year) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final format = _years[locale] ??= DateFormat.y(locale);
    return format.format(DateTime(year));
  }

  /// Localized abbreviated month label (`month` in 1..12).
  static String shortMonth(BuildContext context, int month) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final format = _shortMonths[locale] ??= DateFormat.MMM(locale);
    return format.format(DateTime(2000, month));
  }

  /// Narrow weekday labels ordered from the locale's first day of the week
  /// (`firstDayOfWeek`: 0 = Sunday, 1 = Monday, ..., 6 = Saturday).
  static ({List<String> labels, int firstDayOfWeek}) weekdayHeaders(
    BuildContext context,
  ) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    return _weekdayHeaders[locale] ??= _buildWeekdayHeaders(locale);
  }

  static ({List<String> labels, int firstDayOfWeek}) _buildWeekdayHeaders(
    String locale,
  ) {
    final symbols = DateFormat.E(locale).dateSymbols;
    // intl's FIRSTDAYOFWEEK uses 0 = Monday .. 6 = Sunday; convert to
    // Dart-friendly 0 = Sunday .. 6 = Saturday so weekday % 7 maps directly.
    final firstDayOfWeek = (symbols.FIRSTDAYOFWEEK + 1) % 7;
    final narrow = symbols.STANDALONENARROWWEEKDAYS;
    final labels = [
      for (var i = 0; i < 7; i++) narrow[(firstDayOfWeek + i) % 7],
    ];
    return (labels: labels, firstDayOfWeek: firstDayOfWeek);
  }

  // Formats by locale: building one parses the locale's patterns, and
  // feed rows format counts in every build.
  static final _dates = <(String, bool), DateFormat>{};
  static final _counts = <String, NumberFormat>{};
  static final _decimals = <String, NumberFormat>{};
  static final _monthYears = <String, DateFormat>{};
  static final _years = <String, DateFormat>{};
  static final _shortMonths = <String, DateFormat>{};
  static final _weekdayHeaders =
      <String, ({List<String> labels, int firstDayOfWeek})>{};
}
