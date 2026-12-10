import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/features/session/session_action_menu.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';

void main() {
  testWidgets('Windows course menu shows an icon for all four actions', (
    tester,
  ) async {
    const course = Key('desktop-course');
    final date = DateTime(2026, 12, 10);
    final session = CourseSession(
      id: 'desktop-course',
      classType: 'Lecture',
      room: 'A101',
      date: date,
      weekday: date.weekday,
      courseName: 'Physics',
      courseCode: 'PHY',
      section: '01',
      startAt: date.add(const Duration(hours: 10)),
      endAt: date.add(const Duration(hours: 11)),
      teachers: const [],
      faculty: '',
      semester: '',
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: Consumer(
                builder: (context, ref, _) => GestureDetector(
                  key: course,
                  behavior: HitTestBehavior.opaque,
                  onSecondaryTapUp: (details) => SessionActionMenu.show(
                    context: context,
                    ref: ref,
                    session: session,
                    position: details.globalPosition,
                  ),
                  child: const SizedBox(width: 120, height: 80),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(
      find.byKey(course),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    final items = find.byType(PopupMenuItem<SessionAction>);
    expect(items, findsNWidgets(4));
    const expected = {
      SessionAction.edit: Icons.edit_outlined,
      SessionAction.note: Icons.sticky_note_2_outlined,
      SessionAction.archive: Icons.archive_outlined,
      SessionAction.delete: Icons.delete_outline,
    };
    for (final MapEntry(key: action, value: icon) in expected.entries) {
      final row = find.byWidgetPredicate(
        (widget) =>
            widget is PopupMenuItem<SessionAction> && widget.value == action,
      );
      final leading = find.descendant(of: row, matching: find.byIcon(icon));
      expect(leading, findsOneWidget);
      expect(tester.widget<Icon>(leading).size, 20);
    }
  });
}
