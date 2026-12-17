import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/must_cas_client.dart';

Future<void> acknowledgeMoodleDeadlines(
  BuildContext context,
  WidgetRef ref,
  Set<String> ids,
) async {
  try {
    await ref.read(wemustSyncProvider.notifier).markMoodleDeadlinesRead(ids);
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

String moodleSyncResultMessage(AppLocalizations l, MoodleSyncSummary summary) =>
    summary.isHistory
    ? l.moodleHistorySummary(summary.added, summary.updated, summary.completed)
    : summary.hasChanges
    ? l.moodleSyncSummary(
        summary.total,
        summary.added,
        summary.updated,
        summary.completed,
      )
    : l.moodleSyncLatest;

String moodleSyncErrorMessage(AppLocalizations l, WemustAuthErrorCode code) =>
    switch (code) {
      WemustAuthErrorCode.missingCredentials => l.moodleSyncAuthError(
        l.wemustMissingCredentials,
      ),
      WemustAuthErrorCode.invalidCredentials => l.moodleSyncAuthError(
        l.wemustInvalidCredentials,
      ),
      WemustAuthErrorCode.accountLocked => l.moodleSyncAuthError(
        l.wemustAccountLocked,
      ),
      WemustAuthErrorCode.captchaRequired => l.moodleSyncAuthError(
        l.wemustCaptchaRequired,
      ),
      WemustAuthErrorCode.tokenMissing ||
      WemustAuthErrorCode.tokenExpired => l.moodleSyncSessionExpired,
      WemustAuthErrorCode.networkError => l.moodleSyncNetworkError,
      WemustAuthErrorCode.pageStructureChanged ||
      WemustAuthErrorCode.apiError ||
      WemustAuthErrorCode.unexpectedResponse => l.moodleSyncFailed,
    };
