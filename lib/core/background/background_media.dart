import 'package:orbit/services/component_service.dart';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:orbit/core/background/background_image.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/services/background_asset_service.dart';
import 'package:window_manager/window_manager.dart';

/// One decoder per continuity group. Cropping and blur share the same video texture.
class BackgroundMedia extends StatefulWidget {
  const BackgroundMedia({
    required this.asset,
    required this.framing,
    required this.service,
    this.animate = true,
    this.active = true,
    super.key,
  });
  final BackgroundAsset asset;
  final BackgroundFraming framing;
  final BackgroundAssetService service;
  final bool animate, active;
  @override
  State<BackgroundMedia> createState() => _BackgroundMediaState();
}

class _BackgroundMediaState extends State<BackgroundMedia>
    with WidgetsBindingObserver, WindowListener {
  late final _file = widget.service.file(widget.asset);
  late final _posterFile = widget.service.poster(widget.asset);
  Player? _player;
  VideoController? _video;
  StreamSubscription<String>? _errors;
  bool _failed = false,
      _opening = false,
      _ready = false,
      _foreground = true,
      _windowVisible = true,
      _tickers = true,
      _requestedPlay = false,
      _motion = true;
  String? _missingComponent;
  void _componentChanged() {
    if (_missingComponent != null &&
        widget.service.components.ready(_missingComponent!)) {
      _missingComponent = null;
      _failed = false;
      unawaited(_syncPlayback());
    }
  }

  static final _positions = <String, Duration>{};
  static Future<void> _releases = Future<void>.value();
  String get _identity => widget.key.toString();
  bool get _playing =>
      widget.active &&
      widget.animate &&
      _foreground &&
      _windowVisible &&
      _tickers &&
      _motion;
  @override
  void initState() {
    super.initState();
    if (widget.asset.kind == BackgroundMediaKind.image) return;
    if (widget.asset.kind == BackgroundMediaKind.video) {
      widget.service.components.addListener(_componentChanged);
    }
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isWindows) windowManager.addListener(this);
  }

  Future<void> _open() async {
    _opening = true;
    try {
      // Flutter disposes removed transition layers at the end of this frame.
      // Wait for their native decoders before allocating another one.
      await Future<void>.delayed(Duration.zero);
      await _releases;
      if (!mounted || !_playing) return;
      final libmpv = await widget.service.components.ensureVideo();
      // The tab or editor can disappear while the component is verified.
      if (!mounted || !_playing) return;
      MediaKit.ensureInitialized(libmpv: libmpv);
      final player = Player(
        configuration: const PlayerConfiguration(
          muted: true,
          protocolWhitelist: ['file'],
        ),
      );
      _player = player;
      _video = VideoController(player);
      _errors = player.stream.error.listen((_) {
        if (mounted && !_failed) {
          setState(() => _failed = true);
          unawaited(_syncPlayback());
        }
      });
      await player.setVolume(0);
      await player.setAudioTrack(AudioTrack.no());
      await player.setSubtitleTrack(SubtitleTrack.no());
      await player.setPlaylistMode(PlaylistMode.single);
      final file = await _file;
      if (!mounted) return;
      await player.open(Media(file.path), play: false);
      await player.setAudioTrack(AudioTrack.no());
      if (!mounted) return;
      final position = _positions[_identity];
      if (position != null) await player.seek(position);
      if (!mounted) return;
      setState(() => _ready = true);
      await _syncPlayback();
    } on ComponentMissing catch (error) {
      _missingComponent = error.id;
      if (mounted) setState(() => _failed = true);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      _opening = false;
    }
  }

  Future<void> _syncPlayback() async {
    if (widget.asset.kind != BackgroundMediaKind.video) return;
    final play = _playing && !_failed;
    if (!_ready) {
      if (play && !_opening) await _open();
      return;
    }
    // A framing change or shared tab switch should not issue a player command.
    if (play == _requestedPlay) return;
    _requestedPlay = play;
    try {
      if (play) {
        await _player?.play();
      } else {
        await _player?.pause();
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.asset.kind == BackgroundMediaKind.image) return;
    _motion = !MediaQuery.disableAnimationsOf(context);
    _tickers = TickerMode.valuesOf(context).enabled;
    unawaited(_syncPlayback());
  }

  @override
  void didUpdateWidget(BackgroundMedia old) {
    super.didUpdateWidget(old);
    if (widget.asset.kind == BackgroundMediaKind.video &&
        (old.active != widget.active || old.animate != widget.animate)) {
      unawaited(_syncPlayback());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _visibility(foreground: state == AppLifecycleState.resumed);
  }

  void _visibility({bool? foreground, bool? visible}) {
    final wasPlaying = _playing;
    _foreground = foreground ?? _foreground;
    _windowVisible = visible ?? _windowVisible;
    if (!mounted || wasPlaying == _playing) return;
    // A paused video keeps its current texture. Only GIFs need a new
    // TickerMode to unsubscribe from the animated image stream.
    if (widget.asset.kind == BackgroundMediaKind.gif) {
      setState(() {});
    } else {
      unawaited(_syncPlayback());
    }
  }

  @override
  void onWindowEvent(String eventName) {
    if (const [
      'hide',
      'minimize',
      'show',
      'restore',
      'focus',
    ].contains(eventName)) {
      _visibility(visible: !const ['hide', 'minimize'].contains(eventName));
    }
  }

  @override
  void dispose() {
    if (widget.asset.kind == BackgroundMediaKind.video) {
      widget.service.components.removeListener(_componentChanged);
    }
    if (widget.asset.kind != BackgroundMediaKind.image) {
      WidgetsBinding.instance.removeObserver(this);
      if (Platform.isWindows) windowManager.removeListener(this);
    }
    if (_player != null) _positions[_identity] = _player!.state.position;
    unawaited(_errors?.cancel());
    final player = _player;
    if (player != null) {
      _releases = _releases
          .then((_) => player.dispose())
          .catchError((Object _) {});
    }
    super.dispose();
  }

  static final _edgeBlur = ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18);

  Widget _image(File file, Size intrinsic, Size rendered, double pixelRatio) {
    ImageProvider<Object> sized(FileImage provider) => backgroundImageProvider(
      provider,
      intrinsic: intrinsic,
      rendered: rendered,
      pixelRatio: pixelRatio,
    );
    Widget poster() => FutureBuilder<File>(
      future: _posterFile,
      builder: (context, snapshot) => snapshot.hasData
          ? Image(
              image: sized(FileImage(snapshot.data!)),
              fit: BoxFit.fill,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const SizedBox.expand(),
            )
          : const SizedBox.expand(),
    );
    if (widget.asset.kind == BackgroundMediaKind.video) {
      if (_failed || !_ready || !_motion || !widget.animate) return poster();
      return Video(
        controller: _video!,
        fit: BoxFit.fill,
        controls: NoVideoControls,
        wakelock: false,
        pauseUponEnteringBackgroundMode: false,
        resumeUponEnteringForegroundMode: false,
        fill: Colors.transparent,
      );
    }
    final gif = widget.asset.kind == BackgroundMediaKind.gif;
    if (gif && (!_motion || !widget.animate)) return poster();
    final image = Image(
      image: sized(
        gif
            ? LoopingBackgroundImage(file, identity: _identity)
            : FileImage(file),
      ),
      fit: BoxFit.fill,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => poster(),
    );
    return gif ? TickerMode(enabled: _playing, child: image) : image;
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, box) => ClipRect(
          child: FutureBuilder<File>(
            future: _file,
            builder: (context, snapshot) {
              if (!snapshot.hasData) return const SizedBox.expand();
              final brightness = Theme.of(context).brightness;
              final overlay = brightness == Brightness.light
                  ? Colors.white
                  : Colors.black;
              final size = box.biggest;
              if (size.isEmpty) return const SizedBox.expand();
              final intrinsic = Size(
                widget.asset.width.toDouble(),
                widget.asset.height.toDouble(),
              );
              final frame = widget.framing;
              final rect = backgroundRect(size, intrinsic, frame);
              final fill =
                  frame.allowEdges && frame.fill == BackgroundEdgeFill.blur;
              // The blurred fill and the crop must share one decoder, even
              // when the foreground is zoomed out to less than cover size.
              final media = _image(
                snapshot.data!,
                intrinsic,
                fill && frame.zoom < 1
                    ? backgroundRect(
                        size,
                        intrinsic,
                        const BackgroundFraming(),
                      ).size
                    : rect.size,
                MediaQuery.devicePixelRatioOf(context),
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  if (fill)
                    ImageFiltered(
                      imageFilter: _edgeBlur,
                      child: FittedBox(
                        fit: BoxFit.cover,
                        clipBehavior: Clip.hardEdge,
                        child: SizedBox(
                          width: intrinsic.width,
                          height: intrinsic.height,
                          child: media,
                        ),
                      ),
                    ),
                  Positioned.fromRect(
                    rect: rect,
                    child: ImageFiltered(
                      enabled: frame.blur > 0,
                      imageFilter: ui.ImageFilter.blur(
                        sigmaX: frame.blur * 20,
                        sigmaY: frame.blur * 20,
                        tileMode: TileMode.clamp,
                      ),
                      child: media,
                    ),
                  ),
                  ColoredBox(
                    color: overlay.withValues(
                      alpha: frame.overlayOpacity(brightness),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}
