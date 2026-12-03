import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

import '../sources/source.dart';
import 'buffer_preset.dart';
import 'player_screen.dart' show recordPlaybackProviderRejection;

/// Bridges the existing Android player to MultiView's embedded controls.
final class AndroidMultiViewPlayer extends PlatformPlayer {
  AndroidMultiViewPlayer(this.bufferPreset, this.source, {required this.live})
    : super(configuration: const PlayerConfiguration());

  static const _viewType = 'iptvs/multiview_video';
  final BufferPreset bufferPreset;
  StreamInfo source;
  final bool live;
  final _attached = Completer<void>();
  MethodChannel? _channel;
  bool _disposed = false;
  double _volume = 0;
  String _aspect = 'Fit';

  Widget video(BoxFit fit) => _AndroidMultiViewSurface(
    key: ObjectKey(this),
    player: this,
    aspect: switch (fit) {
      BoxFit.cover => 'Fill',
      BoxFit.fill => 'Stretch',
      _ => 'Fit',
    },
  );

  void _attach(int id) {
    final channel = MethodChannel('$_viewType/$id');
    if (_disposed) {
      unawaited(channel.invokeMethod<void>('release'));
      return;
    }
    _channel = channel..setMethodCallHandler(_event);
    if (!_attached.isCompleted) _attached.complete();
  }

  Future<void> _event(MethodCall call) async {
    if (_disposed) return;
    switch (call.method) {
      case 'state':
        final data = call.arguments as Map;
        final playing = data['playing'] as bool;
        final buffering = data['buffering'] as bool;
        final position = Duration(milliseconds: data['position'] as int);
        final duration = Duration(milliseconds: data['duration'] as int);
        final tracks = Tracks(
          audio: [
            for (final item in data['audio'] as List)
              AudioTrack(item[0] as String, item[1] as String, null),
          ],
          subtitle: [
            for (final item in data['subtitles'] as List)
              SubtitleTrack(item[0] as String, item[1] as String, null),
          ],
        );
        state = state.copyWith(
          playing: playing,
          buffering: buffering,
          position: position,
          duration: duration,
          tracks: tracks,
        );
        playingController.add(playing);
        bufferingController.add(buffering);
        positionController.add(position);
        durationController.add(duration);
        tracksController.add(tracks);
      case 'ended':
        state = state.copyWith(completed: true);
        completedController.add(true);
      case 'error':
        errorController.add(call.arguments as String);
      case 'providerError':
        final data = call.arguments as Map;
        final status = data['httpStatus'] as int;
        recordPlaybackProviderRejection(
          source.url,
          status,
          retryAfter: data['retryAfter'] as String?,
          responseOrigin: data['responseOrigin'] as String?,
        );
        errorController.add('HTTP error $status');
    }
  }

  Future<void> _invoke(String command, [Object? argument]) async {
    final channel = _channel;
    if (!_disposed && channel != null) {
      await channel.invokeMethod<void>(command, argument);
    }
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final media = playable as Media;
    await _attached.future;
    if (_disposed) return;
    state = state.copyWith(
      completed: false,
      playing: false,
      buffering: true,
      position: Duration.zero,
    );
    completedController.add(false);
    bufferingController.add(true);
    await _invoke('volume', _volume / 100);
    await _invoke('aspect', _aspect);
    await _invoke('open', {
      'url': media.uri,
      'headers': media.httpHeaders,
      'startMs': media.start?.inMilliseconds,
      'play': play,
      'live': live,
      'subtitles': [
        for (final sub in source.subtitles)
          {'url': sub.url, 'label': sub.label, 'language': sub.language ?? ''},
      ],
    });
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
    await _invoke('volume', volume / 100);
  }

  void _setAspect(String aspect) {
    if (aspect == _aspect) return;
    _aspect = aspect;
    unawaited(_invoke('aspect', aspect));
  }

  @override
  Future<void> stop() => _invoke('stop').timeout(const Duration(seconds: 5));
  @override
  Future<void> play() => _invoke('play');
  @override
  Future<void> pause() => _invoke('pause');
  @override
  Future<void> playOrPause() => _invoke('toggle');
  @override
  Future<void> seek(Duration duration) =>
      _invoke('seek', duration.inMilliseconds);
  @override
  Future<void> setRate(double rate) => _invoke('rate', rate);
  @override
  Future<void> setAudioTrack(AudioTrack track) => _invoke('audio', track.id);
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) =>
      _invoke('subtitle', track.id);

  @override
  Future<void> dispose() async {
    _disposed = true;
    if (!_attached.isCompleted) _attached.complete();
    final channel = _channel;
    channel?.setMethodCallHandler(null);
    try {
      await channel?.invokeMethod<void>('release');
    } finally {
      await super.dispose();
    }
  }
}

class _AndroidMultiViewSurface extends StatefulWidget {
  const _AndroidMultiViewSurface({
    super.key,
    required this.player,
    required this.aspect,
  });

  final AndroidMultiViewPlayer player;
  final String aspect;

  @override
  State<_AndroidMultiViewSurface> createState() =>
      _AndroidMultiViewSurfaceState();
}

class _AndroidMultiViewSurfaceState extends State<_AndroidMultiViewSurface> {
  @override
  void initState() {
    super.initState();
    widget.player._setAspect(widget.aspect);
  }

  @override
  void didUpdateWidget(_AndroidMultiViewSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    widget.player._setAspect(widget.aspect);
  }

  @override
  Widget build(BuildContext context) => PlatformViewLink(
    viewType: AndroidMultiViewPlayer._viewType,
    surfaceFactory: (_, controller) => AndroidViewSurface(
      controller: controller as AndroidViewController,
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
    ),
    onCreatePlatformView: (params) =>
        PlatformViewsService.initExpensiveAndroidView(
            id: params.id,
            viewType: AndroidMultiViewPlayer._viewType,
            layoutDirection: TextDirection.ltr,
            creationParams: {
              'bufferPreset': widget.player.bufferPreset.storageName,
            },
            creationParamsCodec: const StandardMessageCodec(),
          )
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..addOnPlatformViewCreatedListener(widget.player._attach)
          ..create(),
  );
}
