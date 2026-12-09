import 'package:flutter/material.dart';
import 'package:orbit/core/widgets/adaptive_action_pair.dart';
import 'package:orbit/l10n/app_localizations.dart';

Future<bool> confirmWithSteps(
  BuildContext context, {
  required List<(String title, String content)> steps,
  String? finalDeleteLabel,
  Widget? finalContent,
}) async {
  final l10n = AppLocalizations.of(context)!;

  for (var i = 0; i < steps.length; i++) {
    final step = steps[i];
    final isLast = i == steps.length - 1;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(step.$1),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(step.$2),
            if (isLast && finalContent != null) finalContent,
          ],
        ),
        actions: [
          AdaptiveActionPair.dialog(
            first: TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.actionCancel, textAlign: TextAlign.center),
            ),
            second: FilledButton(
              onPressed: () => Navigator.pop(context, true),
              style: isLast
                  ? FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                      foregroundColor: Theme.of(context).colorScheme.onError,
                    )
                  : null,
              child: Text(
                isLast
                    ? (finalDeleteLabel ?? l10n.actionDelete)
                    : l10n.actionContinue,
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return false;
    }
  }
  return true;
}
