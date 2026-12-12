import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/features/grid/week_calendar_utils.dart';
import 'package:orbit/features/session/session_detail_sheet.dart';
import 'package:orbit/features/session/session_metadata.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/app_providers.dart';

class SessionSearchPage extends ConsumerStatefulWidget {
  const SessionSearchPage({super.key});

  static Future<void> show(BuildContext context) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (context) => const SessionSearchPage()),
    );
  }

  @override
  ConsumerState<SessionSearchPage> createState() => _SessionSearchPageState();
}

class _SessionSearchPageState extends ConsumerState<SessionSearchPage> {
  static const _resultLimit = 100;

  final _controller = TextEditingController();
  List<CourseSession> _results = [];
  bool _searched = false;
  bool _loading = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _controller.text.trim();
    if (query.isEmpty) {
      setState(() {
        _results = [];
        _searched = false;
      });
      return;
    }

    setState(() => _loading = true);
    try {
      final results = await ref
          .read(scheduleRepositoryProvider)
          .searchSessions(query);
      if (mounted) {
        setState(() {
          _results = results;
          _searched = true;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        final l10n = AppLocalizations.of(context)!;
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(
            duration: const Duration(seconds: 6),
            content: PageModule(
              child: Text(l10n.searchFailed(l10n.errorDetail(e))),
            ),
          ),
        );
      }
    }
  }

  Future<void> _openSession(CourseSession session) async {
    ref.read(selectedScheduleDateProvider.notifier).state = session.date;
    ref.read(selectedWeekStartProvider.notifier).state = weekStartFor(
      session.date,
    );
    navigateToAppTab(ref, AppTab.grid);
    // Capture the navigator's own context before popping so the detail sheet is
    // shown on a context that stays mounted after the search page is removed.
    final navigator = Navigator.of(context);
    final navigatorContext = navigator.context;
    navigator.pop();
    await SessionDetailSheet.show(navigatorContext, session);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return BackgroundScaffold(
      appBar: AppBar(title: PageModule(child: Text(l10n.searchSessions))),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: PageModule(
              child: TextField(
                controller: _controller,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: l10n.searchHint,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: l10n.searchSessions,
                    icon: const Icon(Icons.search),
                    onPressed: _search,
                  ),
                ),
                onSubmitted: (_) => _search(),
              ),
            ),
          ),
          if (!_loading && _results.length >= _resultLimit)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: PageModule(
                child: Text(
                  l10n.searchResultsTruncated(_resultLimit),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _results.isEmpty
                ? Center(
                    child: PageModule(
                      child: Text(
                        _searched ? l10n.searchNoResults : l10n.searchHint,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: _results.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final session = _results[index];
                      return PageModule(
                        child: ListTile(
                          title: Text(session.displayName),
                          subtitle: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 2,
                            children: [
                              Text(sessionScheduleLabel(session)),
                              if (session.room.trim().isNotEmpty)
                                Text(session.room),
                            ],
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _openSession(session),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
