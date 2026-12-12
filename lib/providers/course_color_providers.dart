import 'dart:async';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/theme/app_theme.dart' show PaletteColor;
import 'package:orbit/models/course_icon_catalog.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/reminder_providers.dart'
    show multicolorSettingsProvider, settingsServiceProvider;
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/services/course_color_utils.dart';

final courseColorOverridesProvider =
    NotifierProvider<CourseColorOverridesNotifier, Map<String, Color>>(
      CourseColorOverridesNotifier.new,
    );

final courseIconOverridesProvider =
    NotifierProvider<CourseIconOverridesNotifier, Map<String, String>>(
      CourseIconOverridesNotifier.new,
    );

class CourseColorOverridesNotifier extends Notifier<Map<String, Color>> {
  int _loadGeneration = 0;
  Future<void> _saves = Future.value();
  Future<void> _loading = Future.value();

  @override
  Map<String, Color> build() {
    final generation = ++_loadGeneration;
    ref.onDispose(() => _loadGeneration++);
    _loading = _load(generation);
    return const {};
  }

  Future<void> _load(int generation) async {
    final saved = await ref
        .read(settingsServiceProvider)
        .loadCourseColorOverrides();
    if (generation == _loadGeneration) state = Map.unmodifiable(saved);
  }

  Future<void> setColor(String key, Color color) => _edit(key, color);

  Future<void> clearColor(String key) => _edit(key, null);

  Future<void> _edit(String key, Color? color, {Map<String, String>? icons}) {
    final service = ref.read(settingsServiceProvider);
    final generation = _loadGeneration;
    return _saves = _saves.catchError((Object _) {}).then((_) async {
      await _loading;
      if (generation != _loadGeneration) {
        throw StateError('Course appearance was reloaded');
      }
      if (icons == null && state[key] == color) return;
      final updated = Map<String, Color>.of(state);
      if (color == null) {
        updated.remove(key);
      } else {
        updated[key] = color;
      }
      if (icons == null) {
        await service.saveCourseColorOverrides(updated);
      } else {
        await service.saveCourseAppearanceOverrides(
          colors: updated,
          icons: icons,
        );
      }
      if (generation == _loadGeneration) state = Map.unmodifiable(updated);
    });
  }
}

class CourseIconOverridesNotifier extends Notifier<Map<String, String>> {
  int _loadGeneration = 0;
  Future<void> _saves = Future.value();
  Future<void> _loading = Future.value();

  @override
  Map<String, String> build() {
    final generation = ++_loadGeneration;
    ref.onDispose(() => _loadGeneration++);
    _loading = _load(generation);
    return const {};
  }

  Future<void> _load(int generation) async {
    final saved = await ref
        .read(settingsServiceProvider)
        .loadCourseIconOverrides();
    if (generation == _loadGeneration) state = Map.unmodifiable(saved);
  }

  Future<void> ensureLoaded() async {
    final colors = ref.read(courseColorOverridesProvider.notifier);
    await Future.wait([_loading, colors._loading]);
  }

  Future<void> setIcon(String courseKey, String iconId) =>
      setAppearance(courseKey, iconId: iconId);

  Future<void> clearIcon(String courseKey) =>
      setAppearance(courseKey, resetIcon: true);

  Future<void> setAppearance(
    String courseKey, {
    Color? color,
    String? iconId,
    bool resetColor = false,
    bool resetIcon = false,
  }) async {
    final key = courseKey.trim();
    if (key.isEmpty) throw ArgumentError.value(courseKey, 'courseKey');
    if (!resetIcon && iconId != null && !isValidCourseIconId(iconId)) {
      throw ArgumentError.value(iconId, 'iconId');
    }
    final changeColor = resetColor || color != null;
    final changeIcon = resetIcon || iconId != null;
    if (!changeColor && !changeIcon) return;
    final colors = changeColor
        ? ref.read(courseColorOverridesProvider.notifier)
        : null;
    final service = ref.read(settingsServiceProvider);
    final nextColor = resetColor ? null : color;
    final nextIcon = resetIcon ? null : iconId;
    final generation = _loadGeneration;
    return _saves = _saves.catchError((Object _) {}).then((_) async {
      await _loading;
      if (generation != _loadGeneration) {
        throw StateError('Course appearance was reloaded');
      }
      if (!changeIcon || state[key] == nextIcon) {
        await colors?._edit(key, nextColor);
        return;
      }
      final updated = Map<String, String>.of(state);
      if (nextIcon == null) {
        updated.remove(key);
      } else {
        updated[key] = nextIcon;
      }
      if (colors == null) {
        await service.saveCourseIconOverrides(updated);
      } else {
        await colors._edit(key, nextColor, icons: updated);
      }
      if (generation == _loadGeneration) state = Map.unmodifiable(updated);
    });
  }
}

