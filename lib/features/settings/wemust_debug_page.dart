import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:flutter/material.dart';
import 'package:orbit/core/widgets/orbit_page_body.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/features/import/wemust_exam_diagnostics.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/moodle_history.dart';
import 'package:orbit/models/navigation_assist_text.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/wemust_launcher.dart';

class WemustDebugPage extends ConsumerStatefulWidget {
  const WemustDebugPage({super.key});
  @override
  ConsumerState<WemustDebugPage> createState() => _WemustDebugPageState();
}

class _WemustDebugPageState extends ConsumerState<WemustDebugPage> {
  bool _busy = false;
  String? _version;
  DateTime? _testedAt;
  WemustLaunchResult? _result;
  bool _timetable = true;
  @override
  void initState() {
    super.initState();
    ref.read(wemustLauncherProvider).installedVersion().then((value) {
      if (mounted) setState(() => _version = value);
    });
  }

  Future<void> _test(bool timetable) async {
    if (_busy) return;
    setState(() => _busy = true);
    final service = ref.read(wemustLauncherProvider);
    final version = await service.installedVersion();
    final result = await service.open(timetable: timetable);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _version = version;
      _testedAt = DateTime.now();
      _timetable = timetable;
      _result = result;
    });
  }

  String _status(NavigationAssistText t) => switch (_result) {
    WemustLaunchResult.linkLaunched => t.pick(
      'Link accepted by Android; page arrival is unverified.',
      '系统已接受链接；尚未验证页面落点。',
      '系統已接受連結；尚未驗證頁面落點。',
    ),
    WemustLaunchResult.appLaunched => t.pick(
      'WeMust launched. Open the timetable manually.',
      '已启动 WeMust，请手动进入课表。',
      '已啟動 WeMust，請手動進入課表。',
    ),
    WemustLaunchResult.timetableUnavailable => t.timetableUnavailable,
    WemustLaunchResult.notInstalled => t.notInstalled,
    WemustLaunchResult.failed || WemustLaunchResult.unsupported => t.failed,
    null => t.pick('Not tested', '尚未测试', '尚未測試'),
  };
  @override
  Widget build(BuildContext context) {
    final t = NavigationAssistText.of(context);
    final l = AppLocalizations.of(context)!;
    final settings = ref.watch(
      wemustSyncProvider.select((state) => state.valueOrNull?.settings),
    );
    final exams = wemustExamDiagnosticsText(l, settings?.lastSummary);
    final canLaunch = ref.watch(wemustLauncherProvider).supported;
    final launch =
        'WeMust: ${_version ?? "—"}\n${WemustLauncher.targetPackage}\n${WemustLauncher.timetableUri}\n${_testedAt?.toIso8601String() ?? "—"}\n${_timetable ? "timetable" : "app"}: ${_status(t)}';
    final diagnostic = [
      moodleHistoryDiagnosticsText(t, settings?.moodleHistoryDiagnostics),
      if (exams != null) '${l.wemustExamDiagnostics}\n$exams',
      if (canLaunch) launch,
    ].join('\n\n');
    return Scaffold(
      appBar: AppBar(
        title: PageModule(
          child: Text(t.pick('WeMust diagnostics', 'WeMust 调试', 'WeMust 偵錯')),
        ),
      ),
      body: OrbitPageBody(
        child: ListView(
          padding: settingsListPadding(context),
          children: [
            SettingsGroup(
              horizontalMargin: 0,
              children: [
                SettingsFormFields(
                  children: [
                    SelectableText(diagnostic),
                    PageModule(
                      child: TextButton.icon(
                        onPressed: () =>
                            Clipboard.setData(ClipboardData(text: diagnostic)),
                        icon: const Icon(Icons.copy_outlined),
                        label: Text(
                          t.pick('Copy diagnostics', '复制诊断信息', '複製診斷資訊'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            if (canLaunch)
              SettingsGroup(
                horizontalMargin: 0,
                children: [
                  SettingsFormFields(
                    children: [
                      PageModule(child: Text(t.manualPath)),
                      PageModule(
                        child: FilledButton(
                          onPressed: _busy ? null : () => _test(true),
                          child: Text(t.openTimetable),
                        ),
                      ),
                      PageModule(
                        child: OutlinedButton(
                          onPressed: _busy ? null : () => _test(false),
                          child: Text(
                            t.pick(
                              'Open WeMust only',
                              '仅打开 WeMust',
                              '僅開啟 WeMust',
                            ),
                          ),
                        ),
                      ),
                      if (_busy) const LinearProgressIndicator(),
                    ],
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

String moodleHistoryDiagnosticsText(
  NavigationAssistText t,
  MoodleHistoryDiagnostics? report,
) {
  final title = t.pick(
    'Moodle assignment history',
    'Moodle 历史作业',
    'Moodle 歷史作業',
  );
  if (report == null) {
    return '$title  ${t.pick('Not synced yet', '尚未同步', '尚未同步')}';
  }
  final outcome = switch (report.outcome) {
    MoodleHistoryOutcome.complete => t.pick('Finished', '已完成', '已完成'),
    MoodleHistoryOutcome.partial => t.pick('Partial results', '数据不完整', '資料不完整'),
    MoodleHistoryOutcome.failed => t.pick('Sync failed', '同步失败', '同步失敗'),
  };
  final source = switch (report.source) {
    MoodleHistorySource.assignments => t.pick('Assignment API', '作业接口', '作業介面'),
    MoodleHistorySource.calendar => t.pick(
      'Calendar fallback',
      '日历回退',
      '行事曆備援',
    ),
    MoodleHistorySource.webCalendar => t.pick('Web calendar', '网页日历', '網頁行事曆'),
  };
  String calls(MoodleCount requests, MoodleCount responses) {
    final total = report[requests];
    final valid = report[responses];
    if (total == 0) return t.pick('Not queried', '未查询', '未查詢');
    if (valid == 0) {
      return t.pick(
        'No valid response (0/$total)',
        '未获取成功（0/$total）',
        '未成功取得（0/$total）',
      );
    }
    return t.pick(
      'Valid responses $valid/$total',
      '有效响应 $valid/$total',
      '有效回應 $valid/$total',
    );
  }

  final courses = report[MoodleCount.courses];
  final raw = report[MoodleCount.assignments];
  final past = report[MoodleCount.past];
  final future = report[MoodleCount.future];
  final cutoff = report[MoodleCount.cutoff];
  final noDate = report[MoodleCount.noDate];
  final matched = report[MoodleCount.completionMatches];
  final done = report[MoodleCount.completed];
  final manual = report[MoodleCount.manualMatches];
  final markedManually = report[MoodleCount.manuallyCompleted];
  final embedded = report[MoodleCount.embeddedCompletions];
  final statuses = report[MoodleCount.submissionStatuses];
  final submitted = report[MoodleCount.submitted];
  final drafts = report[MoodleCount.drafts];
  final added = report[MoodleCount.added];
  final updated = report[MoodleCount.updated];
  final marked = report[MoodleCount.markedComplete];
  return [
    '$title  $outcome',
    '${report.at.toLocal().toString().split('.').first}  $source',
    if (report.source == MoodleHistorySource.assignments) ...[
      t.pick(
        'Courses $courses, assignments $raw, past $past',
        '课程 $courses，原始作业 $raw，历史作业 $past',
        '課程 $courses，原始作業 $raw，歷史作業 $past',
      ),
      t.pick(
        'Cutoff used $cutoff, no date $noDate, future $future',
        '采用提交关闭时间 $cutoff，无日期 $noDate，未到期 $future',
        '採用提交關閉時間 $cutoff，無日期 $noDate，未到期 $future',
      ),
    ] else
      t.pick(
        'Courses $courses, past $past (calendar only)',
        '课程 $courses，历史作业 $past（仅限日历）',
        '課程 $courses，歷史作業 $past（僅限行事曆）',
      ),
    if (embedded > 0)
      t.pick(
        'Already complete in source $embedded',
        '来源自带完成记录 $embedded',
        '來源自帶完成記錄 $embedded',
      ),
    'Mark as done  ${calls(MoodleCount.completionRequests, MoodleCount.completionResponses)}',
    if (report[MoodleCount.completionResponses] > 0)
      t.pick(
        'Matched $matched, completed $done (including automatic)',
        '匹配作业 $matched，已完成 $done（含自动完成）',
        '符合的作業 $matched，已完成 $done（含自動完成）',
      ),
    if (manual > 0)
      t.pick(
        'Manually marked $markedManually/$manual',
        '手动标记完成 $markedManually/$manual',
        '手動標記完成 $markedManually/$manual',
      ),
    'Submission  ${calls(MoodleCount.submissionRequests, MoodleCount.submissionResponses)}',
    if (report[MoodleCount.submissionResponses] > 0)
      t.pick(
        'Statuses $statuses, submitted $submitted, drafts $drafts',
        '获取状态 $statuses，已提交 $submitted，草稿 $drafts',
        '取得狀態 $statuses，已提交 $submitted，草稿 $drafts',
      ),
    if (report.outcome != MoodleHistoryOutcome.failed)
      t.pick(
        'Added $added, updated $updated, marked done $marked',
        '新增 $added，更新 $updated，标为完成 $marked',
        '新增 $added，更新 $updated，標為完成 $marked',
      ),
  ].join('\n');
}
