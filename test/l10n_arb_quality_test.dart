import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/l10n/app_localizations.dart';

typedef _Bundle = Map<String, dynamic>;

_Bundle _read(String locale) =>
    jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync()) as _Bundle;

Set<String> _keys(_Bundle bundle) =>
    bundle.keys.where((key) => !key.startsWith('@')).toSet();

Map<String, String> _types(_Bundle bundle, String key) {
  final metadata = bundle['@$key'] as _Bundle?;
  final placeholders = metadata?['placeholders'] as _Bundle? ?? const {};
  return {
    for (final entry in placeholders.entries)
      entry.key: entry.value['type'] as String,
  };
}

// With Flutter's default ARB escaping, braces alternate between an argument
// and its plural/select branch. A branch may contain further arguments.
Set<String> _arguments(String message) {
  final names = <String>{};
  final argument = RegExp(r'\s*(\w+)\s*[,}]');
  var depth = 0;
  for (final match in RegExp(r'[{}]').allMatches(message)) {
    if (match[0] == '}') {
      depth--;
      if (depth < 0) fail('Unexpected closing brace in $message');
    } else {
      if (depth.isEven) {
        final name = argument.matchAsPrefix(message, match.end);
        if (name == null) fail('Invalid argument in $message');
        names.add(name[1]!);
      }
      depth++;
    }
  }
  if (depth != 0) fail('Unbalanced braces in $message');
  return names;
}

void main() {
  final template = _read('en');
  final keys = _keys(template);
  for (final locale in ['en', 'zh_Hans', 'zh_Hant', 'zh']) {
    test('$locale has complete messages and matching typed placeholders', () {
      final bundle = _read(locale);
      expect(bundle['@@locale'], locale);
      expect(_keys(bundle), keys);
      for (final key in bundle.keys.where(
        (key) => key.startsWith('@') && !key.startsWith('@@'),
      )) {
        expect(
          keys,
          contains(key.substring(1)),
          reason: 'Orphan metadata $key',
        );
      }
      for (final key in keys) {
        final message = bundle[key] as String;
        expect(message.trim(), isNotEmpty, reason: key);
        expect(message, isNot(contains('\u00b7')), reason: key);
        final types = _types(template, key);
        expect(_arguments(message), types.keys.toSet(), reason: key);
        // Flutter inherits placeholder metadata from the template when absent.
        if (bundle.containsKey('@$key')) {
          expect(_types(bundle, key), types, reason: key);
        }
      }
      // These messages are indexed by the UI after splitting on a pipe.
      for (final key in const [
        'themeSchemeNames',
        'paletteSchemeDescriptions',
        'reminderVariableLabels',
        'reminderWeekdayNames',
        'reminderFilterWeekdays',
      ]) {
        final labels = (bundle[key] as String).split('|');
        final expected = (template[key] as String).split('|');
        expect(labels, hasLength(expected.length), reason: key);
        expect(
          labels.map((s) => s.trim()),
          everyElement(isNotEmpty),
          reason: key,
        );
      }
    });
  }

  test('bare Chinese has a consistent simplified fallback', () {
    expect(
      _read('zh')..remove('@@locale'),
      _read('zh_Hans')..remove('@@locale'),
    );
    final bare = lookupAppLocalizations(const Locale('zh'));
    expect(bare.navGrid, '课表');
    expect(bare.reminderTitle, '通知标题');
  });

  test('lookup and stored preferences agree on script, then region', () {
    expect(localeFromStorage(null), defaultLocale);
    expect(defaultLocale.scriptCode, 'Hant');
    for (final (locale, script) in const [
      (Locale('zh'), 'Hans'),
      (Locale('zh', 'CN'), 'Hans'),
      (Locale('zh', 'HK'), 'Hant'),
      (Locale('zh', 'MO'), 'Hant'),
      (Locale('zh', 'TW'), 'Hant'),
      (
        Locale.fromSubtags(
          languageCode: 'zh',
          scriptCode: 'Hans',
          countryCode: 'HK',
        ),
        'Hans',
      ),
      (
        Locale.fromSubtags(
          languageCode: 'zh',
          scriptCode: 'Hant',
          countryCode: 'CN',
        ),
        'Hant',
      ),
    ]) {
      final key = localeStorageKey(locale);
      expect(key, 'zh_$script', reason: locale.toString());
      expect(localeFromStorage(key).scriptCode, script);
      expect(localeFromTag(locale.toLanguageTag()).scriptCode, script);
      final strings = lookupL10n(locale);
      expect(strings.navGrid, script == 'Hant' ? '課表' : '课表');
      expect(
        strings.importErrorUnmatchedText,
        contains(script == 'Hant' ? '修正規則' : '修正规则'),
      );
    }
  });

  test('English count labels inflect each ICU argument independently', () {
    final strings = lookupL10n(const Locale('en'));
    expect(strings.reminderScheduledCount(1), '1 reminder scheduled');
    expect(strings.reminderScheduledCount(0), '0 reminders scheduled');
    expect(strings.sessionCount(1), '1 class');
    expect(strings.sessionCount(2), '2 classes');
    expect(
      strings.batchPreviewSummary(1, 2),
      '1 class will be created. 2 existing classes conflict.',
    );
    expect(
      strings.batchPreviewSummary(3, 1),
      '3 classes will be created. 1 existing class conflicts.',
    );
    expect(
      strings.notificationNextDayBody(1, '08:45'),
      '1 class tomorrow. First class at 08:45.',
    );
  });
}
