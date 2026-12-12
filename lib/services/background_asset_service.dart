import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/services/component_service.dart';

class BackgroundMediaLimits {
  const BackgroundMediaLimits({
    this.maxImageBytes = 32 * 1024 * 1024,
    this.maxVideoBytes = 1024 * 1024 * 1024,
    this.maxImagePixels = 24 * 1024 * 1024,
    this.maxFrames = 300,
    this.maxAnimatedPixels = 120 * 1024 * 1024,
    this.previewMaxSide = 1536,
  }) : assert(previewMaxSide > 0);

  final int maxImageBytes, maxVideoBytes, maxImagePixels;
  final int maxFrames, maxAnimatedPixels, previewMaxSide;
}

class BackgroundMediaLimitExceeded extends FormatException {
  const BackgroundMediaLimitExceeded()
    : super('Background exceeds media limits');
}

typedef _BackgroundImage = ({
  int width,
  int height,
  bool animated,
  Uint8List? poster,
});

class BackgroundAssetService {
  BackgroundAssetService({
    this._directory,
    ComponentService? components,
    this.limits = const BackgroundMediaLimits(),
  }) : components = components ?? ComponentService.shared;
  final ComponentService components;
  final Directory? _directory;
  final BackgroundMediaLimits limits;
  final _editors = <BackgroundEditSession>{};
  final _pendingSaves = <Set<String>>{};
  final _deferred = <String, BackgroundAsset>{};
  Future<void> _tail = Future.value();

