import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/features/import/import_labels.dart';
import 'package:orbit/features/settings/update_page.dart';
import 'package:orbit/features/settings/webdav_connection_form.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/sync_update_text.dart';
import 'package:orbit/services/app_update_service.dart';
import 'package:orbit/services/webdav_client.dart';

void main() {
  const detail = 'private/path?token=secret';
  for (final locale in supportedAppLocales) {
    final l10n = lookupL10n(locale);
    test('$locale maps system errors without exposing native details', () {
      for (final (error, reason) in [
        (const FileSystemException(detail), l10n.errorFileAccess),
        (TimeoutException(detail), l10n.errorTimeout),
        (const SocketException(detail), l10n.errorConnection),
        (const FormatException(detail), l10n.errorInvalidData),
        (
          PlatformException(code: 'denied', message: detail),
          l10n.errorPermission,
        ),
        (StateError(detail), l10n.errorRetry),
      ]) {
        expect(l10n.errorDetail(error), reason);
        expect(l10n.exportFailed(reason), isNot(contains(detail)));
        expect(importErrorMessage(l10n, error), isNot(contains(detail)));
      }
      expect(
        importErrorMessage(l10n, const FormatException('invalidWeeks')),
        l10n.importErrorInvalidWeeks,
      );
      expect(
        webDavErrorMessage(
          l10n,
          const WebDavException(WebDavErrorCode.conflict, detail),
        ),
        l10n.webdavConflictError,
      );
    });

    testWidgets('$locale keeps actionable update guidance', (tester) async {
      final t = SyncUpdateText(locale);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: supportedAppLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: const SizedBox.shrink(key: Key('home')),
        ),
      );
      final context = tester.element(find.byKey(const Key('home')));
      expect(
        updateErrorMessage(
          context,
          PlatformException(code: 'install_permission', message: detail),
        ),
        t.installPermission,
      );
      expect(
        updateErrorMessage(context, const UpdateVerificationException(detail)),
        t.verificationFailed,
      );
      expect(
        updateErrorMessage(
          context,
          PlatformException(code: 'update_inspection', message: detail),
        ),
        t.verificationFailed,
      );
      expect(
        updateErrorMessage(context, const HttpException(detail)),
        contains(l10n.errorConnection),
      );
      expect(
        updateErrorMessage(context, StateError(detail)),
        isNot(contains(detail)),
      );
    });
  }
}
