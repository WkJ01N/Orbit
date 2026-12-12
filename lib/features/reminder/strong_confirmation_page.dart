part of 'strong_confirmation.dart';

/// The task list is authoritative for mixed sessions. Older sessions stored a
/// flat progress counter and either a single number permutation or questions.
class _Question {
  _Question(this.data, this.index, this.total, this.step, this.values);

  final Map data;
  final int index, total, step;
  final List<int> values;
  bool get sequence => data['type'] == 'sequence';
  bool get manual => !sequence && values.isEmpty;
  Key get key => ValueKey((index, jsonEncode(data)));
  double get progress =>
      (index + (sequence ? step / values.length : 0)) / total;

  static int _index(Object? value) => switch (value) {
    null => 0,
    num n when n.isFinite && n == n.toInt() => n.toInt(),
    _ => -1,
  };

  static _Question? read(Map state) {
    final tasks = state['tasks'];
    final settings = state['settings'];
    final progress = _index(state['progress']);
    if (progress < 0) return null;
    late final int index, total, step;
    final Map data;
    if (tasks is List && tasks.isNotEmpty) {
      index = _index(state['taskIndex']);
      total = tasks.length;
      if (index < 0 || index >= total || tasks[index] is! Map) return null;
      data = tasks[index] as Map;
      step = _index(state['taskProgress']);
    } else if (settings is Map && settings['dismissTask'] == 'sequence') {
      final numbers = state['numbers'];
      final order = numbers is List && numbers.isNotEmpty
          ? numbers
          : const [1, 2, 3, 4, 5, 6];
      final rounds = settings['sequenceRounds'];
      total = rounds is num ? rounds.toInt().clamp(1, 10) : 2;
      index = progress ~/ order.length;
      step = progress % order.length;
      if (index >= total) return null;
      data = {'type': 'sequence', 'numbers': order};
    } else {
      final questions = state['questions'];
      index = progress;
      if (questions is! List ||
          index >= questions.length ||
          questions[index] is! Map) {
        return null;
      }
      total = questions.length;
      data = questions[index] as Map;
      step = 0;
    }
    final sequence = data['type'] == 'sequence';
    final raw = data[sequence ? 'numbers' : 'choices'] ?? const [];
    if (raw is! List || raw.any((v) => v == null || _index(v) < 0)) {
      return null;
    }
    final values = raw.cast<num>().map((v) => v.toInt()).toList();
    if (sequence) {
      if (values.length < 4 ||
          values.length > 25 ||
          step < 0 ||
          step >= values.length ||
          values.toSet().length != values.length ||
          values.any((v) => v < 1 || v > values.length)) {
        return null;
      }
    } else if (data['a'] is! num ||
        data['b'] is! num ||
        values.toSet().length != values.length) {
      return null;
    }
    return _Question(data, index, total, step, values);
  }

  String get expression {
    final operation = switch (data['operator']) {
      'multiply' => '×',
      'subtract' => '−',
      'add' => '+',
      _ => data['subtract'] == true ? '−' : '+',
    };
    return "${data['a']} $operation ${data['b']} = ?";
  }
}

class StrongConfirmationPage extends ConsumerWidget {
  const StrongConfirmationPage({super.key, this.now = DateTime.now});

  final DateTime Function() now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(strongSessionProvider) ?? const <String, dynamic>{};
    // Reset input, transitions and any in-progress emergency gesture together.
    return _Challenge(key: ValueKey(state['id']), state: state, now: now);
  }
}

class _Challenge extends ConsumerStatefulWidget {
  const _Challenge({super.key, required this.state, required this.now});

  final Map<String, dynamic> state;
  final DateTime Function() now;

  @override
  ConsumerState<_Challenge> createState() => _ChallengeState();
}