  // A hash must not be collected between importing a file and registering its
  // draft, or between writing preferences and checking their saved references.
  Future<T> serialized<T>(
    Future<T> Function() action, {
    BackgroundSettings? pendingSave,
  }) {
    // A second quick setting change can still refer to a file being cleared
    // by the first. Protect it as soon as the save is enqueued.
    final ids = pendingSave == null ? null : _references(pendingSave);
    if (ids != null) _pendingSaves.add(ids);
    final result = _tail.then((_) async {
      try {
        return await action();
      } finally {
        if (ids != null) _pendingSaves.remove(ids);
      }
    });
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  BackgroundEditSession beginEditing(
    BackgroundSettings initial,
    Future<BackgroundSettings> Function() loadSaved,
  ) {
    final session = BackgroundEditSession._(this, initial, loadSaved);
    _editors.add(session);
    return session;
  }

  static const extensions = [
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'mp4',
    'm4v',
    'mov',
    'webm',
  ];
  static const videoExtensions = ['mp4', 'm4v', 'mov', 'webm'];
  Future<Directory> _root() async =>
      _directory ??
      Directory(
        p.join((await getApplicationSupportDirectory()).path, 'backgrounds'),
      );

  Future<Directory> directory() async {
    final dir = await _root();
    await dir.create(recursive: true);
    return dir;
  }

  File _original(Directory dir, BackgroundAsset asset) =>
      File(p.join(dir.path, '${asset.id}.${asset.extension}'));
  File _poster(Directory dir, BackgroundAsset asset) =>
      File(p.join(dir.path, '${asset.id}.poster.png'));
  Future<File> file(BackgroundAsset asset) async =>
      _original(await directory(), asset);
  Future<File> poster(BackgroundAsset asset) async =>
      _poster(await directory(), asset);

  Future<void> _copyBounded(File source, File temporary, int limit) async {
    if (await source.length() > limit) {
      throw const BackgroundMediaLimitExceeded();
    }
    final output = await temporary.open(mode: FileMode.write);
    var copied = 0;
    try {
      await for (final bytes in source.openRead()) {
        copied += bytes.length;
        if (copied > limit) throw const BackgroundMediaLimitExceeded();
        await output.writeFrom(bytes);
      }
    } finally {
      await output.close();
    }
  }

  Future<void> validateImage(File file) async {
    await _readImage(file, preview: false);
  }

  Future<_BackgroundImage> _readImage(
    File file, {
    required bool preview,
  }) async {
    if (await file.length() > limits.maxImageBytes) {
      throw const BackgroundMediaLimitExceeded();
    }
    return _decodeImage(
      await ui.ImmutableBuffer.fromFilePath(file.path),
      preview: preview,
    );
  }

  Future<_BackgroundImage> _decodeImage(
    ui.ImmutableBuffer buffer, {
    required bool preview,
  }) async {
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      if (buffer.length > limits.maxImageBytes) {
        throw const BackgroundMediaLimitExceeded();
      }
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = descriptor.width;
      final height = descriptor.height;
      if (width <= 0 || height <= 0) {
        throw const FormatException('Invalid image dimensions');
      }
      if (width > limits.maxImagePixels ~/ height) {
        throw const BackgroundMediaLimitExceeded();
      }
      final scale = math.min(
        1.0,
        limits.previewMaxSide / math.max(width, height),
      );
      final targetWidth = math.max(1, (width * scale).round());
      final targetHeight = math.max(1, (height * scale).round());
      codec = await descriptor.instantiateCodec(
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      final frames = codec.frameCount;
      if (frames < 1 ||
          frames > limits.maxFrames ||
          (frames > 1 &&
              frames > limits.maxAnimatedPixels ~/ (width * height))) {
        throw const BackgroundMediaLimitExceeded();
      }
      Uint8List? poster;
      if (preview) {
        image = (await codec.getNextFrame()).image;
        // Some animated codecs return an intrinsic-size frame despite the target.
        if (image.width > targetWidth || image.height > targetHeight) {
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawImageRect(
            image,
            ui.Rect.fromLTWH(
              0,
              0,
              image.width.toDouble(),
              image.height.toDouble(),
            ),
            ui.Rect.fromLTWH(
              0,
              0,
              targetWidth.toDouble(),
              targetHeight.toDouble(),
            ),
            ui.Paint()..filterQuality = ui.FilterQuality.medium,
          );
          final picture = recorder.endRecording();
          try {
            final resized = await picture.toImage(targetWidth, targetHeight);
            image.dispose();
            image = resized;
          } finally {
            picture.dispose();
          }
        }
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw const FormatException('Image preview failed');
        poster = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
      }
      return (
        width: width,
        height: height,
        animated: frames > 1,
        poster: poster,
      );
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  Future<BackgroundAsset> importFile(File source, {String? name}) async {
    final extension = p
        .extension(name ?? source.path)
        .replaceFirst('.', '')
        .toLowerCase();
    if (!extensions.contains(extension)) {
      throw const FormatException('Unsupported background format');
    }
    final staging = await (await directory()).createTemp('.import-');
    final temporary = File(p.join(staging.path, 'source.$extension'));
    final video = videoExtensions.contains(extension);
    try {
      await _copyBounded(
        source,
        temporary,
        video ? limits.maxVideoBytes : limits.maxImageBytes,
      );
      final id = (await sha256.bind(temporary.openRead()).first).toString();
      int width, height;
      int? duration;
      var kind = BackgroundMediaKind.image;
      List<int>? preview;
      if (video) {
        MediaKit.ensureInitialized(libmpv: await components.ensureVideo());
        final player = Player(
          configuration: const PlayerConfiguration(
            muted: true,
            protocolWhitelist: ['file'],
          ),
        );
        try {
          VideoController(player);
          await player.setVolume(0);
          await player.setAudioTrack(AudioTrack.no());
          await player.setSubtitleTrack(SubtitleTrack.no());
          await player
              .open(Media(temporary.path), play: false)
              .timeout(const Duration(seconds: 15));
          await player.setAudioTrack(AudioTrack.no());
          await player.play();
          width =
              player.state.width ??
              await player.stream.width
                  .where((v) => v != null && v > 0)
                  .first
                  .timeout(const Duration(seconds: 15)) ??
              0;
          height =
              player.state.height ??
              await player.stream.height
                  .where((v) => v != null && v > 0)
                  .first
                  .timeout(const Duration(seconds: 15)) ??
              0;
          duration = player.state.duration.inMilliseconds;
          if (width <= 0 || height <= 0) {
            throw const FormatException('Could not decode video');
          }
          kind = BackgroundMediaKind.video;
          // The video API captures at native dimensions. Avoid requesting
          // an over-budget frame, and bound the poster just like an image.
          if (width <= limits.maxImagePixels ~/ height) {
            try {
              final frame = await player.screenshot(format: 'image/png');
              if (frame != null && frame.length <= limits.maxImageBytes) {
                preview = (await _decodeImage(
                  await ui.ImmutableBuffer.fromUint8List(frame),
                  preview: true,
                )).poster;
              }
            } catch (_) {
              /* Some devices cannot capture the first texture. */
            }
          }
        } finally {
          await player.dispose();
        }
      } else {
        final image = await _readImage(temporary, preview: true);
        width = image.width;
        height = image.height;
        if (image.animated) kind = BackgroundMediaKind.gif;
        preview = image.poster;
      }
      final asset = BackgroundAsset(
        id: id,
        name: name ?? p.basename(source.path),
        extension: extension,
        kind: kind,
        width: width,
        height: height,
        durationMs: duration,
      );
      final destination = await file(asset);
      final temporaryPoster = File(p.join(staging.path, 'poster.png'));
      if (preview != null) {
        await temporaryPoster.writeAsBytes(preview, flush: true);
      }
      final isNew = !await destination.exists();
      if (isNew) await temporary.rename(destination.path);
      try {
        if (preview != null) {
          await temporaryPoster.rename((await poster(asset)).path);
        }
      } catch (_) {
        if (isNew) await destination.delete();
        rethrow;
      }
      return asset;
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<BackgroundSettings> resolveAvailable(
    BackgroundSettings settings,
  ) async {
    var result = settings;
    final available = <String, bool>{};
    for (final asset in settings.assets.values) {
      final source = await file(asset);
      available[asset.id] =
          await source.exists() &&
          (await sha256.bind(source.openRead()).first).toString() == asset.id;
    }
    for (final owner in BackgroundPage.values) {
      final id = settings.resolved(owner).assetId;
      if (id != null && available[id] != true) {
        result = result.updatePage(
          owner,
          settings
              .resolved(owner)
              .copyWith(clearAsset: true, followGrid: false),
        );
      }
    }
    return result;
  }

  static Set<String> _references(BackgroundSettings settings) => {
    for (final page in BackgroundPage.values) ?settings.resolved(page).assetId,
  };

  static BackgroundSettings referencedOnly(BackgroundSettings settings) {
    final used = _references(settings);
    return settings.copyWith(
      assets: {
        for (final entry in settings.assets.entries)
          if (used.contains(entry.key)) entry.key: entry.value,
      },
      pages: {
        for (final entry in settings.pages.entries)
          entry.key: entry.key != BackgroundPage.grid && entry.value.followGrid
              ? entry.value.copyWith(clearAsset: true)
              : entry.value,
      },
    );
  }

  Future<void> removeUnreferenced(
    Iterable<BackgroundAsset> candidates,
    BackgroundSettings saved,
  ) async {
    final used = _references(saved);
    final check = {
      ..._deferred,
      for (final asset in candidates) asset.relativePath: asset,
    };
    Directory? root;
    FileSystemException? failure;
    for (final asset in check.values) {
      _deferred.remove(asset.relativePath);
      // Pruned records never went through the preference writer's validation.
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(asset.id) ||
          !extensions.contains(asset.extension)) {
        continue;
      }
      if (used.contains(asset.id)) continue;
      if (_editors.any((draft) => draft._ids.contains(asset.id)) ||
          _pendingSaves.any((ids) => ids.contains(asset.id))) {
        _deferred[asset.relativePath] = asset;
        continue;
      }
      try {
        // A manifest can mention media that was never installed here. Do
        // not recreate the directory or queue deletes for missing files.
        final dir = root ??= await _root();
        for (final entry in [_original(dir, asset), _poster(dir, asset)]) {
          if (entry.existsSync()) await entry.delete();
        }
      } on FileSystemException catch (error) {
        // A video player can still hold the old file while the page exits.
        // Retry on the next save or editor close, after rechecking references.
        _deferred[asset.relativePath] = asset;
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
  }
}

class BackgroundEditSession {
  BackgroundEditSession._(
    this._service,
    BackgroundSettings initial,
    this._loadSaved,
  ) : _ids = initial.assets.keys.toSet();

  final BackgroundAssetService _service;
  final Future<BackgroundSettings> Function() _loadSaved;
  final Set<String> _ids;
  final _imports = <BackgroundAsset>[];

  Future<BackgroundAsset> importFile(File source, {String? name}) =>
      _service.serialized(() async {
        if (!_service._editors.contains(this)) {
          throw StateError('Background editor is closed');
        }
        final asset = await _service.importFile(source, name: name);
        _imports.add(asset);
        _ids.add(asset.id);
        return asset;
      });

  Future<void> close() => _service.serialized(() async {
    if (!_service._editors.remove(this)) return;
    await _service.removeUnreferenced(_imports, await _loadSaved());
  });
}
