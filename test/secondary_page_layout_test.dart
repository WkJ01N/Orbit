import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/orbit_page_body.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/features/settings/account_sync_page.dart';
import 'package:orbit/features/settings/android_widget_settings_page.dart';
import 'package:orbit/features/settings/background_editor_page.dart';
import 'package:orbit/features/settings/components_page.dart';
import 'package:orbit/features/settings/course_quick_action_settings_page.dart';
import 'package:orbit/features/settings/custom_reminders_page.dart';
import 'package:orbit/features/settings/launch_settings_page.dart';
import 'package:orbit/features/settings/strong_reminder_page.dart';
import 'package:orbit/features/settings/sync_content_page.dart';
import 'package:orbit/features/settings/theme_scheme_page.dart';
import 'package:orbit/features/settings/typography_settings_page.dart';
import 'package:orbit/features/statistics/statistics_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/course_quick_actions.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/orbit_feature_text.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/statistics.dart';
import 'package:orbit/models/sync_content.dart';
import 'package:orbit/models/typography_settings.dart';
import 'package:orbit/models/v163_text.dart';
import 'package:orbit/models/wake_text.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/background_providers.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/statistics_providers.dart';
import 'package:orbit/providers/typography_providers.dart';
import 'package:orbit/providers/widget_providers.dart';
import 'package:orbit/services/android_widget_service.dart';
import 'package:orbit/services/component_service.dart';
import 'package:orbit/services/semester_service.dart';
import 'package:orbit/services/sync_scope_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Statistics extends StatisticsSnapshotNotifier {
  @override
  AsyncValue<StatisticsSnapshot> build() {
    final semesters = SemesterService(
      plans: [
        SemesterPlan(
          id: 'fall-2609',
          name: '2609',
          firstWeekMonday: DateTime(2026, 9, 7),
        ),
      ],
    );
    return AsyncData(
      StatisticsSnapshot(
        statistics: OrbitStatistics(records: const []),
        semesters: semesters,
        currentSemester: semesters.current(DateTime(2026, 12, 9)),
        selection: 'current',
      ),
    );
  }

  @override
  Future<void> refresh({
    bool reconcile = false,
    bool recordActivity = false,
  }) async {}
}

class _Account extends AccountSyncNotifier {
  @override
  Future<SyncContentState> loadSyncContent() async => const (
    uid: 'test-account',
    policy: SyncScopePolicy(),
    selection: SyncSelection.defaults,
    pending: <SyncCategory>{},
  );

  @override
  Future<SyncStatus> build() async => const SyncStatus(
    phase: SyncPhase.idle,
    account: SyncAccount(uid: 'test-account', email: 'orbit@example.com'),
  );
}

class _WebDavCredentials extends WebDavCredentialsNotifier {
  @override
  Future<WebDavCredentials?> build() async => const WebDavCredentials(
    config: WebDavConfig(
      serverUrl: 'https://dav.example.com/dav/',
      username: 'orbit@example.com',
    ),
    password: 'test-app-password',
  );
}

class _Components extends ComponentService {
  @override
  Future<List<ComponentDescriptor>> descriptors() async {
    final hash = 'a' * 64;
    return [
      ComponentDescriptor.fromJson({
        'id': 'rounded',
        'name': 'Test font',
        'version': 1,
        'platform': 'any',
        'size': 1024,
        'sha256': hash,
        'url':
            'https://github.com/WkJ01N/Orbit/releases/download/test/font.orbitpack',
        'files': {
          'font.ttf': {'size': 1024, 'sha256': hash},
        },
      }),
    ];
  }

  @override
  Future<String> videoId() async => 'unused';
}

class _Backgrounds extends BackgroundSettingsNotifier {
  @override
  Future<BackgroundSettings> build() async => const BackgroundSettings();
}

