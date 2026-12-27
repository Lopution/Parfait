import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show
        WidgetsLocalizationEn,
        WidgetsLocalizationJa,
        WidgetsLocalizationRu,
        WidgetsLocalizationZh;
// Material and Cupertino's own delegates load the date data through it too.
// ignore: implementation_imports
import 'package:flutter_localizations/src/utils/date_localizations.dart';
import 'package:intl/intl.dart' as intl;
import 'package:material_ui/material_ui.dart';

import 'app_localizations.dart';

/// The app's strings, and the framework's in the app's languages only.
///
/// `Global{Material,Cupertino,Widgets}Localizations.delegate` pick a
/// translation through a switch over every language Flutter ships, which
/// keeps all ~80 of them in the build (0.1 MB of the APK). These delegates
/// name the four classes the app's supported locales resolve to: zh_CN,
/// en_US, ja_JP and ru_RU have no regional variant of their own.
const appLocalizationsDelegates = <LocalizationsDelegate<dynamic>>[
  AppLocalizations.delegate,
  _AppDelegate<MaterialLocalizations>(_loadMaterial),
  _AppDelegate<CupertinoLocalizations>(_loadCupertino),
  _AppDelegate<WidgetsLocalizations>(_loadWidgets),
];

const _languages = {'zh', 'en', 'ja', 'ru'};

T _pickLocale<T>(
  Locale locale, {
  required T zh,
  required T ja,
  required T ru,
  required T en,
}) => switch (locale.languageCode) {
  'zh' => zh,
  'ja' => ja,
  'ru' => ru,
  _ => en,
};

/// The locale the formats use, once the date data is loaded; intl falls
/// back to the language when it has no data for the region.
String _formatLocale(Locale locale) {
  loadDateIntlDataIfNotLoaded();
  return intl.Intl.canonicalizedLocale(locale.toString());
}

MaterialLocalizations _loadMaterial(Locale locale) {
  final create = _pickLocale(
    locale,
    zh: MaterialLocalizationZh.new,
    ja: MaterialLocalizationJa.new,
    ru: MaterialLocalizationRu.new,
    en: MaterialLocalizationEn.new,
  );
  final name = _formatLocale(locale);
  return create(
    fullYearFormat: intl.DateFormat.y(name),
    compactDateFormat: intl.DateFormat.yMd(name),
    shortDateFormat: intl.DateFormat.yMMMd(name),
    mediumDateFormat: intl.DateFormat.MMMEd(name),
    longDateFormat: intl.DateFormat.yMMMMEEEEd(name),
    yearMonthFormat: intl.DateFormat.yMMMM(name),
    shortMonthDayFormat: intl.DateFormat.MMMd(name),
    decimalFormat: intl.NumberFormat.decimalPattern(name),
    twoDigitZeroPaddedFormat: intl.NumberFormat('00', name),
  );
}

CupertinoLocalizations _loadCupertino(Locale locale) {
  final create = _pickLocale(
    locale,
    zh: CupertinoLocalizationZh.new,
    ja: CupertinoLocalizationJa.new,
    ru: CupertinoLocalizationRu.new,
    en: CupertinoLocalizationEn.new,
  );
  final name = _formatLocale(locale);
  return create(
    fullYearFormat: intl.DateFormat.y(name),
    dayFormat: intl.DateFormat.d(name),
    weekdayFormat: intl.DateFormat.E(name),
    mediumDateFormat: intl.DateFormat.MMMEd(name),
    singleDigitHourFormat: intl.DateFormat('HH', name),
    singleDigitMinuteFormat: intl.DateFormat.m(name),
    doubleDigitMinuteFormat: intl.DateFormat('mm', name),
    singleDigitSecondFormat: intl.DateFormat.s(name),
    decimalFormat: intl.NumberFormat.decimalPattern(name),
  );
}

WidgetsLocalizations _loadWidgets(Locale locale) => _pickLocale(
  locale,
  zh: const WidgetsLocalizationZh(),
  ja: const WidgetsLocalizationJa(),
  ru: const WidgetsLocalizationRu(),
  en: const WidgetsLocalizationEn(),
);

class _AppDelegate<T> extends LocalizationsDelegate<T> {
  const _AppDelegate(this._load);

  final T Function(Locale locale) _load;

  @override
  bool isSupported(Locale locale) => _languages.contains(locale.languageCode);

  @override
  Future<T> load(Locale locale) => SynchronousFuture(_load(locale));

  @override
  bool shouldReload(_AppDelegate<T> old) => false;
}
