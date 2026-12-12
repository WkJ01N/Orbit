import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/orbit_page_body.dart';
import 'package:orbit/features/reminder/emergency_hold_button.dart';
import 'package:orbit/models/wake_text.dart';
import 'package:orbit/models/windows_reminder_text.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/services/strong_session_service.dart';
import 'package:window_manager/window_manager.dart';

part 'strong_confirmation_page.dart';

final strongConfirmationVisibleProvider = StateProvider<bool>((ref) => false);

final strongSessionProvider = StateProvider<Map<String, dynamic>?>(
  (ref) => null,
);

final strongSessionActionProvider = Provider(
  (ref) => StrongSessionService.call,
);

final strongConfirmationWindowsProvider = Provider((_) => Platform.isWindows);

final _requestsProvider = Provider(
  (ref) => _SessionRequests(ref),
  dependencies: [strongSessionProvider, strongSessionActionProvider],
);

/// A notification tap is an explicit open, including when the Android activity
/// is already resumed and there won't be another lifecycle callback.
Future<void> openStrongConfirmation(WidgetRef ref) async {
  try {
    await ref.read(_requestsProvider).change('strongOpen');
  } catch (error) {
    debugPrint('Strong reminder open failed: $error');
  }
}

class _SessionRequests {
  _SessionRequests(this.ref) {
    ref.onDispose(() => _disposed = true);
  }
  final Ref ref;
  bool _disposed = false, _reading = false;
  int _epoch = 0;
  Future<void>? _pending;

  Future<void> poll() async {
    if (_reading || _pending != null) return;
    _reading = true;
    final epoch = _epoch;
    try {
      final state = await ref.read(strongSessionActionProvider)('strongState');
      if (!_disposed && epoch == _epoch) {
        ref.read(strongSessionProvider.notifier).state = state;
      }
    } catch (error) {
      debugPrint('Strong confirmation unavailable: $error');
    } finally {
      _reading = false;
    }
  }

  // Invalidate reads synchronously. Serialize writes as Windows dispatches
  // channel calls on separate threads (e.g. answer followed by minimize).
  Future<void> change(String method, [Map<String, dynamic>? args]) async {
    _epoch++;
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    try {
      if (previous != null) await previous;
      if (_disposed) return;
      final state = await ref.read(strongSessionActionProvider)(method, args);
      if (_disposed) return;
      if (state == null && args != null) {
        throw StateError('Strong reminder did not return a state');
      }
      ref.read(strongSessionProvider.notifier).state = state;
    } finally {
      if (identical(_pending, done.future)) _pending = null;
      done.complete();
    }
  }
}

class StrongReminderHost extends ConsumerStatefulWidget {
  const StrongReminderHost({
    super.key,
    required this.child,
    required this.navigatorKey,
  });
  final Widget child;
  final GlobalKey<NavigatorState> navigatorKey;
  @override
  ConsumerState<StrongReminderHost> createState() => _StrongReminderHostState();
}

