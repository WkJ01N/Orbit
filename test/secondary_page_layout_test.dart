import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/orbit_page_body.dart';
import 'package:orbit/features/settings/account_sync_page.dart';
import 'package:orbit/features/settings/android_widget_settings_page.dart';
import 'package:orbit/features/settings/background_editor_page.dart';
import 'package:orbit/features/settings/components_page.dart';
import 'package:orbit/features/settings/launch_settings_page.dart';
import 'package:orbit/features/settings/theme_scheme_page.dart';
import 'package:orbit/features/statistics/statistics_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/statistics.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/background_providers.dart';
import 'package:orbit/providers/statistics_providers.dart';
import 'package:orbit/providers/widget_providers.dart';
import 'package:orbit/services/android_widget_service.dart';
import 'package:orbit/services/component_service.dart';
import 'package:orbit/services/semester_service.dart';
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
        if (page.page is StatisticsPage) {
          expect(find.text('This semester (2609)'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
