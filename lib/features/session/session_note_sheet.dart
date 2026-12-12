import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_operation.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/wemust_lesson_mapper.dart' show visibleExamNote;

class SessionNoteSheet extends ConsumerStatefulWidget {
  const SessionNoteSheet({super.key, required this.session});

  final CourseSession session;

  static Future<bool?> show(BuildContext context, CourseSession session) =>
      showAdaptiveBottomSheet<bool>(
        context: context,
        builder: (context) => SessionNoteSheet(session: session),
      );

  @override
  ConsumerState<SessionNoteSheet> createState() => _SessionNoteSheetState();
}

class _SessionNoteSheetState extends ConsumerState<SessionNoteSheet> {
  late final TextEditingController _noteController;
  bool _saving = false;
  bool _deleted = false;

  @override
  void initState() {
    super.initState();
    final session = widget.session;
    _noteController = TextEditingController(
      text: session.isExam ? visibleExamNote(session.note) : session.note,
    );
  }

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    final l10n = AppLocalizations.of(context)!;
    final note = _noteController.text.trim();
    final route = ModalRoute.of(context);
    var expectedNote = widget.session.note;

    setState(() => _saving = true);
    try {
      final repository = ref.read(scheduleRepositoryProvider);
      while (mounted) {
        final result = await repository.saveNote(
          widget.session.id,
          expectedNote: expectedNote,
          nextNote: note.isEmpty ? null : note,
        );
        if (!mounted) return;
        if (result.status == SessionNoteStatus.saved) refreshSchedule(ref);
        if (route?.isCurrent == false) return;
        switch (result.status) {
          case SessionNoteStatus.saved:
            final messenger = ScaffoldMessenger.of(context);
            Navigator.pop(context, true);
            messenger.showAppSnackBar(
              SnackBar(content: Text(l10n.sessionNoteSaved)),
            );
            return;
          case SessionNoteStatus.deleted:
            setState(() => _deleted = true);
            return;
          case SessionNoteStatus.conflict:
            final replace = await _confirmReplace(result.currentNote, note);
            if (replace != true) return;
            // Only the value just shown to the user may be overwritten.
            expectedNote = result.currentNote;
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(
            duration: const Duration(seconds: 6),
            content: Text(l10n.sessionSaveFailed(l10n.errorDetail(e))),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<bool?> _confirmReplace(String? current, String draft) {
    final locale = Localizations.localeOf(context);
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(
          current == null
              ? pickLocalized(locale, 'Note cleared', '备注已清空', '備註已清空')
              : pickLocalized(locale, 'Note changed', '备注已更改', '備註已變更'),
        ),
        content: current == null ? null : SelectableText(current),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppLocalizations.of(context)!.actionCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              draft.isEmpty
                  ? pickLocalized(locale, 'Clear note', '清空备注', '清空備註')
                  : pickLocalized(locale, 'Use my draft', '用草稿覆盖', '用草稿覆蓋'),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        ModalRoute.of(context) is ModalBottomSheetRoute ? 0 : 16,
        20,
        24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.sessionNoteTitle,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _noteController,
            readOnly: _saving,
            minLines: 1,
            maxLines: 5,
            textAlignVertical: TextAlignVertical.top,
            decoration: InputDecoration(
              hintText: l10n.sessionNoteHint,
              errorText: _deleted
                  ? pickLocalized(
                      Localizations.localeOf(context),
                      'This class was deleted. Copy your note before closing.',
                      '该课次已删除，无法保存。请在关闭前复制备注。',
                      '該課次已刪除，無法儲存。請在關閉前複製備註。',
                    )
                  : null,
              errorMaxLines: 4,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 12,
              ),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving || _deleted ? null : _save,
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(l10n.actionApply),
          ),
        ],
      ),
    );
  }
}
