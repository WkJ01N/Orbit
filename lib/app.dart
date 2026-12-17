import 'package:orbit/core/motion/page_entrance.dart';
import 'package:orbit/providers/launch_providers.dart';
import 'package:orbit/features/settings/typography_settings_page.dart';
import 'package:orbit/providers/typography_providers.dart';
import 'package:orbit/models/typography_settings.dart';
import 'package:orbit/providers/background_providers.dart';
import 'package:orbit/features/deadline/deadline_strong_host.dart';
import 'package:orbit/features/deadline/moodle_deadline_notices.dart';
import 'package:orbit/features/statistics/statistics_page.dart';
import 'package:orbit/features/settings/update_host.dart';
import 'dart:async';
import 'package:orbit/features/reminder/strong_confirmation.dart';
import 'package:orbit/providers/archive_providers.dart';
import 'package:orbit/providers/widget_providers.dart';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/desktop/desktop_shell.dart';
import 'package:orbit/core/desktop/desktop_right_click_back.dart';
import 'package:orbit/core/motion/launch_motion.dart';
import 'package:orbit/core/routing/app_shell.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/routing/notification_listener.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/features/grid/grid_selection.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/campus_notice_providers.dart';
import 'package:orbit/providers/quick_action_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/providers/wemust_attendance_providers.dart';
import 'package:orbit/models/auto_sync_settings.dart';
import 'package:orbit/core/widgets/notification_permission_banner.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/orbit_scroll_behavior.dart';
import 'package:orbit/core/background/background_host.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/launch_settings.dart';

final _navigatorKey = GlobalKey<NavigatorState>();
final _messageRouteObserver = AppMessageRouteObserver();
final _backgroundRoutes = BackgroundRouteObserver();

class OrbitApp extends ConsumerWidget {
  const OrbitApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Load the saved quick actions before the schedule accepts gestures.
    ref.read(courseQuickActionsProvider);
    _backgroundRoutes.mainPage = () =>
        BackgroundPage.values[ref.read(appNavIndexProvider).clamp(0, 3)];
    _backgroundRoutes.settingsSnapshot = () =>
        ref.read(backgroundSettingsProvider).valueOrNull ??
        const BackgroundSettings();
    final locale = ref.watch(localeProvider);
    final typography = ref.watch(typographySettingsProvider);
    final seed = ref.watch(themeColorProvider);
    Duration routeDuration() {
      final motion = ref.read(launchSettingsProvider);
      final page = ref.read(appNavIndexProvider);
      return motion.transitionDurationFor(
        page,
        baseline: const Duration(milliseconds: 240),
      );
    }

    PageTransitionStyle routeStyle() =>
        ref.read(launchSettingsProvider).pageTransitionStyle;

    void cancelSelectionOnRootBack() {
      final navigatorContext = _navigatorKey.currentContext;
      if (navigatorContext != null &&
          ref.read(appNavIndexProvider) == AppTab.grid.index &&
          ref.read(gridSelectionProvider).active) {
        unawaited(cancelGridSelection(navigatorContext, ref));
      }
    }

    final transitions = PageTransitionsTheme(
      builders: {
        for (final platform in [TargetPlatform.android, TargetPlatform.windows])
          platform: BackgroundPageTransitionsBuilder(
            platform: platform,
            style: routeStyle,
            duration: routeDuration,
            suppressed: () => ref.read(pageTransitionSuppressedProvider),
          ),
      },
    );

    final themeMode = ref.watch(themeModeProvider);
    final themeStyle = ref.watch(themeStyleProvider);
    final multicolor = ref.watch(multicolorSettingsProvider);
    final useWindowsCjkFont =
        defaultTargetPlatform == TargetPlatform.windows &&
        locale.languageCode == 'zh';

