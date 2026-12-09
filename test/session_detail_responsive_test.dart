import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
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
  }) async {
    await tester.binding.setSurfaceSize(Size(width, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: brightness == Brightness.light
              ? AppTheme.light()
              : AppTheme.dark(),
          locale: const Locale('en'),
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

  testWidgets('detail icons align to the first line at 320dp and 1.8× text', (
    tester,
  ) async {
    const room = 'A1';
    await open(tester, 320, 1.8, detail: session.copyWith(room: room));

    void expectAligned(IconData icon, String value, {required bool wraps}) {
      final text = find.text(value);
      final paragraph = tester.renderObject<RenderParagraph>(text);
      final painter = TextPainter(
        text: paragraph.text,
        textDirection: paragraph.textDirection,
        textScaler: paragraph.textScaler,
        textHeightBehavior: paragraph.textHeightBehavior,
      )..layout(maxWidth: paragraph.constraints.maxWidth);
      final lines = painter.computeLineMetrics();
      painter.dispose();
      expect(lines.length > 1, wraps);
      expect(
        tester.getCenter(find.byIcon(icon)).dy,
        closeTo(tester.getTopLeft(text).dy + lines.first.height / 2, .75),
      );
    }

    expectAligned(Icons.room_outlined, room, wraps: false);
    expectAligned(Icons.notes_rounded, session.note!, wraps: true);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 600.0, 900.0]) {
    testWidgets(
      'grouped details and actions fit at ${width.toInt()}dp and 1.8× text',
      (tester) async {
        await open(tester, width, 1.8, brightness: Brightness.dark);
        expect(find.text('Mathematics'), findsOneWidget);
        expect(find.text('MATH101'), findsOneWidget);
        expect(find.text('2026-10-01'), findsOneWidget);
        expect(find.text('09:00 – 10:00'), findsOneWidget);
        expect(find.text('60 min'), findsOneWidget);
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
    expect(find.textContaining('Ada Lovelace'), findsNothing);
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
