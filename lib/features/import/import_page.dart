import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/widgets/statistics_deletion_choice.dart';
import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/features/import/import_labels.dart';
import 'package:orbit/features/import/import_plan_editor.dart';
import 'package:orbit/features/import/import_template_editor.dart';
import 'package:orbit/features/import/import_templates_page.dart';
import 'package:orbit/features/import/wemust_import_card.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/import_providers.dart';
import 'package:orbit/services/schedule_import_service.dart';

part 'local_import_card.dart';

class ImportPage extends ConsumerStatefulWidget {
  const ImportPage({super.key, this.showBackButton = false});
  final bool showBackButton;
  @override
  ConsumerState<ImportPage> createState() => _ImportPageState();
}

class _SelectedSheet {
  _SelectedSheet(this.sheet, this.bytes, this.encoding, this.analysis)
    : selected = analysis.recommended != null;
  final ImportSheet sheet;
  final List<int> bytes;
  final String encoding;
  RecognitionAnalysis analysis;
  List<ScheduleImportTemplate> get candidates => analysis.templates;
  bool selected;
  ScheduleImportTemplate? template;
  ScheduleParseResult? result;
}

class _ImportPageState extends ConsumerState<ImportPage> {
  bool _busy = false, _importing = false, _skip = false;
  int _generation = 0;
  String _encoding = 'auto', _delimiter = '';
  String? _error;
  final List<String> _fileErrors = [];
  List<_SelectedSheet> _sheets = [];
  ScheduleParseResult? _result;
  ImportContext _context = const ImportContext();
  ImportWorker<dynamic>? _worker;
  @override
  void dispose() {
    _generation++;
    _worker?.cancel();
    super.dispose();
  }

  void _invalidate() {
    _generation++;
    _worker?.cancel();
    setState(() {
      _result = null;
      _skip = false;
      _error = null;
      _busy = false;
      for (final s in _sheets) {
        s.result = null;
      }
    });
  }