class _ChallengeState extends ConsumerState<_Challenge> {
  bool _busy = false;
  Timer? _tick;
  int get _now => widget.now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    _scheduleTick();
  }

  @override
  void didUpdateWidget(_Challenge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (StrongSessionService.deadline(oldWidget.state) !=
            StrongSessionService.deadline(widget.state) ||
        oldWidget.state['expiresAt'] != widget.state['expiresAt']) {
      _scheduleTick();
    }
  }

  void _scheduleTick() {
    _tick?.cancel();
    final now = _now;
    if (!StrongSessionService.active(widget.state, now: now)) return;
    final deadline = StrongSessionService.deadline(widget.state);
    final expiry = (widget.state['expiresAt'] as num).toInt();
    // Wake up at the next displayed second, independently of channel latency.
    final delay = deadline != null && deadline > now
        ? (deadline - now - 1) % 1000 + 1
        : expiry - now;
    _tick = Timer(Duration(milliseconds: delay), () {
      setState(() {});
      _scheduleTick();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _action(String action, [int? answer]) async {
    if (_busy || !mounted) return;
    final latest = ref.read(strongSessionProvider);
    final now = _now;
    if (latest == null ||
        latest['id'] != widget.state['id'] ||
        !StrongSessionService.active(latest, now: now)) {
      return;
    }
    if (answer != null &&
        (latest['phase'] != 'task' ||
            (StrongSessionService.deadline(latest) ?? 0) <= now ||
            latest['progress'] != widget.state['progress'] ||
            latest['taskIndex'] != widget.state['taskIndex'] ||
            latest['taskProgress'] != widget.state['taskProgress'])) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(_requestsProvider).change(action, {
        'sessionId': latest['id'],
        'answer': ?answer,
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showAppSnackBar(SnackBar(content: Text(WakeText.of(context).failed)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = WakeText.of(context);
    final s = widget.state;
    final now = _now;
    final done = !StrongSessionService.active(s, now: now);
    final canLeave = done || ref.watch(strongConfirmationWindowsProvider);
    final deadline = StrongSessionService.deadline(s);
    final timed = s['phase'] == 'ready' || s['phase'] == 'task';
    final retry =
        s['phase'] == 'timeout' ||
        (timed && (deadline == null || deadline <= now));
    final seconds = deadline == null
        ? 0
        : ((deadline - now) / 1000).ceil().clamp(0, 120);
    final task = !done && !retry && s['phase'] == 'task';
    final records = _records(s).toList();
    return PopScope(
      canPop: canLeave,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: canLeave,
          title: Text(t.strong),
        ),
        body: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: OrbitPageBody(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (records.isNotEmpty) _record(context, records.first),
                      _panel(
                        done: done,
                        task: task,
                        retry: retry,
                        seconds: seconds,
                      ),
                      if (!done)
                        EmergencyHoldButton(
                          enabled: !_busy,
                          onComplete: () => _action('strongEmergency'),
                        ),
                      if (!done && !task && !retry)
                        Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Text(t.timing),
                        ),
                      for (final extra in records.skip(1))
                        _record(context, extra),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _panel({
    required bool done,
    required bool task,
    required bool retry,
    required int seconds,
  }) {
    final s = widget.state;
    final t = WakeText.of(context);
    final theme = Theme.of(context);
    final question = task ? _Question.read(s) : null;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (done) ...[
              Text(
                s['phase'] == 'completed' ? t.completed : t.unconfirmed,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge,
              ),
              TextButton(
                onPressed: () => Navigator.maybePop(context),
                child: Text(MaterialLocalizations.of(context).closeButtonLabel),
              ),
            ] else if (task && question != null) ...[
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    t.round(question.index + 1, question.total),
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    t.seconds(seconds),
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: seconds <= 5
                          ? theme.colorScheme.error
                          : theme.colorScheme.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                key: const Key('strong-round-progress'),
                borderRadius: BorderRadius.circular(4),
                value: question.progress,
              ),
              const SizedBox(height: 12),
              AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                // Never keep a previous question's buttons live or visible.
                layoutBuilder: (current, _) =>
                    current ?? const SizedBox.shrink(),
                child: _AnswerPanel(
                  key: question.key,
                  question: question,
                  wrong: s['wrong'] == true,
                  busy: _busy,
                  submit: (value) => _action('strongAnswer', value),
                ),
              ),
            ] else if (task)
              Text(t.failed, style: TextStyle(color: theme.colorScheme.error))
            else ...[
              if (retry || s['phase'] == 'ready') ...[
                Text(
                  retry ? t.timeout : t.preparing(seconds),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 14),
              ],
              FilledButton(
                onPressed: _busy ? null : () => _action('strongBegin'),
                child: Text(retry ? t.retry : t.ready),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _record(BuildContext context, Map record) {
    final description = _recordDescription(context, record);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _recordName(record),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (description.trim().isNotEmpty)
            Text(description, maxLines: 5, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

class _AnswerPanel extends StatefulWidget {
  const _AnswerPanel({
    super.key,
    required this.question,
    required this.busy,
    required this.wrong,
    required this.submit,
  });

  final _Question question;
  final bool busy, wrong;
  final Future<void> Function(int) submit;

  @override
  State<_AnswerPanel> createState() => _AnswerPanelState();
}

class _AnswerPanelState extends State<_AnswerPanel> {
  String _input = '';
  // Both generators cap manual arithmetic at 99 × 99. Choice distractors
  // can be larger and are submitted directly, without using this keypad.
  static const _maxDigits = 4;

  void _key(String key) {
    if (widget.busy) return;
    if (key == '✓') {
      if (_input.isEmpty) return;
      final answer = int.parse(_input);
      setState(() => _input = '');
      unawaited(widget.submit(answer));
    } else if (key == '⌫') {
      if (_input.isNotEmpty) {
        setState(() => _input = _input.substring(0, _input.length - 1));
      }
    } else if (_input.length < _maxDigits) {
      setState(() => _input = _input == '0' ? key : _input + key);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (!widget.question.manual ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed ||
        ModalRoute.isCurrentOf(context) != true) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final digit = key.keyId - LogicalKeyboardKey.digit0.keyId;
    final pad = key.keyId - LogicalKeyboardKey.numpad0.keyId;
    final value = switch (key) {
      LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter => '✓',
      LogicalKeyboardKey.backspace => '⌫',
      _ when digit >= 0 && digit <= 9 => '$digit',
      _ when pad >= 0 && pad <= 9 => '$pad',
      _ => null,
    };
    if (value == null) return KeyEventResult.ignored;
    if (event is KeyDownEvent || (event is KeyRepeatEvent && value == '⌫')) {
      _key(value);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = WakeText.of(context);
    final theme = Theme.of(context);
    final q = widget.question;
    final wrong = widget.wrong && _input.isEmpty;
    final error = theme.colorScheme.error;
    return Focus(
      autofocus: q.manual,
      canRequestFocus: q.manual,
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (q.sequence)
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text(t.sequenceHint(q.values.length)),
                Text(
                  t.step(q.step + 1, q.values.length),
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ],
            )
          else
            Text(
              q.expression,
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineMedium,
            ),
          const SizedBox(height: 12),
          if (q.manual) ...[
            Text(
              _input.isEmpty ? '—' : _input,
              key: const Key('strong-input'),
              semanticsLabel: _input.isEmpty ? t.manualInput : _input,
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineLarge?.copyWith(
                color: wrong ? error : null,
              ),
            ),
            const SizedBox(height: 10),
            _grid(
              columns: 3,
              children: [
                for (final key in const [
                  '1',
                  '2',
                  '3',
                  '4',
                  '5',
                  '6',
                  '7',
                  '8',
                  '9',
                  '⌫',
                  '0',
                  '✓',
                ])
                  _button(
                    key,
                    'strong-key',
                    disabled: _input.isEmpty && (key == '⌫' || key == '✓'),
                    onPressed: () => _key(key),
                  ),
              ],
            ),
          ] else
            _grid(
              columns: !q.sequence
                  ? 3
                  : switch (q.values.length) {
                      <= 4 => 2,
                      <= 9 => 3,
                      <= 16 => 4,
                      _ => 5,
                    },
              children: [
                for (final value in q.values)
                  _button(
                    '$value',
                    q.sequence ? 'strong-number' : 'strong-choice',
                    completed: q.sequence && value <= q.step,
                    onPressed: () => widget.submit(value),
                  ),
              ],
            ),
          if (wrong)
            Semantics(
              liveRegion: true,
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.4, end: 1),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 170),
                builder: (_, opacity, child) =>
                    Opacity(opacity: opacity, child: child),
                child: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    t.wrong,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(color: error),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _button(
    String text,
    String prefix, {
    required VoidCallback onPressed,
    bool completed = false,
    bool disabled = false,
  }) {
    final t = WakeText.of(context);
    final colors = Theme.of(context).colorScheme;
    return FilledButton.tonal(
      key: ValueKey('$prefix-$text'),
      style:
          AppTheme.tonalButtonStyle(
            context,
            padding: const EdgeInsets.all(4),
          ).copyWith(
            backgroundColor: completed
                ? WidgetStatePropertyAll(colors.surfaceContainerHighest)
                : null,
            foregroundColor: completed
                ? WidgetStatePropertyAll(colors.onSurfaceVariant)
                : null,
          ),
      onPressed: widget.busy || disabled || completed ? null : onPressed,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: completed
            ? Icon(Icons.check, size: 22, semanticLabel: t.numberDone(text))
            : Text(
                text,
                semanticsLabel: switch (text) {
                  '✓' => t.submit,
                  '⌫' => MaterialLocalizations.of(context).deleteButtonTooltip,
                  _ => null,
                },
                style: const TextStyle(fontSize: 22),
              ),
      ),
    );
  }

  Widget _grid({required int columns, required List<Widget> children}) =>
      LayoutBuilder(
        builder: (context, constraints) {
          const gap = 6.0;
          final count = ((constraints.maxWidth + gap) / (48 + gap))
              .floor()
              .clamp(1, columns);
          final width = (constraints.maxWidth - (count - 1) * gap) / count;
          final compact = children.length >= 16;
          return Wrap(
            alignment: WrapAlignment.center,
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final child in children)
                SizedBox(width: width, height: compact ? 48 : 56, child: child),
            ],
          );
        },
      );
}
