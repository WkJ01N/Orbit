import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/features/notices/campus_notices_page.dart';
import 'package:orbit/features/notices/notice_app_bar.dart';
import 'package:orbit/features/search/session_search_page.dart';
import 'package:orbit/features/session/session_add_action.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/campus_notice_providers.dart';

class UpcomingAppBar extends ConsumerWidget implements PreferredSizeWidget {
  const UpcomingAppBar({
    super.key,
    required this.progress,
    required this.showBackButton,
  });

  final ValueListenable<double> progress;
  final bool showBackButton;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final signedIn = ref.watch(campusNoticesProvider.select((s) => s.signedIn));
    final canAdd =
        !showBackButton &&
        ref.watch(upcomingSessionsProvider.select((s) => s.hasValue));
    final add = canAdd
        ? PageModule(
            child: IconButton(
              key: const Key('upcoming-add-session'),
              icon: const Icon(Icons.add, size: 21),
              tooltip: l.addSession,
              onPressed: () => showSessionAddAction(context),
            ),
          )
        : null;
    final search = PageModule(
      child: IconButton(
        key: const Key('upcoming-search'),
        icon: const Icon(Icons.search),
        tooltip: l.searchSessions,
        onPressed: () => SessionSearchPage.show(context),
      ),
    );
    return ValueListenableBuilder<double>(
      valueListenable: progress,
      child: NoticeBarTitle(l.upcomingTitle),
      builder: (context, t, title) {
        // Use the same reversible progress as the body, including when a drag
        // changes direction. Reveal the settings icon only once search moves.
        final outgoing = 1 - const Interval(0, .68).transform(t);
        final incoming = const Interval(.32, 1).transform(t);
        return IgnorePointer(
          ignoring: t > 0,
          child: ExcludeFocus(
            excluding: t > 0,
            child: noticeAppBar(
              reveal: t,
              leading: showBackButton
                  ? const BackButton()
                  : Stack(
                      alignment: Alignment.center,
                      children: [
                        if (add != null)
                          _PullIcon(visibility: outgoing, child: add),
                        if (t > 0)
                          _PullIcon(
                            visibility: incoming,
                            child: const BackButtonIcon(),
                          ),
                      ],
                    ),
              title: Tooltip(
                message: l.campusNotices,
                child: InkWell(
                  key: const Key('upcoming-notices'),
                  borderRadius: BorderRadius.circular(24),
                  onTap: () => CampusNoticesPage.show(context),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: 12 * (1 - t),
                      vertical: 8,
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        ExcludeSemantics(
                          excluding: t >= .5,
                          child: Opacity(opacity: 1 - t, child: title),
                        ),
                        if (t > 0)
                          ExcludeSemantics(
                            excluding: t < .5,
                            child: Opacity(
                              opacity: t,
                              child: NoticeBarTitle(l.campusNotices),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              search: ExcludeSemantics(
                excluding: t > 0,
                child: _PullIcon(
                  visibility: signedIn ? 1 : outgoing,
                  child: search,
                ),
              ),
              preferences: signedIn && t > 0
                  ? _PullIcon(
                      visibility: const Interval(.46, 1).transform(t),
                      child: const Icon(Icons.tune),
                    )
                  : null,
            ),
          ),
        );
      },
    );
  }
}

class _PullIcon extends StatelessWidget {
  const _PullIcon({required this.visibility, required this.child});
  final double visibility;
  final Widget child;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: visibility,
    child: Transform.scale(
      scale: MediaQuery.disableAnimationsOf(context)
          ? 1
          : .78 + .22 * visibility,
      child: child,
    ),
  );
}
