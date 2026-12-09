import 'dart:async';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
    ref.listen(sessionsProvider, (_, next) {
      if (_ready) _sync();
    });
    ref.listen(multicolorSettingsProvider, (_, next) {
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
    final sessions = current ?? ref.read(sessionsProvider).value ?? [];
    final keys = sessions.map(automaticCourseColorKey);
    final multi = ref.read(multicolorSettingsProvider);
    final updated = allocateCourseColorIds(
      state,
      keys,
      palette: multi.enabled ? multi.palette : const [],
      retiredIds: multi.enabled ? multi.retiredIds : const {},
      preferred: {
        for (final s in sessions)
          automaticCourseColorKey(s): legacyAutomaticColorId(s),
      },
    );
    if (mapEquals(updated, state)) return;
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
  final sessions = ref.watch(sessionsProvider).value ?? [];
  final keys = sessions.map(automaticCourseColorKey);
  final multi = ref.watch(multicolorSettingsProvider);
  return allocateCourseColorIds(
    saved,
    keys,
    palette: multi.enabled ? multi.palette : const [],
    retiredIds: multi.enabled ? multi.retiredIds : const {},
    preferred: {
      for (final s in sessions)
        automaticCourseColorKey(s): legacyAutomaticColorId(s),
    },
  );
});
