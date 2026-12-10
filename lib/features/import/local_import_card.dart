part of 'import_page.dart';

class _LocalImportCard extends StatelessWidget {
  const _LocalImportCard({
    required this.busy,
    required this.importContext,
    required this.encoding,
    required this.delimiter,
    required this.onPick,
    required this.onConfirmContext,
    required this.onEncodingChanged,
    required this.onDelimiterChanged,
  });

  final bool busy;
  final ImportContext importContext;
  final String encoding, delimiter;
  final VoidCallback onPick, onConfirmContext;
  final ValueChanged<String> onEncodingChanged, onDelimiterChanged;

  @override
  Widget build(BuildContext context) {
    final l = importL10n(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final locale = Localizations.localeOf(context);
    final contextLines = [
      if (importContext.semester case final semester?) semester.name,
      if (importContext.periodTimes case final plan?) plan.name,
      if (importContext.defaultWeeks.isNotEmpty)
        localeLabelValue(
          locale,
          l.importFieldWeeks,
          importContext.defaultWeeks.join(localeListSeparator(locale)),
        ),
    ].where((line) => line.isNotEmpty);

    return PageModule(
      child: Card(
        key: const Key('import-local-card'),
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  Row(
                    spacing: 12,
                    children: [
                      ExcludeSemantics(
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: colors.primaryContainer,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            Icons.folder_open_rounded,
                            color: colors.onPrimaryContainer,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 4,
                          children: [
                            Text(
                              l.wemustLocalSection,
                              style: theme.textTheme.titleMedium,
                            ),
                            Text(
                              l.importPickSubtitle,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  FilledButton.icon(
                    onPressed: busy ? null : onPick,
                    icon: const Icon(Icons.upload_file_outlined),
                    label: Text(l.importPickTitle, textAlign: TextAlign.center),
                  ),
                  _LocalImportActions(
                    children: [
                      OutlinedButton.icon(
                        key: const Key('import-manage-templates'),
                        onPressed: busy
                            ? null
                            : () => Navigator.push<void>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => const ImportTemplatesPage(),
                                ),
                              ),
                        icon: const Icon(Icons.rule_rounded),
                        label: Text(
                          l.importTemplates,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const Key('import-manage-plans'),
                        onPressed: busy
                            ? null
                            : () => Navigator.push<void>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => const ImportPlansPage(),
                                ),
                              ),
                        icon: const Icon(Icons.schedule_rounded),
                        label: Text(l.importPlans, textAlign: TextAlign.center),
                      ),
                      OutlinedButton.icon(
                        key: const Key('import-confirm-context'),
                        onPressed: busy ? null : onConfirmContext,
                        icon: const Icon(Icons.checklist_rounded),
                        label: Text(
                          l.importContextButton,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ),
                  if (importContext.confirmed)
                    DecoratedBox(
                      key: const Key('import-context-summary'),
                      decoration: BoxDecoration(
                        color: BackgroundPageScope.surface(
                          context,
                          colors.secondaryContainer.withValues(alpha: .55),
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          spacing: 8,
                          children: [
                            Icon(
                              Icons.check_circle_outline_rounded,
                              size: 18,
                              color: colors.onSecondaryContainer,
                            ),
                            Expanded(
                              child: Text(
                                contextLines.isEmpty
                                    ? l.importAuto
                                    : contextLines.join('\n'),
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            _ImportParsingOptions(
              busy: busy,
              encoding: encoding,
              delimiter: delimiter,
              onEncodingChanged: onEncodingChanged,
              onDelimiterChanged: onDelimiterChanged,
            ),
          ],
        ),
      ),
    );
  }
}

class _ImportStageCard extends StatelessWidget {
  const _ImportStageCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => PageModule(
    child: Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: children,
        ),
      ),
    ),
  );
}

class _LocalImportActions extends StatelessWidget {
  const _LocalImportActions({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final width = constraints.maxWidth / scale;
      if (width >= 620) return _row(children);
      return Column(
        spacing: 8,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: width >= 380
            ? [_row(children.take(2)), children.last]
            : children,
      );
    },
  );

  Widget _row(Iterable<Widget> actions) => IntrinsicHeight(
    child: Row(
      spacing: 8,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final action in actions) Expanded(child: action)],
    ),
  );
}

class _ImportParsingOptions extends StatefulWidget {
  const _ImportParsingOptions({
    required this.busy,
    required this.encoding,
    required this.delimiter,
    required this.onEncodingChanged,
    required this.onDelimiterChanged,
  });

  final bool busy;
  final String encoding, delimiter;
  final ValueChanged<String> onEncodingChanged, onDelimiterChanged;

  @override
  State<_ImportParsingOptions> createState() => _ImportParsingOptionsState();
}

class _ImportParsingOptionsState extends State<_ImportParsingOptions> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final l = importL10n(context);
    final theme = Theme.of(context);
    final reduced = MediaQuery.disableAnimationsOf(context);
    const duration = Duration(milliseconds: 180);
    final body = _expanded
        ? Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                _choice(
                  key: const Key('import-csv-encoding'),
                  label: l.importEncoding,
                  value: widget.encoding,
                  choices: {
                    'auto': l.importAuto,
                    'utf-8': 'UTF-8',
                    'gbk': 'GBK',
                    'gb18030': 'GB18030',
                  },
                  onChanged: widget.onEncodingChanged,
                ),
                _choice(
                  key: const Key('import-csv-delimiter'),
                  label: l.importDelimiter,
                  value: widget.delimiter,
                  choices: {
                    '': l.importAuto,
                    ',': l.importComma,
                    ';': l.importSemicolon,
                    '\t': l.importTab,
                  },
                  onChanged: widget.onDelimiterChanged,
                ),
                Column(
                  spacing: 4,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.importFormatTitle,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(l.importHelp, style: theme.textTheme.bodySmall),
                  ],
                ),
              ],
            ),
          )
        : const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: _expanded,
          child: ListTile(
            key: const Key('import-parsing-options'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            leading: const Icon(Icons.tune_rounded),
            title: Text(l.importParsingOptions),
            trailing: AnimatedRotation(
              turns: _expanded ? .5 : 0,
              duration: reduced ? Duration.zero : duration,
              curve: Curves.easeOutCubic,
              child: const Icon(Icons.expand_more_rounded),
            ),
            onTap: () => setState(() => _expanded = !_expanded),
          ),
        ),
        if (reduced)
          body
        else
          AnimatedSize(
            alignment: Alignment.topCenter,
            duration: duration,
            curve: Curves.easeOutCubic,
            child: AnimatedSwitcher(
              duration: duration,
              layoutBuilder: (current, outgoing) => Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final child in outgoing)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: ExcludeFocus(
                          child: ExcludeSemantics(child: child),
                        ),
                      ),
                    ),
                  ?current,
                ],
              ),
              child: body,
            ),
          ),
      ],
    );
  }

  Widget _choice({
    required Key key,
    required String label,
    required String value,
    required Map<String, String> choices,
    required ValueChanged<String> onChanged,
  }) => DropdownButtonFormField<String>(
    key: key,
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final choice in choices.entries)
        DropdownMenuItem(value: choice.key, child: Text(choice.value)),
    ],
    onChanged: widget.busy
        ? null
        : (choice) {
            if (choice != null) onChanged(choice);
          },
  );
}
