import 'package:flutter/material.dart';
import 'package:orbit/core/theme/layout_breakpoints.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> showWebDavJianguoyunGuide(BuildContext context) =>
    showAdaptiveBottomSheet<void>(
      context: context,
      maxDialogWidth: 560,
      builder: (_) => const _JianguoyunGuide(),
    );

class _JianguoyunGuide extends StatefulWidget {
  const _JianguoyunGuide();

  @override
  State<_JianguoyunGuide> createState() => _JianguoyunGuideState();
}

class _JianguoyunGuideState extends State<_JianguoyunGuide> {
  bool _opening = false;
  bool _openFailed = false;

  Future<void> _openWebsite() async {
    if (_opening) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failure = AppLocalizations.of(
      context,
    )!.webdavJianguoyunGuideOpenFailed;
    setState(() {
      _opening = true;
      _openFailed = false;
    });
    bool opened;
    try {
      opened = await launchUrl(
        Uri.https('www.jianguoyun.com', '/'),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (mounted) {
      setState(() {
        _opening = false;
        _openFailed = !opened;
      });
    } else if (!opened && messenger != null && messenger.mounted) {
      messenger.showAppSnackBar(
        SnackBar(content: Text(failure)),
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= kNarrowDialogBreakpoint;
    final steps = [
      (l10n.webdavJianguoyunGuideSignIn, l10n.webdavJianguoyunGuideSignInBody),
      (
        l10n.webdavJianguoyunGuideSecurity,
        l10n.webdavJianguoyunGuideSecurityBody,
      ),
      (
        l10n.webdavJianguoyunGuidePassword,
        l10n.webdavJianguoyunGuidePasswordBody,
      ),
      (
        l10n.webdavJianguoyunGuideConnect,
        l10n.webdavJianguoyunGuideConnectBody,
      ),
    ];
    return SingleChildScrollView(
      key: const Key('webdav-jianguoyun-guide-sheet'),
      padding: EdgeInsets.fromLTRB(16, wide ? 20 : 0, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          Semantics(
            header: true,
            child: Text(
              l10n.webdavJianguoyunGuideTitle,
              style: theme.textTheme.titleLarge,
            ),
          ),
          for (final (index, (title, body)) in steps.indexed)
            Row(
              key: ValueKey('webdav-jianguoyun-guide-step-${index + 1}'),
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                DecoratedBox(
                  decoration: ShapeDecoration(
                    color: colors.primaryContainer,
                    shape: const StadiumBorder(),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    child: Text(
                      '${index + 1}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onPrimaryContainer,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      Text(title, style: theme.textTheme.titleSmall),
                      Text(body, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
              ],
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    l10n.webdavJianguoyunGuideFaqTitle,
                    style: theme.textTheme.titleSmall,
                  ),
                  Text(
                    l10n.webdavJianguoyunGuideFaq,
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
          if (_openFailed)
            Semantics(
              liveRegion: true,
              child: Text(
                l10n.webdavJianguoyunGuideOpenFailed,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.error,
                ),
              ),
            ),
          OutlinedButton.icon(
            key: const Key('webdav-jianguoyun-guide-open-site'),
            onPressed: _opening ? null : _openWebsite,
            icon: const Icon(Icons.open_in_new_rounded),
            label: Text(l10n.webdavJianguoyunGuideOpenSite),
          ),
        ],
      ),
    );
  }
}