  Future<void> _reanalyzeTemplates(
    List<ScheduleImportTemplate> templates,
  ) async {
    if (_sheets.isEmpty || _busy || _importing) return;
    _invalidate();
    final generation = ++_generation;
    setState(() => _busy = true);
    try {
      for (final sheet in _sheets) {
        final worker = createCandidateWorker(sheet.sheet, templates);
        _worker = worker;
        final analysis = await worker.run();
        if (!mounted || generation != _generation) return;
        sheet.analysis = analysis;
        if (sheet.template?.builtIn == false) {
          sheet.template = templates
              .where((template) => template.id == sheet.template!.id)
              .firstOrNull;
        }
      }
      if (mounted && generation == _generation) setState(() {});
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = importErrorMessage(importL10n(context), error));
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _pick() async {
    if (_busy || _importing) return;
    _invalidate();
    final generation = ++_generation;
    setState(() => _busy = true);
    var picked = false;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xlsx', 'csv'],
        allowMultiple: true,
        withData: false,
        withReadStream: true,
      );
      if (result == null || !mounted || generation != _generation) return;
      picked = true;
      setState(() {
        _sheets = [];
        _fileErrors.clear();
      });
      final service = ref.read(scheduleImportServiceProvider);
      final buffers = await service.readSelection(result.files);
      if (!mounted || generation != _generation) return;
      final config = await ref.read(importConfigurationProvider.future);
      final sheets = <_SelectedSheet>[], errors = <String>[];
      for (final (index, file) in result.files.indexed) {
        if (!mounted || generation != _generation) return;
        try {
          final bytes = buffers[index];
          final read = await service.readFile(
            bytes,
            file.name,
            encoding: _encoding,
            delimiter: _delimiter,
            onWorker: (w) => _worker = w,
          );
          if (!mounted || generation != _generation) return;
          for (final sheet in read.sheets) {
            final worker = createCandidateWorker(sheet, config.templates);
            _worker = worker;
            final analysis = await worker.run();
            if (!mounted || generation != _generation) return;
            sheets.add(
              _SelectedSheet(
                sheet,
                read.encoding.isEmpty ? const [] : bytes,
                read.encoding,
                analysis,
              ),
            );
          }
        } catch (e) {
          if (!mounted || generation != _generation) return;
          if (e is FormatException && e.message == 'importLimit') rethrow;
          errors.add(
            '${file.name}: ${importErrorMessage(importL10n(context), e)}',
          );
        }
      }
      if (mounted && generation == _generation) {
        setState(() {
          _sheets = sheets;
          _fileErrors
            ..clear()
            ..addAll(errors);
        });
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        final l10n = importL10n(context);
        setState(
          () => _error = picked ? _readError(error) : l10n.importPickFailed,
        );
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  String _readError(Object error) {
    if (error is FormatException && error.message == 'importLimit') {
      return pickLocalized(
        Localizations.localeOf(context),
        'Import limit exceeded. Select fewer files or smaller sheets.',
        '超出导入上限，请减少文件数量或缩小表格。',
        '超出匯入上限，請減少檔案數量或縮小表格。',
      );
    }
    return importErrorMessage(importL10n(context), error);
  }

  Future<void> _redecode() async {
    _invalidate();
    final generation = ++_generation;
    setState(() => _busy = true);
    final copies = [..._sheets];
    try {
      final config = await ref.read(importConfigurationProvider.future);
      for (var i = 0; i < copies.length; i++) {
        final s = copies[i];
        if (!s.sheet.file.toLowerCase().endsWith('.csv')) continue;
        final read = await ref
            .read(scheduleImportServiceProvider)
            .readFile(
              s.bytes,
              s.sheet.file,
              encoding: _encoding,
              delimiter: _delimiter,
              onWorker: (w) => _worker = w,
            );
        if (!mounted || generation != _generation) return;
        final sheet = read.sheets.single;
        final worker = createCandidateWorker(sheet, config.templates);
        _worker = worker;
        final analysis = await worker.run();
        copies[i] = _SelectedSheet(sheet, s.bytes, read.encoding, analysis)
          ..selected = s.selected;
      }
      if (mounted && generation == _generation) {
        setState(() => _sheets = copies);
      }
    } catch (e) {
      if (mounted && generation == _generation) {
        setState(() => _error = _readError(e));
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  void _changeParsingOptions({String? encoding, String? delimiter}) {
    _encoding = encoding ?? _encoding;
    _delimiter = delimiter ?? _delimiter;
    if (_sheets.isNotEmpty) {
      unawaited(_redecode());
    } else {
      setState(() {});
    }
  }

  Future<void> _confirmContext(ImportConfiguration configuration) async {
    final chosen = await chooseImportContext(context, configuration, _context);
    if (chosen == null || !mounted) return;
    _invalidate();
    setState(() => _context = chosen);
  }

  Future<void> _parse() async {
    if (_busy || _importing) return;
    _invalidate();
    final generation = ++_generation;
    setState(() => _busy = true);
    try {
      final chosen = _sheets.where((s) => s.selected).toList();
      if (chosen.isEmpty) {
        setState(() => _error = importL10n(context).importNoSelection);
        return;
      }
      for (final s in chosen) {
        final template = s.template ?? s.analysis.recommended?.template;
        ScheduleParseResult parsed;
        if (template == null) {
          parsed = ScheduleParseResult(
            diagnostics: [
              ImportDiagnostic(
                code: s.candidates.isNotEmpty ? 'ambiguous' : 'templateInvalid',
                file: s.sheet.file,
                sheet: s.sheet.name,
                fatal: true,
              ),
            ],
          );
        } else {
          try {
            final worker = createSheetWorker(s.sheet, template, _context);
            _worker = worker;
            parsed = await worker.run();
          } catch (e) {
            if (!mounted || generation != _generation) return;
            parsed = ScheduleParseResult(
              diagnostics: [
                ImportDiagnostic(
                  code: e is FormatException ? e.message : '$e',
                  file: s.sheet.file,
                  sheet: s.sheet.name,
                  fatal: true,
                ),
              ],
            );
          }
        }
        if (!mounted || generation != _generation) return;
        setState(() => s.result = parsed);
      }
      final combined = ScheduleImportService.deduplicate(
        chosen.expand((s) => s.result!.sessions).toList(),
        locations: {for (final s in chosen) ...s.result!.locations},
      );
      if (mounted && generation == _generation) {
        setState(
          () => _result = ScheduleParseResult(
            sessions: combined.sessions,
            duplicates:
                combined.duplicates +
                chosen.fold(0, (n, s) => n + s.result!.duplicates),
            diagnostics: [
              ...chosen.expand((s) => s.result!.diagnostics),
              ...combined.diagnostics,
            ],
          ),
        );
      }
    } catch (e) {
      if (mounted && generation == _generation) {
        setState(() => _error = importErrorMessage(importL10n(context), e));
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _edit(_SelectedSheet s, ImportConfiguration config) async {
    _invalidate();
    final t =
        s.template ??
        s.analysis.recommended?.template ??
        s.candidates.firstOrNull ??
        builtinListTemplate;
    final result = await Navigator.push<ScheduleImportTemplate>(
      context,
      MaterialPageRoute(
        builder: (_) => ImportTemplateEditor(
          template: t,
          sheet: s.sheet,
          configuration: config,
          importContext: _context,
        ),
      ),
    );
    if (result == null || !mounted) return;
    try {
      await ref
          .read(importConfigurationProvider.notifier)
          .saveChange(
            (c) => c.copy(
              templates: [
                ...c.templates.where((t) => t.id != result.id),
                result,
              ],
            ),
          );
      if (!mounted) return;
      _invalidate();
      setState(() => s.template = result);
    } catch (e) {
      if (mounted) {
        setState(() => _error = importErrorMessage(importL10n(context), e));
      }
    }
  }

  Future<void> _confirm() async {
    final result = _result;
    if (_importing ||
        _busy ||
        result == null ||
        result.sessions.isEmpty ||
        result.hasFatal ||
        (result.diagnostics.isNotEmpty && !_skip)) {
      return;
    }
    final l = importL10n(context);
    setState(() => _importing = true);
    try {
      final repository = ref.read(scheduleRepositoryProvider);
      final overlapping = await repository.findOverlappingWeeks(
        result.sessions,
      );
      if (!mounted) return;
      var strategy = ImportMergeStrategy.mergeOverwrite;
      var deleteStatistics = false;
      if (overlapping.isNotEmpty) {
        final chosen = await showDialog<ImportMergeStrategy>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: PageModule(child: Text(l.importStrategyTitle)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PageModule(
                  child: Text(l.importStrategyMessage(overlapping.length)),
                ),
                StatisticsDeletionChoice(
                  onChanged: (v) => deleteStatistics = v,
                ),
                PageModule(
                  child: ListTile(
                    title: Text(l.importStrategyReplaceWeek),
                    subtitle: Text(l.importStrategyReplaceWeekDesc),
                    onTap: () =>
                        Navigator.pop(ctx, ImportMergeStrategy.replaceWeek),
                  ),
                ),
                PageModule(
                  child: ListTile(
                    title: Text(l.importStrategyMerge),
                    subtitle: Text(l.importStrategyMergeDesc),
                    onTap: () =>
                        Navigator.pop(ctx, ImportMergeStrategy.mergeOverwrite),
                  ),
                ),
              ],
            ),
            actions: [
              PageModule(
                child: TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(l.importCancel),
                ),
              ),
            ],
          ),
        );
        if (chosen == null || !mounted) return;
        strategy = chosen;
      }
      await repository.importParsedSessionsWithStrategy(
        result.sessions,
        strategy,
        deleteStatistics: deleteStatistics,
      );
      final failures = await ref
          .read(reminderSettingsProvider.notifier)
          .resyncReminders();
      refreshSchedule(ref);
      if (!mounted) return;
      setState(() {
        _result = null;
        _sheets = [];
        _skip = false;
      });
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          content: PageModule(
            child: Text(
              '${l.importSuccess(result.sessions.length)}${failures > 0 ? ' ${l.resyncPartialFailed(failures)}' : ''}',
            ),
          ),
          action: SnackBarAction(
            label: l.importViewGrid,
            onPressed: () =>
                navigateToAppTab(ref, AppTab.grid, context: context),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _error = l.importFailed(importErrorMessage(l, e)));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = importL10n(context);
    final theme = Theme.of(context);
    final sectionTitleStyle = theme.textTheme.titleSmall?.copyWith(
      color: theme.colorScheme.primary,
    );
    ref.listen(importConfigurationProvider, (previous, next) {
      if (previous?.valueOrNull == next.valueOrNull ||
          next.valueOrNull == null) {
        return;
      }
      unawaited(_reanalyzeTemplates(next.requireValue.templates));
    });
    final config = ref.watch(importConfigurationProvider);
    return Scaffold(
      appBar: BackgroundAppBar(
        child: AppBar(
          leading: widget.showBackButton ? const BackButton() : null,
          title: PageModule(child: Text(l.importTitle)),
        ),
      ),
      body: BackgroundRegion(
        region: BackgroundRegionId.content,
        child: config.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PageModule(child: Text(importErrorMessage(l, e))),
                PageModule(
                  child: TextButton(
                    onPressed: () =>
                        ref.invalidate(importConfigurationProvider),
                    child: Text(l.actionRetry),
                  ),
                ),
              ],
            ),
          ),
          data: (c) => _importing
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      PageModule(child: Text(l.importInProgress)),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    PageModule(
                      child: Text(
                        l.wemustOnlineSection,
                        style: sectionTitleStyle,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const WemustImportCard(),
                    const SizedBox(height: 16),
                    _LocalImportCard(
                      busy: _busy,
                      importContext: _context,
                      encoding: _encoding,
                      delimiter: _delimiter,
                      onPick: _pick,
                      onConfirmContext: () => _confirmContext(c),
                      onEncodingChanged: (value) =>
                          _changeParsingOptions(encoding: value),
                      onDelimiterChanged: (value) =>
                          _changeParsingOptions(delimiter: value),
                    ),
                    const SizedBox(height: 16),

                    if (_busy || _fileErrors.isNotEmpty)
                      _ImportStageCard(
                        children: [
                          if (_busy) ...[
                            const LinearProgressIndicator(),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: TextButton(
                                onPressed: _invalidate,
                                child: Text(l.importCancelTask),
                              ),
                            ),
                          ],
                          for (final error in _fileErrors)
                            Text(
                              error,
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                        ],
                      ),
                    if (_sheets.isNotEmpty) ...[
                      PageModule(child: Text(l.importSelectSheet)),
                      const SizedBox(height: 8),
                      for (final s in _sheets) _sheetCard(s, c),
                    ],
                    if (_sheets.isNotEmpty || _error != null)
                      _ImportStageCard(
                        children: [
                          if (_sheets.isNotEmpty)
                            FilledButton.icon(
                              onPressed: _busy ? null : _parse,
                              icon: const Icon(Icons.preview_outlined),
                              label: Text(
                                l.importPreview,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          if (_error case final error?)
                            Text(
                              error,
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          if (_result case final result?) ...[
                            const Divider(height: 1),
                            ImportResultCounts(result: result),
                            for (final d in result.diagnostics.where(
                              (d) => d.code == 'idConflict',
                            ))
                              Text(importDiagnosticText(l, d)),
                            if (result.diagnostics.isNotEmpty &&
                                !result.hasFatal)
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                value: _skip,
                                title: Text(l.importSkipErrors),
                                subtitle: Text(l.importSkipDescription),
                                onChanged: (v) =>
                                    setState(() => _skip = v ?? false),
                              ),
                            FilledButton.icon(
                              onPressed:
                                  _busy ||
                                      result.hasFatal ||
                                      result.sessions.isEmpty ||
                                      (result.diagnostics.isNotEmpty && !_skip)
                                  ? null
                                  : _confirm,
                              icon: const Icon(Icons.save_alt),
                              label: Text(
                                l.importConfirm,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ],
                        ],
                      ),
                    const SizedBox(height: 24),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _sheetCard(_SelectedSheet s, ImportConfiguration config) {
    final l = importL10n(context);
    final subtitleLines = [
      if (s.sheet.file.isNotEmpty && s.sheet.name != s.sheet.file) s.sheet.name,
      if (s.encoding.isNotEmpty) s.encoding,
    ].where((line) => line.isNotEmpty);
    final options = <String, ScheduleImportTemplate>{
      for (final t in [
        ...builtinImportTemplates,
        ...s.candidates,
        ...config.templates,
      ])
        t.id: t,
    };
    if (s.template != null) options[s.template!.id] = s.template!;
    return PageModule(
      child: Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: s.selected,
                title: Text(s.sheet.file.isEmpty ? s.sheet.name : s.sheet.file),
                subtitle: subtitleLines.isEmpty
                    ? null
                    : Text(subtitleLines.join('\n')),
                onChanged: _busy
                    ? null
                    : (v) {
                        _invalidate();
                        setState(() => s.selected = v ?? false);
                      },
              ),
              DropdownButtonFormField<String>(
                key: ValueKey(
                  '${s.sheet.file}-${s.sheet.name}-${s.template?.id}',
                ),
                initialValue: s.template?.id ?? '',
                isExpanded: true,
                decoration: InputDecoration(labelText: l.importTemplates),
                items: [
                  DropdownMenuItem(value: '', child: Text(l.importAuto)),
                  ...options.values.map(
                    (t) => DropdownMenuItem(
                      value: t.id,
                      child: Text(
                        '${templateLabel(l, t)}${t.builtIn && t.layout == ImportLayout.list ? ' (${t.headerRow + 1})' : ''}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
                onChanged: _busy
                    ? null
                    : (id) {
                        _invalidate();
                        setState(() {
                          s.template = options[id];
                          if (s.template != null) s.selected = true;
                        });
                      },
              ),
              if (s.analysis.recommended == null && s.template == null)
                Text(
                  importErrorMessage(
                    l,
                    s.candidates.isNotEmpty ? 'ambiguous' : 'templateInvalid',
                  ),
                ),
              if (s.template == null && s.analysis.candidates.isNotEmpty)
                for (final candidate in s.analysis.candidates.take(3))
                  _CandidateSummary(candidate: candidate),
              TextButton.icon(
                onPressed: _busy ? null : () => _edit(s, config),
                icon: const Icon(Icons.edit_outlined),
                label: Text(l.importFieldsStep),
              ),
              ImportRawTable(sheet: s.sheet),
              if (s.result != null) ...[
                Text(
                  '${l.importTemplates}: ${templateLabel(l, s.template ?? s.analysis.recommended?.template ?? s.candidates.firstOrNull ?? builtinListTemplate)}',
                ),
                ImportResultView(result: s.result!),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CandidateSummary extends StatelessWidget {
  const _CandidateSummary({required this.candidate});

  final RecognitionCandidate candidate;

  @override
  Widget build(BuildContext context) {
    final l = importL10n(context);
    final locale = Localizations.localeOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                templateLabel(l, candidate.template),
                style: theme.textTheme.bodySmall,
              ),
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: BackgroundPageScope.surface(
                    context,
                    colors.secondaryContainer,
                  ),
                  shape: const StadiumBorder(),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  child: Text(
                    '${(candidate.confidence * 100).round()}%',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (candidate.evidence.isNotEmpty)
            Text(
              candidate.evidence
                  .map((e) => recognitionEvidenceLabel(l, e))
                  .join(localeListSeparator(locale)),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}