class _StrongReminderHostState extends ConsumerState<StrongReminderHost>
    with WidgetsBindingObserver, WindowListener {
  Timer? _timer;
  late final bool _windows;
  MaterialPageRoute<void>? _route;
  bool _opening = false;
  String? _lastPresented, _lastStored;
  final _acknowledged = <(String, String)>{};
  String? _ackSession;

  @override
  void initState() {
    super.initState();
    _windows = ref.read(strongConfirmationWindowsProvider);
    WidgetsBinding.instance.addObserver(this);
    if (_windows) windowManager.addListener(this);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    WidgetsBinding.instance.addPostFrameCallback((_) => _poll());
  }

  void _poll() {
    if (mounted) unawaited(ref.read(_requestsProvider).poll());
  }

  Future<void> _leave() async {
    try {
      await ref.read(_requestsProvider).change('strongLeave');
    } catch (error) {
      debugPrint('Strong reminder leave failed: $error');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _poll();
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_leave());
    }
  }

  @override
  void onWindowFocus() => _poll();

  @override
  void onWindowEvent(String eventName) {
    if (eventName == 'hide' || eventName == 'close') unawaited(_leave());
  }

  @override
  void onWindowMinimize() => unawaited(_leave());

  Future<bool> _visible() async {
    if (!_windows) return true;
    try {
      return await windowManager.isVisible() &&
          !await windowManager.isMinimized();
    } catch (_) {
      return true;
    }
  }

  // The native state is authoritative. Local writes must never delay opening
  // the challenge or prevent other merged occurrences from being handled.
  Future<void> _store(Map<String, dynamic> state) async {
    final encoded = jsonEncode(state);
    if (_lastStored == encoded) return;
    _lastStored = encoded;
    try {
      await ref
          .read(appDatabaseProvider)
          .saveStrongSession(
            state['id'] as String,
            (state['expiresAt'] as num).toInt(),
            state,
          );
    } catch (error) {
      if (_lastStored == encoded) _lastStored = null;
      debugPrint('Saving strong reminder failed: $error');
    }
  }

  Future<void> _acknowledge(String rule, String session) async {
    final key = (rule, session);
    if (!_acknowledged.add(key)) return;
    final id = _ackSession;
    try {
      await ref
          .read(reminderSchedulerProvider)
          .acknowledgeOccurrence(ref.read(appDatabaseProvider), rule, session);
    } catch (error) {
      if (id == _ackSession) _acknowledged.remove(key);
      debugPrint('Strong reminder acknowledgement failed: $error');
    }
  }

  Future<void> _open() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      await openStrongConfirmation(ref);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  void _received(Map<String, dynamic>? state) {
    if (state == null) return;
    unawaited(_store(state));
    if (state['phase'] == 'completed' || state['phase'] == 'emergency') {
      if (_ackSession != state['id']) {
        _ackSession = state['id'] as String?;
        _acknowledged.clear();
      }
      for (final record in _records(state)) {
        final meta = _recordMetadata(record);
        final rule = meta['ruleId'], session = meta['sessionId'];
        if (rule is String &&
            rule.isNotEmpty &&
            session is String &&
            session.isNotEmpty) {
          unawaited(_acknowledge(rule, session));
        }
      }
      _closeChallenge();
      return;
    }
    if (StrongSessionService.active(state)) unawaited(_present(state));
  }

  void _closeChallenge() {
    final route = _route;
    if (route == null || !route.isActive) return;
    final nav = route.navigator!;
    if (route.isCurrent) {
      nav.pop();
    } else {
      nav.removeRoute(route);
    }
  }

  Future<void> _present(Map<String, dynamic> state) async {
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null &&
        life != AppLifecycleState.resumed &&
        !(_windows && life == AppLifecycleState.inactive)) {
      return;
    }
    // A new session may arrive while an expired challenge is still visible.
    if (!_windows && state['phase'] == 'ringing') {
      await _open();
      return;
    }
    final count =
        (state['openRequest'] as num?)?.toInt() ??
        (state['opened'] == true ? 1 : 0);
    final request = '${state['id']}:$count';
    if (_windows && count <= 0) {
      // A previous unconfirmed result can still be on screen when a new
      // reminder starts. It must not count as a request to open this one.
      _closeChallenge();
      return;
    }
    if (_route != null) {
      _lastPresented = request;
      return;
    }
    if (_windows && request == _lastPresented) return;
    if (!await _visible() ||
        !mounted ||
        _route != null ||
        !identical(ref.read(strongSessionProvider), state) ||
        !StrongSessionService.active(state)) {
      return;
    }
    final nav = widget.navigatorKey.currentState;
    if (nav == null) return;
    _lastPresented = request;
    final route = MaterialPageRoute<void>(
      builder: (_) => const StrongConfirmationPage(),
    );
    setState(() => _route = route);
    ref.read(strongConfirmationVisibleProvider.notifier).state = true;
    try {
      await nav.push<void>(route);
    } finally {
      if (mounted) {
        setState(() => _route = null);
        ref.read(strongConfirmationVisibleProvider.notifier).state = false;
        final latest = ref.read(strongSessionProvider);
        if (latest?['id'] == state['id'] &&
            StrongSessionService.active(latest)) {
          unawaited(_leave());
        }
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (_windows) windowManager.removeListener(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(strongSessionProvider, (_, state) => _received(state));
    final state = ref.watch(strongSessionProvider);
    final show =
        _windows && StrongSessionService.active(state) && _route == null;
    final t = WindowsReminderText.of(context);
    return Column(
      children: [
        AnimatedSize(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          child: show
              ? SafeArea(
                  bottom: false,
                  child: Card(
                    margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          const Icon(Icons.notifications_active_outlined),
                          const SizedBox(width: 12),
                          Expanded(child: Text(t.ringing)),
                          const SizedBox(width: 8),
                          Flexible(
                            child: FilledButton(
                              onPressed: _opening ? null : _open,
                              child: Text(t.open),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        Expanded(child: widget.child),
      ],
    );
  }
}

Iterable<Map> _records(Map? state) {
  final records = state?['records'];
  return records is List ? records.whereType<Map>() : const [];
}

Map _recordMetadata(Map record) {
  final raw = record['metadata'];
  if (raw is String) {
    try {
      final metadata = jsonDecode(raw);
      if (metadata is Map) return {...record, ...metadata};
    } catch (_) {
      return record;
    }
  }
  return raw is Map ? {...record, ...raw} : record;
}

String _recordName(Map record) =>
    '${_recordMetadata(record)['courseName'] ?? record['title'] ?? ''}';

String _recordDescription(BuildContext context, Map record) {
  final meta = _recordMetadata(record);
  final start = DateTime.tryParse('${meta['courseStartAt'] ?? ''}')?.toLocal();
  final end = DateTime.tryParse('${meta['courseEndAt'] ?? ''}')?.toLocal();
  if (start == null) return '${record['bigText'] ?? record['body'] ?? ''}';
  final locale = MaterialLocalizations.of(context);
  final date = locale.formatFullDate(start);
  final time = locale.formatTimeOfDay(TimeOfDay.fromDateTime(start));
  final endTime = end == null
      ? ''
      : ' – ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(end))}';
  final body = '${record['body'] ?? ''}';
  return ['$date $time$endTime', if (body.trim().isNotEmpty) body].join('\n');
}
