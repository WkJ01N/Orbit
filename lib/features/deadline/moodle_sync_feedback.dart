import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/services/must_cas_client.dart';

String moodleSyncResultMessage(AppLocalizations l, MoodleSyncSummary summary) =>
    summary.hasChanges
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
