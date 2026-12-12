import 'package:flutter/material.dart';
import 'package:orbit/l10n/app_localizations.dart';

const defaultLocale = Locale.fromSubtags(
  languageCode: 'zh',
  scriptCode: 'Hant',
);
const _simplified = Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans');

const supportedAppLocales = [defaultLocale, _simplified, Locale('en')];

/// Whether [locale] reads as Traditional Chinese.
///
/// An explicit script wins; a bare `zh` falls back to the region, and every
/// other Chinese locale is simplified. One rule for the whole app keeps a
/// single screen from mixing simplified and traditional glyphs (zh-HK, zh-MO
/// and a bare `zh` used to resolve differently per feature).
bool isTraditionalChinese(Locale locale) {
  if (locale.languageCode != 'zh') {
    return false;
  }
  final script = locale.scriptCode;
  if (script != null) {
    return script == 'Hant';
  }
  return const {'TW', 'HK', 'MO'}.contains(locale.countryCode);
}

/// Separates list items the way readers of [locale] expect them.
String localeListSeparator(Locale locale) =>
    locale.languageCode == 'zh' ? '\u3001' : ', ';

String localeParenthetical(Locale locale, String label, String detail) =>
    locale.languageCode == 'zh' ? '$label（$detail）' : '$label ($detail)';

String localeLabelValue(Locale locale, String label, String value) =>
    locale.languageCode == 'zh' ? '$label：$value' : '$label: $value';

/// Picks [en], [hans] or [hant] for [locale] using [isTraditionalChinese].
String pickLocalized(Locale locale, String en, String hans, String hant) {
  if (locale.languageCode != 'zh') {
    return en;
  }
  return isTraditionalChinese(locale) ? hant : hans;
}

String localeStorageKey(Locale locale) {
  if (locale.languageCode == 'en') {
    return 'en';
  }
  if (locale.languageCode == 'zh' && !isTraditionalChinese(locale)) {
    return 'zh_Hans';
  }
  return 'zh_Hant';
}

/// Accept both persisted keys (zh_Hans) and notification tags (zh-HK).
Locale localeFromTag(String tag) {
  final parts = tag.trim().toLowerCase().split(RegExp('[-_]'));
  if (parts.first == 'en') return const Locale('en');
  if (parts.first != 'zh') return defaultLocale;
  final subtag = parts.elementAtOrNull(1);
  if (subtag == 'hant') return defaultLocale;
  if (subtag == 'hans') return _simplified;
  final region = subtag != null && subtag.length == 2
      ? subtag.toUpperCase()
      : null;
  return isTraditionalChinese(Locale('zh', region))
      ? defaultLocale
      : _simplified;
}

Locale localeFromStorage(String? value) =>
    value == null ? defaultLocale : localeFromTag(value);

AppLocalizations lookupL10n(Locale locale) {
  if (locale.languageCode == 'zh') {
    // The generated delegate matches Chinese by script, not by region.
    return lookupAppLocalizations(
      isTraditionalChinese(locale) ? defaultLocale : _simplified,
    );
  }
  return lookupAppLocalizations(locale);
}

String weekdayLabel(AppLocalizations l10n, int weekday) {
  switch (weekday) {
    case 1:
      return l10n.weekdayMon;
    case 2:
      return l10n.weekdayTue;
    case 3:
      return l10n.weekdayWed;
    case 4:
      return l10n.weekdayThu;
    case 5:
      return l10n.weekdayFri;
    case 6:
      return l10n.weekdaySat;
    case 7:
      return l10n.weekdaySun;
    default:
      return '';
  }
}

String languageOptionLabel(AppLocalizations l10n, Locale locale) {
  final key = localeStorageKey(locale);
  switch (key) {
    case 'en':
      return l10n.langEn;
    case 'zh_Hans':
      return l10n.langZhHans;
    default:
      return l10n.langZhHant;
  }
}
