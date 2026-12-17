import 'package:flutter/material.dart';

/// Track the pointer continuously, but keep labels, keyboard adjustments and
/// persisted settings on the same steps. A null preview restores the saved value.
class SettingsSlider extends StatefulWidget {
  const SettingsSlider({
    super.key,
    required this.sliderKey,
    required this.value,
    required this.min,
    required this.max,
    this.step = 1,
    this.suffix = '%',
    required this.onPreview,
    required this.onCommit,
  }) : assert(step > 0 && max > min && (max - min) % step == 0);

  final Key sliderKey;
  final int value, min, max, step;
  final String suffix;
  final ValueChanged<int?> onPreview;
  final ValueChanged<int>? onCommit;

  @override
  State<SettingsSlider> createState() => _SettingsSliderState();
}

class _SettingsSliderState extends State<SettingsSlider> {
  double? _drag;

  int _snap(double value) =>
      widget.min + ((value - widget.min) / widget.step).round() * widget.step;

  String _format(double value) => '${_snap(value)}${widget.suffix}';

  void _move(double value) {
    final previous = _drag;
    setState(() => _drag = value);
    if (previous == null || _snap(previous) != _snap(value)) {
      widget.onPreview(_snap(value));
    }
  }

  void _finish(double value) {
    final next = _snap(value);
    setState(() => _drag = null);
    widget.onPreview(null);
    if (next != widget.value) widget.onCommit?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onCommit != null;
    final value = _drag ?? widget.value.toDouble();
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        showValueIndicator: ShowValueIndicator.onDrag,
        tickMarkShape: SliderTickMarkShape.noTickMark,
      ),
      child: Slider(
        key: widget.sliderKey,
        min: widget.min.toDouble(),
        max: widget.max.toDouble(),
        // Discrete sliders animate towards each tick, lagging behind a drag.
        divisions: _drag == null
            ? (widget.max - widget.min) ~/ widget.step
            : null,
        value: value,
        label: _format(value),
        semanticFormatterCallback: _format,
        onChangeStart: enabled ? _move : null,
        onChanged: enabled ? _move : null,
        onChangeEnd: enabled ? _finish : null,
      ),
    );
  }
}
