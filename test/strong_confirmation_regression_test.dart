import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/routing/notification_listener.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/reminder/strong_confirmation.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/notification_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:orbit/services/strong_session_service.dart';

typedef _State = Map<String, dynamic>;
typedef _Call = Future<_State?> Function(String, [_State?]);

class _Database implements AppDatabase {
  final saved = <_State>[];
  Completer<void>? block;
  @override
  Future<void> saveStrongSession(String id, int expiry, _State state) async {
    saved.add(state);
    await block?.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Scheduler extends ReminderScheduler {
  _Scheduler() : super.forTesting();
  final acknowledged = <(String, String)>[];
  @override
  Future<void> acknowledgeOccurrence(
    AppDatabase db,
    String ruleId,
    String sessionId,
  ) async {
    acknowledged.add((ruleId, sessionId));
  }

  @override
  Future<String?> getLaunchNotificationPayload() async => null;
}

class _Settings extends ReminderSettingsNotifier {
  @override
  Future<ReminderSettings> build() async => const ReminderSettings();
}

const _manual = {
  'a': 99,
  'b': 99,
  'operator': 'multiply',
  'type': 'arithmetic',
};
const _choice = {
  'a': 12,
  'b': 6,
  'operator': 'subtract',
  'choices': [6, 3, 7],
};
const _sequence = {
  'type': 'sequence',
  'numbers': [3, 2, 4, 1],
};

_State _state(String phase) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return {
    'id': 'active',
    'phase': phase,
    'expiresAt': now + 120000,
    'prepareDeadline': now + 15000,
    'answerDeadline': now + 30000,
    'taskIndex': 0,
    'taskProgress': 0,
    'tasks': [_choice, _sequence, _manual],
    'records': [],
  };
}

Future<ProviderContainer> _host(
  WidgetTester tester,
  _Call call, {
  _Database? db,
  _Scheduler? scheduler,
  String? payload,
}) async {
  final nav = GlobalKey<NavigatorState>();
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db ?? _Database()),
      reminderSchedulerProvider.overrideWithValue(scheduler ?? _Scheduler()),
      reminderSettingsProvider.overrideWith(_Settings.new),
      strongSessionActionProvider.overrideWithValue(call),
      strongConfirmationWindowsProvider.overrideWithValue(false),
      pendingNotificationPayloadProvider.overrideWith((_) => payload),
      foregroundReminderMaintenanceSupportedProvider.overrideWithValue(false),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        navigatorKey: nav,
        builder: (_, child) =>
            StrongReminderHost(navigatorKey: nav, child: child!),
        home: const OrbitNotificationListener(
          child: Scaffold(body: Text('Schedule')),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<ProviderContainer> _page(
  WidgetTester tester,
  _State state,
  _Call call, {
  DateTime Function() now = DateTime.now,
}) async {
  final container = ProviderContainer(
    overrides: [
      strongSessionProvider.overrideWith((_) => state),
      strongSessionActionProvider.overrideWithValue(call),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: StrongConfirmationPage(now: now)),
    ),
  );
  await tester.pump();
  return container;
}

void main() {
  testWidgets('an old unconfirmed result does not open a new Windows session', (
    tester,
  ) async {
    const window = MethodChannel('window_manager');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      window,
      (call) async => call.method == 'isVisible',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        window,
        null,
      ),
    );
    var native = {..._state('ready'), 'openRequest': 1};
    final calls = <String>[];
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          strongConfirmationWindowsProvider.overrideWithValue(true),
          appDatabaseProvider.overrideWithValue(_Database()),
          strongSessionActionProvider.overrideWithValue((method, [args]) async {
            calls.add(method);
            return {...native};
          }),
        ],
        child: MaterialApp(
          navigatorKey: nav,
          builder: (_, child) =>
              StrongReminderHost(navigatorKey: nav, child: child!),
          home: const Scaffold(body: Text('Schedule')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(StrongConfirmationPage), findsOneWidget);
    native = {...native, 'phase': 'unconfirmed'};
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Not confirmed'), findsOneWidget);
    native = {..._state('ringing'), 'id': 'new', 'openRequest': 0};
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Open and answer'), findsOneWidget);
    expect(find.byType(StrongConfirmationPage), findsNothing);
    expect(calls.toSet(), {'strongState'});
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final cold in [true, false]) {
    testWidgets(
      'Android strong tap opens one quiz immediately (cold = $cold)',
      (tester) async {
        const payload = '{"action":"strong"}';
        final db = _Database()..block = Completer<void>();
        final idleRead = Completer<_State?>();
        var opened = false;
        final calls = <String>[];
        final container = await _host(
          tester,
          (method, [args]) async {
            calls.add(method);
            if (method == 'strongOpen') opened = true;
            if (!opened) return idleRead.future;
            return _state('ready');
          },
          db: db,
          payload: cold ? payload : null,
        );
        if (!cold) {
          container.read(notificationTapHandlerProvider)(payload);
          await tester.pumpAndSettle();
        }
        expect(container.read(pendingNotificationPayloadProvider), isNull);
        expect(find.byType(StrongConfirmationPage), findsOneWidget);
        expect(db.saved, isNotEmpty);
        expect(find.byType(BackButton), findsNothing);
        idleRead.complete(null);
        await tester.binding.handlePopRoute();
        await tester.pump(const Duration(seconds: 2));
        expect(calls, isNot(contains('strongLeave')));
        expect(calls.where((v) => v == 'strongOpen'), hasLength(1));
        expect(find.byType(StrongConfirmationPage), findsOneWidget);
        expect(container.read(strongConfirmationVisibleProvider), isTrue);
        db.block!.complete();
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'foreground ringing opens, background leaves and resume offers retry',
    (tester) async {
      var state = _state('ringing');
      final calls = <String>[];
      final container = await _host(tester, (method, [args]) async {
        calls.add(method);
        if (method == 'strongOpen') state = _state('ready');
        if (method == 'strongLeave') state = _state('timeout');
        return {...state};
      });
      expect(find.text("I'm awake / I understand"), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(calls.where((v) => v == 'strongLeave'), hasLength(1));
      expect(find.text('Retry task'), findsOneWidget);
      expect(find.textContaining('seconds remaining'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    },
  );

  testWidgets(
    'late polls cannot roll back begin, answer or a merged completion',
    (tester) async {
      final records = [
        {'title': 'One', 'metadata': '{"ruleId":"r","sessionId":"a"}'},
        null,
        {'title': 'Broken', 'metadata': '{'},
        {'title': 'Two', 'ruleId': 'r', 'sessionId': 'b'},
        {
          'title': 'Duplicate',
          'metadata': {'ruleId': 'r', 'sessionId': 'a'},
        },
      ];
      final scheduler = _Scheduler();
      var native = {..._state('ready'), 'records': records};
      final db = _Database();
      Completer<_State?>? read;
      final answers = <int>[];
      final container = await _host(
        tester,
        (method, [args]) async {
          if (method == 'strongState') {
            return read == null ? {...native} : read!.future;
          }
          expect(args?['sessionId'], 'active');
          if (method == 'strongBegin') {
            native = {...native, 'phase': 'task'};
          } else if (method == 'strongAnswer') {
            answers.add(args!['answer'] as int);
            native = answers.length == 1
                ? {...native, 'taskIndex': 1}
                : {...native, 'phase': 'completed'};
          }
          return native;
        },
        db: db,
        scheduler: scheduler,
      );
      expect(find.text('One'), findsOneWidget);
      expect(find.text('Two', skipOffstage: false), findsOneWidget);

      Future<void> race(Finder target) async {
        final before = native;
        read = Completer<_State?>();
        await tester.pump(const Duration(seconds: 1));
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pump();
        read!.complete(before);
        read = null;
        await tester.pumpAndSettle();
        expect(container.read(strongSessionProvider), native);
        expect(db.saved.last, native);
      }

      await race(find.text("I'm awake / I understand"));
      await race(find.byKey(const Key('strong-choice-6')));
      expect(find.text('Round 2 / 3'), findsOneWidget);
      await race(find.byKey(const Key('strong-number-1')));
      await tester.pump(const Duration(seconds: 3));
      expect(find.byType(StrongConfirmationPage), findsNothing);
      expect(answers, [6, 1]);
      expect(scheduler.acknowledged, [('r', 'a'), ('r', 'b')]);
      expect(container.read(strongConfirmationVisibleProvider), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'polling pauses during an answer and late state cannot undo emergency',
    (tester) async {
      final answer = Completer<_State?>();
      var reads = 0, stops = 0;
      var state = _state('task');
      final late = Completer<_State?>();
      final container = await _host(tester, (method, [args]) async {
        if (method == 'strongState') {
          reads++;
          if (reads > 1) return late.future;
        } else if (method == 'strongAnswer') {
          return answer.future;
        } else if (method == 'strongEmergency') {
          expect(args?['sessionId'], 'active');
          stops++;
          state = {...state, 'phase': 'emergency'};
        }
        return state;
      });
      await tester.tap(find.byKey(const Key('strong-choice-6')));
      await tester.pump(const Duration(seconds: 2));
      expect(reads, 1);
      answer.complete({...state, 'taskIndex': 1});
      await tester.pumpAndSettle();
      final hold = find.byKey(const Key('emergency-hold'));
      await tester.ensureVisible(hold);
      final gesture = await tester.startGesture(tester.getCenter(hold));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(seconds: 2));
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byKey(const Key('emergency-hold-progress')),
            )
            .value,
        closeTo(.4, .01),
      );
      await tester.pump(const Duration(seconds: 3));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(stops, 1);
      expect(reads, 2);
      late.complete(_state('task'));
      await tester.pump();
      expect(container.read(strongSessionProvider)?['phase'], 'emergency');
      expect(find.byType(StrongConfirmationPage), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('manual keypad and hardware keyboard share a four digit input', (
    tester,
  ) async {
    final answers = <int>[];
    var state = {..._state('task'), 'taskIndex': 2};
    await _page(tester, state, (method, [args]) async {
      answers.add(args!['answer'] as int);
      return state = {...state, 'wrong': true};
    });
    Future<void> key(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    String input() =>
        tester.widget<Text>(find.byKey(const Key('strong-input'))).data!;
    final submit = find.byKey(const Key('strong-key-✓'));
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await key(LogicalKeyboardKey.enter);
    await key(LogicalKeyboardKey.backspace);
    expect(answers, isEmpty);
    await tester.tap(find.byKey(const Key('strong-key-0')));
    await tester.pump();
    await key(LogicalKeyboardKey.numpad0);
    expect(input(), '0');
    await key(LogicalKeyboardKey.digit9);
    await key(LogicalKeyboardKey.numpad8);
    await key(LogicalKeyboardKey.digit0);
    await key(LogicalKeyboardKey.numpad2);
    await key(LogicalKeyboardKey.digit3);
    expect(input(), '9802');
    await key(LogicalKeyboardKey.backspace);
    await key(LogicalKeyboardKey.numpad1);
    await key(LogicalKeyboardKey.enter);
    expect(answers, [9801]);
    expect(input(), '—');
    final error = find.text('Try this step again.');
    expect(
      tester.widget<Text>(error).style!.color,
      Theme.of(tester.element(error)).colorScheme.error,
    );
    await key(LogicalKeyboardKey.numpad0);
    expect(error, findsNothing);
    await key(LogicalKeyboardKey.numpadEnter);
    expect(answers, [9801, 0]);
    expect(tester.getSize(submit).width, lessThan(160));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'mixed grids disable completed numbers and discard outgoing controls',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 660));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final state = {
        ..._state('task'),
        'taskIndex': 1,
        'taskProgress': 2,
        'tasks': [
          _choice,
          {'type': 'sequence', 'numbers': List.generate(25, (i) => i + 1)},
          _manual,
        ],
        'numbers': [1, 2, 3, 4],
        'progress': 7,
      };
      final submitted = <int>[];
      final container = await _page(tester, state, (method, [args]) async {
        submitted.add(args!['answer'] as int);
        return {...state, 'taskIndex': 2, 'taskProgress': 0};
      });
      final first = find.byKey(const Key('strong-number-1'));
      final last = find.byKey(const Key('strong-number-25'));
      expect(tester.widget<FilledButton>(first).onPressed, isNull);
      expect(
        find.descendant(of: first, matching: find.byIcon(Icons.check)),
        findsOneWidget,
      );
      expect(tester.getTopLeft(last).dy - tester.getTopLeft(first).dy, 4 * 54);
      expect(last.hitTestable(), findsOneWidget);
      expect(find.text('Step 3 / 25'), findsOneWidget);
      await tester.tap(first);
      await tester.pump();
      expect(submitted, isEmpty);
      await tester.tap(find.byKey(const Key('strong-number-3')));
      await tester.pump();
      expect(submitted, [3]);
      expect(first, findsNothing);
      expect(find.text('99 × 99 = ?'), findsOneWidget);
      expect(find.text('Round 3 / 3'), findsOneWidget);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.digit8);
      await tester.pump();
      final current = container.read(strongSessionProvider)!;
      container.read(strongSessionProvider.notifier).state = {
        ...current,
        'tasks': [
          _choice,
          _sequence,
          {..._manual, 'a': 55},
        ],
      };
      await tester.pump();
      expect(find.text('55 × 99 = ?'), findsOneWidget);
      expect(find.text('99 × 99 = ?'), findsNothing);
      expect(find.text('—'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'countdown uses the capped absolute deadline, then blocks stale submit',
    (tester) async {
      final clock = tester.binding.clock;
      final start = clock.now().millisecondsSinceEpoch;
      final calls = <String>[];
      var state = {
        ..._state('ready'),
        'expiresAt': start + 5000,
        'prepareDeadline': start + 1500,
        'answerDeadline': start + 4000,
      };
      final container = await _page(tester, state, (method, [args]) async {
        calls.add(method);
        return {
          ...state,
          'phase': 'task',
          'answerDeadline': start + 10000,
          'wrong': false,
        };
      }, now: clock.now);
      expect(find.text('Get ready (2 s)'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Get ready (1 s)'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Retry task'), findsOneWidget);
      state = {...state, 'phase': 'task'};
      container.read(strongSessionProvider.notifier).state = state;
      await tester.pump();
      expect(find.text('3 seconds remaining'), findsOneWidget);
      final oldSubmit = tester
          .widget<FilledButton>(find.byKey(const Key('strong-choice-6')))
          .onPressed!;
      await tester.pump(const Duration(milliseconds: 2500));
      oldSubmit();
      expect(calls, isEmpty);
      expect(find.text('Retry task'), findsOneWidget);
      expect(find.textContaining('seconds remaining'), findsNothing);
      await tester.tap(find.text('Retry task'));
      await tester.pump();
      expect(calls, ['strongBegin']);
      expect(find.text('1 second remaining'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Not confirmed'), findsOneWidget);
      expect(find.byKey(const Key('emergency-hold')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'legacy state, timeout and corrupt progress never show a stale question',
    (tester) async {
      final state = {
        ..._state('ringing'),
        'tasks': [],
        'wrong': true,
        'prepareDeadline': 1,
        'progress': 5,
        'numbers': [2, 1, 3, 4],
        'settings': {'dismissTask': 'sequence', 'sequenceRounds': 3},
      };
      final container = await _page(
        tester,
        state,
        (method, [args]) async => state,
      );
      expect(find.textContaining('seconds remaining'), findsNothing);
      Future<void> replace(_State fields) async {
        container.read(strongSessionProvider.notifier).state = {
          ...state,
          ...fields,
        };
        await tester.pump();
      }

      await replace({'phase': 'timeout'});
      expect(find.text('Retry task'), findsOneWidget);
      expect(find.textContaining('seconds remaining'), findsNothing);
      expect(find.text('Try this step again.'), findsNothing);
      await replace({'phase': 'task'});
      expect(find.text('Round 2 / 3'), findsOneWidget);
      expect(find.text('Step 2 / 4'), findsOneWidget);
      await replace({
        'phase': 'task',
        'settings': {},
        'questions': [
          {'a': 5, 'b': 2, 'subtract': true},
        ],
        'progress': 0,
      });
      expect(find.text('5 − 2 = ?'), findsOneWidget);
      await replace({
        'phase': 'task',
        'tasks': [_choice],
        'taskIndex': 4,
      });
      expect(find.text('5 − 2 = ?'), findsNothing);
      expect(find.byKey(const Key('strong-choice-6')), findsNothing);
      expect(find.byKey(const Key('emergency-hold')), findsOneWidget);
      expect(
        StrongSessionService.active({
          'phase': 'cancelled',
          'expiresAt': state['expiresAt'],
        }),
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