Finder _firstCardSurface() => find
    .descendant(
      of: find.byType(Card).first,
      matching: find.byWidgetPredicate(
        (widget) => widget is Material && widget.type == MaterialType.card,
      ),
    )
    .first;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final pages = <({String label, Widget page, Finder Function() surface})>[
    (
      label: 'Statistics',
      page: const StatisticsPage(),
      surface: _firstCardSurface,
    ),
    (
      label: 'Account sync',
      page: const AccountSyncPage(),
      surface: _firstCardSurface,
    ),
    (
      label: 'Components',
      page: const ComponentsPage(),
      surface: _firstCardSurface,
    ),
    (
      label: 'Backgrounds',
      page: const BackgroundSettingsPage(),
      surface: () => find.byType(ListTile).first,
    ),
    (
      label: 'Android widgets',
      page: const AndroidWidgetSettingsPage(),
      surface: _firstCardSurface,
    ),
    (
      label: 'Launch motion',
      page: const LaunchSettingsPage(),
      surface: () => find.byType(SwitchListTile).first,
    ),
    (
      label: 'Strong reminders',
      page: const StrongReminderPage(
        initial: StrongReminderSettings(
          onlyFirstClass: true,
          firstClassMode: FirstClassMode.beforeTime,
        ),
      ),
      surface: _firstCardSurface,
    ),
    (
      label: 'Custom reminders',
      page: const CustomReminderEditor(),
      surface: _firstCardSurface,
    ),
    (
      label: 'Quick actions',
      page: const CourseQuickActionSettingsPage(),
      surface: _firstCardSurface,
    ),
    (
      label: 'Fonts',
      page: const TypographySettingsPage(),
      surface: _firstCardSurface,
    ),
    (
      label: 'Sync content',
      page: const SyncContentPage(),
      surface: _firstCardSurface,
    ),
    (
      label: 'Theme palettes',
      page: const ThemeSchemePage(),
      surface: _firstCardSurface,
    ),
  ];

  for (final page in pages) {
    for (final (width, scale, inset) in [
      (360.0, 1.0, 16.0),
      (320.0, 1.8, 16.0),
      (1100.0, 1.0, 206.0),
    ]) {
      testWidgets('${page.label} aligns its content at ${width.toInt()}dp', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(Size(width, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              statisticsSnapshotProvider.overrideWith(_Statistics.new),
              accountSyncProvider.overrideWith(_Account.new),
              sessionsProvider.overrideWith((_) async => []),
              typographySnapshotProvider.overrideWithValue(
                const TypographySettings(),
              ),
              webDavCredentialsProvider.overrideWith(_WebDavCredentials.new),
              backgroundSettingsProvider.overrideWith(_Backgrounds.new),
              componentServiceProvider.overrideWith((_) => _Components()),
              androidWidgetServiceProvider.overrideWithValue(
                AndroidWidgetService(isAndroidOverride: false),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: page.page,
            ),
          ),
        );
        await tester.pumpAndSettle();

        if (page.page is AccountSyncPage) {
          final viewport = find.byType(CustomScrollView);
          expect(viewport, findsOneWidget);
          expect(tester.getSize(viewport).width, width);
          expect(
            find.ancestor(of: viewport, matching: find.byType(Scrollbar)),
            findsOneWidget,
          );
        } else {
          expect(find.byType(OrbitPageBody), findsOneWidget);
        }
        final surface = tester.getRect(page.surface());
        expect(surface.left, closeTo(inset, .01));
        expect(surface.right, closeTo(width - inset, .01));
        if (page.page is StrongReminderPage) {
          final context = tester.element(find.byType(StrongReminderPage));
          final l = AppLocalizations.of(context)!;
          final wake = WakeText.of(context);
          final first = OrbitFeatureText.of(context);
          final answer = tester.getRect(find.byType(TextFormField).at(1));
          final timing = tester.getRect(find.text(wake.timing));
          expect(timing.left, answer.left);
          expect(timing.top - answer.bottom, closeTo(8, .01));
          final intro = tester.getRect(find.text(l.reminderStrongDescription));
          expect(intro.left, inset + 4);
          expect(
            tester.getTopLeft(find.byType(SettingsGroup).first).dy -
                intro.bottom,
            closeTo(16, .01),
          );
          final mode = tester.getRect(
            find.byType(DropdownButtonFormField<FirstClassMode>),
          );
          final cutoff = tester.getRect(
            find.widgetWithText(ListTile, first.cutoff),
          );
          expect(cutoff.top - mode.bottom, closeTo(12, .01));
          expect(
            tester.getTopLeft(find.text(first.firstHint)).dy - cutoff.bottom,
            closeTo(12, .01),
          );
          final targets = find.widgetWithText(SettingsGroup, l.strongTargets);
          expect(
            find.descendant(of: targets, matching: find.byType(Divider)),
            findsNWidgets(StrongReminderType.values.length - 1),
          );
          if (Platform.isAndroid || Platform.isWindows) {
            final audio = find.widgetWithText(SettingsGroup, wake.ringing);
            final notice = tester.getRect(
              find.text(l.strongRuleOverrideNotice),
            );
            expect(
              tester.getTopLeft(audio).dy - notice.bottom,
              closeTo(16, .01),
            );
            expect(
              find.descendant(of: audio, matching: find.byType(TextFormField)),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: audio,
                matching: find.byIcon(Icons.play_arrow),
              ),
              findsOneWidget,
            );
          }
        }
        if (page.page is CourseQuickActionSettingsPage) {
          final toggle = find.byKey(const Key('course-quick-actions-enabled'));
          final title = find.descendant(
            of: toggle,
            matching: find.text(
              V163Text.of(tester.element(toggle)).quickActions,
            ),
          );
          final edge = find.byType(
            DropdownButtonFormField<QuickActionEdgeMode>,
          );
          expect(tester.getTopLeft(title).dx, tester.getTopLeft(edge).dx);
          expect(tester.getTopLeft(edge).dx, inset + 16);
        }
        if (page.page is CustomReminderEditor) {
          final name = tester.getRect(
            find.byKey(const Key('reminder-field-name')),
          );
          final basis = tester.getRect(
            find.byType(DropdownButtonFormField<ReminderTimeBasis>),
          );
          expect(basis.top - name.bottom, closeTo(12, .01));
          expect(name.left, inset + 16);
          expect(basis.left, name.left);
          final days = tester.getRect(
            find.byKey(const Key('reminder-field-days')),
          );
          final seconds = tester.getRect(
            find.byKey(const Key('reminder-field-seconds')),
          );
          expect(days.left, name.left);
          expect(seconds.right, closeTo(name.right, .01));
          if (width == 360) {
            expect(seconds.top - days.bottom, closeTo(12, .01));
          }
        }
        if (page.page is LaunchSettingsPage) {
          final actions = find.byKey(const ValueKey('launch-setting-11'));
          final font = find.byKey(const ValueKey('launch-setting-8'));
          expect(
            tester.getTopLeft(font).dy - tester.getBottomLeft(actions).dy,
            greaterThanOrEqualTo(12),
          );
        }
        if (page.page is TypographySettingsPage) {
          final intro = find
              .descendant(
                of: find.byType(SettingsDescription),
                matching: find.byType(Text),
              )
              .first;
          final app = find.byKey(const Key('app-font-choice'));
          final launch = find.byKey(const Key('launch-font-choice'));
          expect(
            tester.getTopLeft(app).dy - tester.getBottomLeft(intro).dy,
            closeTo(16, .01),
          );
          expect(
            tester.getTopLeft(launch).dy - tester.getBottomLeft(app).dy,
            closeTo(1, .01),
          );
        }
        if (page.page is SyncContentPage) {
          expect(find.byType(SettingsGroup), findsNWidgets(2));
          expect(
            find.byType(Divider),
            findsNWidgets(SyncCategory.values.length),
          );
        }
        if (page.page is StatisticsPage) {
          expect(find.text('This semester (2609)'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
