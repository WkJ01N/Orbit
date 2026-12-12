import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/features/reminder/strong_badge.dart';
import 'package:orbit/features/session/session_detail_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final session = CourseSession(
    id: 'example',
    classType: 'Class',
    room: 'Room 1',
    date: DateTime(2026, 10, 1),
    weekday: 4,
    courseName: 'Mathematics',
    courseCode: 'MATH101',
    section: 'A',
    startAt: DateTime(2026, 10, 1, 9),
    endAt: DateTime(2026, 10, 1, 10),
    teachers: const ['Ada Lovelace', 'Emmy Noether'],
    faculty: 'School of Mathematics and Computational Sciences',
    semester: '2026',
    note: 'Bring the study guide and the practice sheet.',
  );

  Future<void> open(
    WidgetTester tester,
    double width,
    double scale, {
    Brightness brightness = Brightness.light,
    CourseSession? detail,
    Locale locale = const Locale('en'),
    bool strong = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          strongCourseIdsProvider.overrideWith(
            (_) async => {if (strong) (detail ?? session).id},
          ),
        ],
        child: MaterialApp(
          theme: brightness == Brightness.light
              ? AppTheme.light()
              : AppTheme.dark(),
          locale: locale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: DefaultTextHeightBehavior(
              textHeightBehavior: const TextHeightBehavior(
                leadingDistribution: TextLeadingDistribution.even,
              ),
              child: child!,
            ),
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () =>
                    SessionDetailSheet.show(context, detail ?? session),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  void expectOpticalAlignment(
    WidgetTester tester,
    Finder icon,
    String value, {
    bool? wraps,
  }) {
    final text = find.textContaining(value);
    final paragraph = tester.renderObject<RenderParagraph>(text);
    final baseline = paragraph.getDryBaseline(
      paragraph.constraints,
      TextBaseline.alphabetic,
    )!;
    final fontSize = paragraph.textScaler.scale(
      paragraph.text.style!.fontSize!,
    );
    expect(
      tester.getCenter(icon).dy,
      closeTo(tester.getTopLeft(text).dy + baseline - fontSize * .35, .65),
    );

    if (wraps != null) {
      final painter = TextPainter(
        text: paragraph.text,
        textDirection: paragraph.textDirection,
        textScaler: paragraph.textScaler,
        textHeightBehavior: paragraph.textHeightBehavior,
      )..layout(maxWidth: paragraph.constraints.maxWidth);
      expect(painter.computeLineMetrics().length > 1, wraps);
      painter.dispose();
    }
  }

  testWidgets('English detail actions show complete short labels at 320px', (
    tester,
  ) async {
    await open(tester, 320, 1);
    for (final label in ['Edit', 'Color & icon', 'Note', 'Delete']) {
      expect(find.text(label), findsOneWidget);
      final value = tester.widget<Text>(find.text(label));
      expect(value.overflow, isNot(TextOverflow.ellipsis));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'detail icons align to the first line ink at 320dp and 1.8× text',
    (tester) async {
      const room = 'C506';
      await open(tester, 320, 1.8, detail: session.copyWith(room: room));

      expectOpticalAlignment(
        tester,
        find.byIcon(Icons.calendar_today_outlined),
        '2026-10-01',
      );
      expectOpticalAlignment(
        tester,
        find.byIcon(Icons.schedule_outlined),
        '09:00 – 10:00',
      );
      expectOpticalAlignment(
        tester,
        find.byIcon(Icons.room_outlined),
        room,
        wraps: false,
      );
      expectOpticalAlignment(
        tester,
        find.byIcon(Icons.notes_rounded),
        session.note!,
        wraps: true,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('strong reminder shares the detail icon and text columns', (
    tester,
  ) async {
    const teachers = ['陈老师'];
    const faculty = '工程学院';
    await open(
      tester,
      320,
      1.8,
      detail: session.copyWith(teachers: teachers, faculty: faculty),
      locale: const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      strong: true,
    );
    final dateIcon = find.byIcon(Icons.calendar_today_outlined);
    final bell = find.byIcon(Icons.notifications_active_outlined);
    final strongLabel = find.text('强提醒');
    expect(tester.getSize(bell), const Size.square(18));
    expect(tester.getTopLeft(bell).dx, tester.getTopLeft(dateIcon).dx);
    expect(
      tester.getTopLeft(strongLabel).dx,
      tester.getTopLeft(find.text('2026-10-01')).dx,
    );
    expectOpticalAlignment(tester, bell, '强提醒');
    expectOpticalAlignment(
      tester,
      find.byIcon(Icons.person_outline_rounded),
      teachers.single,
    );
    expectOpticalAlignment(
      tester,
      find.byIcon(Icons.school_outlined).last,
      faculty,
    );
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 600.0, 900.0]) {
    testWidgets(
      'grouped details and actions fit at ${width.toInt()}dp and 1.8× text',
      (tester) async {
        await open(tester, width, 1.8, brightness: Brightness.dark);
        final handle = find.byType(OrbitBottomSheetHandle);
        if (width == 320) {
          final sheet = find.byType(BottomSheet);
          final detail = find.byType(SessionDetailSheet);
          expect(handle, findsOneWidget);
          expect(tester.getSize(handle).height, 26);
          expect(
            tester.getTopLeft(detail).dy - tester.getTopLeft(sheet).dy,
            26,
          );
        } else {
          expect(find.byType(Dialog), findsOneWidget);
          expect(handle, findsNothing);
        }
        expect(find.text('Mathematics'), findsOneWidget);
        expect(find.text('MATH101'), findsOneWidget);
        expect(find.text('2026-10-01'), findsOneWidget);
        final time = find.textContaining('09:00 – 10:00');
        final duration = find.text('60 min');
        expect(time, findsOneWidget);
        expect(duration, findsOneWidget);
        if (width == 320) {
          expect(tester.getTopLeft(duration).dx, tester.getTopLeft(time).dx);
          expect(
            tester.getTopLeft(duration).dy,
            greaterThan(tester.getTopLeft(time).dy),
          );
        }
        expect(find.text('Room 1'), findsOneWidget);
        expect(find.textContaining('Ada Lovelace'), findsOneWidget);
        expect(find.text(session.faculty), findsOneWidget);
        expect(find.text(session.note!), findsOneWidget);
        final edit = find.widgetWithText(
          OutlinedButton,
          width == 900 ? 'Edit class' : 'Edit',
        );
        final note = find.widgetWithText(
          OutlinedButton,
          width == 900 ? 'Add note' : 'Note',
        );
        expect(tester.getSize(edit), tester.getSize(note));
        final danger = find.byIcon(Icons.delete_outline);
        await tester.ensureVisible(danger);
        await tester.pumpAndSettle();
        expect(danger.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('exam badge updates after applying a custom icon', (
    tester,
  ) async {
    await open(
      tester,
      320,
      1.4,
      detail: session.copyWith(kind: SessionKind.exam),
    );
    expect(find.text('Exam'), findsOneWidget);
    expect(find.text('Ada Lovelace, Emmy Noether'), findsOneWidget);
    expect(
      tester
          .widget<Icon>(find.byKey(const Key('session-detail-course-icon')))
          .icon,
      Icons.quiz_outlined,
    );
    final appearance = find.widgetWithText(OutlinedButton, 'Color & icon');
    await tester.ensureVisible(appearance);
    await tester.tap(appearance);
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate((widget) => widget is SegmentedButton),
      findsOneWidget,
    );
    expect(find.byType(SessionDetailSheet), findsOneWidget);
    await tester.tap(find.text('Icon'));
    await tester.pumpAndSettle();
    final science = find.byKey(
      const ValueKey('course-appearance-icon-science'),
    );
    await tester.ensureVisible(science);
    await tester.tap(science);
    final apply = find.byKey(const Key('course-appearance-apply'));
    await tester.ensureVisible(apply);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Icon>(find.byKey(const Key('session-detail-course-icon')))
          .icon,
      Icons.science,
    );
    expect(tester.takeException(), isNull);
  });
}
