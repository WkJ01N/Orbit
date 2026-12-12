import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/features/deadline/moodle_sync_feedback.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/must_cas_client.dart';

Future<void> saveWemustSettings(
  BuildContext context,
  WidgetRef ref,
  WemustSyncSettings Function(WemustSyncSettings) update,
) async {
  try {
    await ref.read(wemustSyncProvider.notifier).updateSettings(update);
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showAppSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context)!.wemustSettingsFailed),
      ),
      isError: true,
    );
  }
}

String wemustDateLabel(BuildContext context, DateTime date) {
  final local = date.toLocal();
  final l = MaterialLocalizations.of(context);
  final time = l.formatTimeOfDay(
    TimeOfDay.fromDateTime(local),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return '${l.formatCompactDate(local)} $time';
}

bool wemustNeedsSignIn(WemustAuthErrorCode? code) => switch (code) {
  WemustAuthErrorCode.invalidCredentials ||
  WemustAuthErrorCode.missingCredentials ||
  WemustAuthErrorCode.accountLocked ||
  WemustAuthErrorCode.captchaRequired ||
  WemustAuthErrorCode.tokenMissing ||
  WemustAuthErrorCode.tokenExpired => true,
  _ => false,
};

class WemustSyncNotice extends StatelessWidget {
  const WemustSyncNotice({
    super.key,
    required this.message,
    this.warning = false,
    this.action,
  });

  factory WemustSyncNotice.moodle(
    AppLocalizations l,
    WemustAuthErrorCode failure, {
    required VoidCallback? onRelogin,
  }) {
    final needsSignIn = wemustNeedsSignIn(failure);
    return WemustSyncNotice(
      message: moodleSyncErrorMessage(l, failure),
      warning: needsSignIn,
      action: needsSignIn
          ? TextButton(
              key: const Key('wemust-moodle-relogin'),
              onPressed: onRelogin,
              child: Text(l.wemustRelogin),
            )
          : null,
    );
  }

  final String message;
  final bool warning;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = warning
        ? colors.onTertiaryContainer
        : colors.onErrorContainer;
    final style = theme.textTheme.bodyMedium?.copyWith(color: foreground);
    final firstLineHeight =
        MediaQuery.textScalerOf(context).scale(style?.fontSize ?? 14) *
        (style?.height ?? 1.4);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: warning ? colors.tertiaryContainer : colors.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            ExcludeSemantics(
              child: SizedBox(
                height: firstLineHeight,
                child: Center(
                  child: Icon(
                    warning
                        ? Icons.warning_amber_rounded
                        : Icons.error_outline_rounded,
                    color: foreground,
                    size: 20,
                  ),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(message, style: style),
                  ),
                  ?action,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