// Retain first-occurrence order and the last legacy preference for each key.
Map<String, int> _preferences(List<CourseSession> sessions) => {
  for (final s in sessions)
    automaticCourseColorKey(s): legacyAutomaticColorId(s),
};

// Recoloring a palette does not change course keys or legacy preferences.
final _coursePreferencesProvider = Provider((ref) {
  final sessions = ref.watch(sessionsProvider.select((s) => s.valueOrNull));
  return _preferences(sessions ?? const []);
});

// The renderer and the persistence listener share one allocation.
class _CourseColors {
  _CourseColors(this._preferred, this.palette, this.retiredIds);

  final Map<String, int> _preferred;
  final List<PaletteColor> palette;
  final Set<int> retiredIds;
  Map<String, int>? _saved, _resolved;

  Map<String, int> resolve(Map<String, int> saved) {
    if (identical(saved, _saved) || identical(saved, _resolved)) {
      return _resolved!;
    }
    final ids = allocateCourseColorIds(
      saved,
      _preferred.keys,
      palette: palette,
      retiredIds: retiredIds,
      preferred: _preferred,
    );
    _saved = saved;
    return _resolved = mapEquals(ids, saved) ? saved : ids;
  }
}

final _courseColorsProvider = Provider<_CourseColors>((ref) {
  final preferred = ref.watch(_coursePreferencesProvider);
  final (palette, retired) = ref.watch(
    multicolorSettingsProvider.select(
      (s) => s.enabled
          ? (s.palette, s.retiredIds)
          : (const <PaletteColor>[], const <int>{}),
    ),
  );
  return _CourseColors(preferred, palette, retired);
});

final automaticCourseColorIdsProvider =
    NotifierProvider<AutomaticCourseColorIdsNotifier, Map<String, int>>(
      AutomaticCourseColorIdsNotifier.new,
    );

class AutomaticCourseColorIdsNotifier extends Notifier<Map<String, int>> {
  bool _ready = false;
  int _generation = 0;
  late Future<void> _loading;
  Future<void> _saves = Future.value();
  @override
  Map<String, int> build() {
    _ready = false;
    final generation = ++_generation;
    ref.onDispose(() => _generation++);
    ref.listen(_courseColorsProvider, (_, next) {
      if (_ready) _sync();
    });
    _loading = _load(generation);
    unawaited(_loading);
    return const {};
  }

  Future<void> _load(int generation) async {
    final saved = await ref
        .read(settingsServiceProvider)
        .loadAutomaticCourseColorIds();
    if (generation != _generation) return;
    state = saved;
    _ready = true;
    _sync();
  }

  Future<void> ensureSaved(List<CourseSession> sessions) async {
    await _loading;
    _sync(sessions);
    await _saves;
  }

  void _sync([List<CourseSession>? current]) {
    final plan = ref.read(_courseColorsProvider);
    final colors =
        current == null ||
            identical(current, ref.read(sessionsProvider).valueOrNull)
        ? plan
        : _CourseColors(_preferences(current), plan.palette, plan.retiredIds);
    final updated = colors.resolve(state);
    if (identical(updated, state)) return;
    state = updated;
    final service = ref.read(settingsServiceProvider);
    _saves = _saves
        .catchError((Object e) {
          debugPrint('Course colors: $e');
        })
        .then((_) => service.saveAutomaticCourseColorIds(updated));
  }
}

final resolvedAutomaticCourseColorIdsProvider = Provider<Map<String, int>>((
  ref,
) {
  final saved = ref.watch(automaticCourseColorIdsProvider);
  return ref.watch(_courseColorsProvider).resolve(saved);
});
