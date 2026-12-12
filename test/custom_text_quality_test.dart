import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/deadline_batch_text.dart';
import 'package:orbit/models/deadline_text.dart';
import 'package:orbit/models/grid_action_text.dart';
import 'package:orbit/models/orbit_feature_text.dart';
import 'package:orbit/models/sync_update_text.dart';
import 'package:orbit/models/wake_text.dart';
import 'package:orbit/models/windows_reminder_text.dart';

void main() {
  const en = Locale('en');
  const hans = Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans');
  const hant = Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');

  test('deadline notifications resolve scripts before regions', () {
    for (final (tag, expected) in [
      ('en-US', en),
      ('zh', hans),
      ('zh_CN', hans),
      ('zh-SG', hans),
      ('zh_Hans_HK', hans),
      ('zh-Hant-CN', hant),
      ('zh-HK', hant),
      ('zh_MO', hant),
      ('zh-TW', hant),
    ]) {
      expect(
        DeadlineText.fromTag(tag).reminderBody('09:30'),
        DeadlineText(expected).reminderBody('09:30'),
        reason: tag,
      );
    }
  });

  test('compact labels preserve the count and local punctuation', () {
    for (final (locale, countdown, completed, pending) in [
      (en, 'Get ready (2 s)', 'Completed (2)', '2 scheduled reminders'),
      (hans, '准备倒计时 2 秒', '已完成（2）', '已安排 2 条提醒'),
      (hant, '準備倒數 2 秒', '已完成（2）', '已排程 2 則提醒'),
    ]) {
      expect(WakeText(locale).preparing(2), countdown);
      expect(DeadlineText(locale).completedCount(2), completed);
      expect(WindowsReminderText(locale).pending(2), pending);
    }
  });

  test('English counts use singular for one and plural for zero or many', () {
    const archive = OrbitFeatureText(en);
    const grid = GridActionText(en);
    const batch = DeadlineBatchText(en);
    const sync = SyncUpdateText(en);
    expect(archive.count(1), '1 record');
    expect(archive.count(0), '0 records');
    expect(archive.archivedClasses(1), 'Archived 1 class.');
    expect(grid.deleting(1), 'Delete 1 class?');
    expect(grid.classCount(2), '2 classes');
    expect(batch.previewCount(1), '1 task selected');
    expect(batch.previewCount(0), '0 tasks selected');
    expect(const WindowsReminderText(en).pending(1), '1 scheduled reminder');
    expect(
      sync.mergeCounts(1, 2),
      contains('1 local item and receive 2 cloud items.'),
    );
    expect(
      sync.mergeCounts(0, 1),
      contains('0 local items and receive 1 cloud item.'),
    );
  });
}