    return MaterialApp(
      navigatorKey: _navigatorKey,
      scrollBehavior: const OrbitScrollBehavior(),
      navigatorObservers: [
        _messageRouteObserver,
        _backgroundRoutes,
        pageEntranceRoutes,
      ],
      builder: (context, child) => DefaultTextHeightBehavior(
        textHeightBehavior: const TextHeightBehavior(
          leadingDistribution: TextLeadingDistribution.even,
        ),
        child: BackgroundHost(
          routes: _backgroundRoutes,
          child: AppScaffoldMessenger(
            routeObserver: _messageRouteObserver,
            child: DeadlineStrongHost(
              navigatorKey: _navigatorKey,
              child: StrongReminderHost(
                navigatorKey: _navigatorKey,
                child: UpdateHost(
                  navigatorKey: _navigatorKey,
                  child: ArchiveLifecycleHost(
                    child: StatisticsLifecycleHost(
                      child: _AccountSyncLifecycleHost(
                        child: _WemustAutoSyncLifecycleHost(
                          child: AndroidWidgetLifecycleHost(
                            child: NotificationPermissionHost(
                              navigatorKey: _navigatorKey,
                              child: TypographyWarningHost(
                                navigatorKey: _navigatorKey,
                                child: DesktopRightClickBackHost(
                                  navigatorKey: _navigatorKey,
                                  onRootBack: cancelSelectionOnRootBack,
                                  child: child!,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      title: 'Orbit',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(
        seed: seed,
        style: themeStyle,
        multicolor: multicolor,
        useWindowsCjkFont: useWindowsCjkFont,
        fontFamily: typography.effectiveAppFontId == 'system'
            ? null
            : FontCatalog.family(typography.effectiveAppFontId),
        fontFallback: typography.fallbackFamilies(
          typography.effectiveAppFontId,
        ),
      ).copyWith(pageTransitionsTheme: transitions),
      darkTheme: AppTheme.dark(
        seed: seed,
        style: themeStyle,
        multicolor: multicolor,
        useWindowsCjkFont: useWindowsCjkFont,
        fontFamily: typography.effectiveAppFontId == 'system'
            ? null
            : FontCatalog.family(typography.effectiveAppFontId),
        fontFallback: typography.fallbackFamilies(
          typography.effectiveAppFontId,
        ),
      ).copyWith(pageTransitionsTheme: transitions),
      themeMode: themeMode,
      locale: locale,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: const OrbitNotificationListener(
        child: MoodleDeadlineNoticeHost(
          child: DesktopShell(child: OrbitLaunchHost(child: AppShell())),
        ),
      ),
    );
  }
}

class _WemustAutoSyncLifecycleHost extends ConsumerStatefulWidget {
  const _WemustAutoSyncLifecycleHost({required this.child});

  final Widget child;

  @override
  ConsumerState<_WemustAutoSyncLifecycleHost> createState() =>
      _WemustAutoSyncLifecycleHostState();
}

class _WemustAutoSyncLifecycleHostState
    extends ConsumerState<_WemustAutoSyncLifecycleHost>
    with WidgetsBindingObserver {
  Timer? _startupTimer;
  Timer? _noticeTimer;
  bool _startupReady = false;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    binding.addPostFrameCallback((_) {
      if (!mounted) return;
      _startupTimer = Timer(const Duration(milliseconds: 1500), () {
        _startupReady = true;
        ref.read(wemustAttendanceProvider);
        final lifecycle = binding.lifecycleState;
        if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
          _maybeAutoSync();
        }
      });
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _noticeTimer?.cancel();
    if (_startupReady && state == AppLifecycleState.resumed) _maybeAutoSync();
  }

  void _maybeAutoSync() {
    _noticeTimer?.cancel();
    _noticeTimer = Timer.periodic(
      const Duration(minutes: 30),
      (_) => _checkNotices(),
    );
    unawaited(
      ref
          .read(wemustSyncProvider.notifier)
          .maybeAutoSync()
          .whenComplete(_checkNotices),
    );
  }

  Future<void> _checkNotices() async {
    try {
      await ref.read(wemustSyncProvider.future);
      if (mounted && _noticeTimer?.isActive == true) {
        await ref.read(campusNoticesProvider.notifier).checkAutomatically();
      }
    } catch (_) {
      // The campus feed is independent of timetable and Moodle sync.
    }
  }

  @override
  void dispose() {
    _noticeTimer?.cancel();
    _startupTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _AccountSyncLifecycleHost extends ConsumerStatefulWidget {
  const _AccountSyncLifecycleHost({required this.child});

  final Widget child;

  @override
  ConsumerState<_AccountSyncLifecycleHost> createState() =>
      _AccountSyncLifecycleHostState();
}

class _AccountSyncLifecycleHostState
    extends ConsumerState<_AccountSyncLifecycleHost>
    with WidgetsBindingObserver {
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  bool? _networkAllowed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initializeConnectivity();
  }

  Future<void> _initializeConnectivity() async {
    try {
      final connectivity = Connectivity();
      final initial = await connectivity.checkConnectivity();
      if (!mounted) return;
      final allowed = await _isAllowedNetwork(initial);
      if (!mounted) return;
      _networkAllowed = allowed;
      _connectivitySubscription = connectivity.onConnectivityChanged.listen(
        _onConnectivityChanged,
        onError: (Object error, StackTrace stack) {
          debugPrint('Connectivity monitor failed: $error');
        },
      );
    } catch (error) {
      debugPrint('Connectivity monitor unavailable: $error');
    }
  }

  Future<bool> _isAllowedNetwork(List<ConnectivityResult> results) async {
    if (results.isEmpty || results.every((r) => r == ConnectivityResult.none)) {
      return false;
    }
    final settings = await ref
        .read(settingsServiceProvider)
        .loadAutoSyncSettings();
    if (settings.networkPolicy == SyncNetworkPolicy.any) return true;
    return results.any(
      (result) =>
          result == ConnectivityResult.wifi ||
          result == ConnectivityResult.ethernet,
    );
  }

  Future<void> _onConnectivityChanged(List<ConnectivityResult> results) async {
    final allowed = await _isAllowedNetwork(results);
    if (!mounted) return;
    final wasAllowed = _networkAllowed;
    _networkAllowed = allowed;
    if (wasAllowed == false && allowed) {
      await ref
          .read(accountSyncProvider.notifier)
          .triggerSync(SyncTrigger.networkRestored);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_connectivitySubscription?.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
        ref
            .read(accountSyncProvider.notifier)
            .triggerSync(SyncTrigger.appResume),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(accountSyncProvider, (_, _) {});
    return widget.child;
  }
}
