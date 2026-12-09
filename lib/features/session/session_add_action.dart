import 'package:orbit/models/v162_text.dart';
import 'package:flutter/material.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/models/deadline_text.dart';
import 'package:orbit/features/session/batch_session_edit_sheet.dart';
import 'package:orbit/features/session/session_edit_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';

enum SessionAddKind { single, batch, deadline, exam }

Future<void> showSessionAddAction(BuildContext context) async {
  final l10n = AppLocalizations.of(context)!;
  final kind = await showAdaptiveBottomSheet<SessionAddKind>(
    context: context,
    builder: (sheetContext) => SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(
              l10n.addSessionChoiceTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          ListTile(
            leading: const Icon(Icons.event_outlined),
            title: Text(l10n.addSingleSession),
            onTap: () => Navigator.pop(sheetContext, SessionAddKind.single),
          ),
          ListTile(
            leading: const Icon(Icons.event_repeat_outlined),
            title: Text(l10n.addBatchSessions),
            onTap: () => Navigator.pop(sheetContext, SessionAddKind.batch),
          ),
          ListTile(
            leading: const Icon(Icons.flag_outlined),
            title: Text(DeadlineText.of(context).addDeadline),
            onTap: () => Navigator.pop(sheetContext, SessionAddKind.deadline),
          ),
          ListTile(
            leading: const Icon(Icons.assignment_outlined),
            title: Text(V162Text.of(context).addExam),
            onTap: () => Navigator.pop(sheetContext, SessionAddKind.exam),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (!context.mounted || kind == null) return;
  if (kind == SessionAddKind.single) {
    await SessionEditSheet.showCreate(context);
  } else if (kind == SessionAddKind.batch) {
    await BatchSessionEditSheet.show(context);
  } else if (kind == SessionAddKind.exam) {
    await SessionEditSheet.showCreateExam(context);
  } else {
    await showDeadlineEditor(context);
  }
}
