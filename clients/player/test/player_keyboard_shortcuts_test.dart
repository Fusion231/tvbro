import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/player/episode_navigation.dart';
import 'package:iptvs/player/player_screen.dart';
import 'package:iptvs/sources/source.dart';
import 'package:media_kit/media_kit.dart';

// Exercise the real route and native-control channel without opening media or
// constructing a video output. Windows uses this same Player for its HWND.
void main() {
  const native = MethodChannel('iptvs/native_hdr_player');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final nextEpisodeControls = <bool>[];

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    nextEpisodeControls.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (
      call,
    ) async {
      if (call.method == 'createSurface') return 42;
      if (call.method == 'setControlState') {
        if (call.arguments['canNextEpisode'] case final bool canNext) {
          nextEpisodeControls.add(canNext);
        }
      }
      return true;
    });
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(native, null);
  });

  Future<_TransportPlayer> openPlayer(
    WidgetTester tester, {
    PlaybackContext? playback,
    List<MediaItem> episodes = const [],
    Future<PlaybackEpisodeWindow> Function(MediaItem)? loadEpisodeWindow,
    Future<PlayerEpisode?> Function(BuildContext, MediaItem)? resolveEpisode,
  }) async {
    final platform = _TransportPlayer();
    final player = Player(platformPlayer: platform);
    addTearDown(player.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          title: 'Movie',
          stream: const StreamInfo(
            url: 'https://example.test/movie.mp4',
            isLive: false,
          ),
          existingPlayer: player,
          playback: playback,
          episodes: episodes,
          loadEpisodeWindow: loadEpisodeWindow,
          resolveEpisode: resolveEpisode,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    platform.commands.clear();
    return platform;
  }

  Future<void> closePlayer(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  }

  Future<void> sendNativeControl(String command) async {
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      native.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('nativeControl', command),
      ),
      (_) {},
    );
  }

  testWidgets('cancelled episode resolution preserves the current media', (
    tester,
  ) async {
    final db = _NoIoPlaybackDatabase();
    var resolutions = 0;
    final platform = await openPlayer(
      tester,
      playback: PlaybackContext(
        db: db,
        sourceId: 'synthetic',
        kind: ContentKind.episode,
        itemId: 'e1',
      ),
      episodes: const [
        MediaItem(id: 'e1', title: 'One', kind: ContentKind.episode),
        MediaItem(id: 'e2', title: 'Two', kind: ContentKind.episode),
      ],
      resolveEpisode: (_, _) async {
        resolutions++;
        return null;
      },
    );
    await sendNativeControl('nextEpisode');
    await tester.pump();
    await tester.pump();
    expect(resolutions, 1);
    expect(platform.commands, isEmpty);
    expect(platform.state.playing, isTrue);
    expect(platform.state.position, const Duration(seconds: 5));
    expect(find.byType(PlayerScreen), findsOneWidget);
    await closePlayer(tester);
  }, skip: !Platform.isWindows);

  testWidgets(
    'the season finale retries an incomplete lookup and opens the next season',
    (tester) async {
      const finale = MediaItem(
        id: 's1e8',
        title: 'Season finale',
        kind: ContentKind.episode,
        parentId: 's1',
        seasonNumber: 1,
        episodeNumber: 8,
      );
      const premiere = MediaItem(
        id: 's2e1',
        title: 'Season premiere',
        kind: ContentKind.episode,
        parentId: 's2',
        seasonNumber: 2,
        episodeNumber: 1,
      );
      final catalog = Completer<PlaybackEpisodeWindow>();
      var attempts = 0;
      final db = _NoIoPlaybackDatabase();
      PlaybackContext contextFor(MediaItem episode) => PlaybackContext(
        db: db,
        sourceId: 'synthetic',
        kind: ContentKind.episode,
        itemId: episode.id,
      );
      final platform = await openPlayer(
        tester,
        playback: contextFor(finale),
        episodes: const [finale],
        loadEpisodeWindow: (episode) async {
          if (episode.id == premiere.id) {
            return (episodes: const [premiere], incomplete: false);
          }
          if (++attempts == 1) return catalog.future;
          return (episodes: const [finale, premiere], incomplete: false);
        },
        resolveEpisode: (_, episode) async => PlayerEpisode(
          stream: StreamInfo(url: 'https://example.test/${episode.id}.mp4'),
          item: episode,
          playback: contextFor(episode),
        ),
      );
      platform.progress(const Duration(seconds: 1));
      await tester.pump();
      platform.finish();
      await tester.pump();
      expect(platform.opened, isEmpty);

      catalog.complete((episodes: const [finale], incomplete: true));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(platform.opened, ['https://example.test/s2e1.mp4']);
      expect(nextEpisodeControls, containsAllInOrder([false, true, false]));
      await closePlayer(tester);
    },
    skip: !Platform.isWindows,
  );

  testWidgets('Windows app exit waits for the current episode checkpoint', (
    tester,
  ) async {
    final db = _NoIoPlaybackDatabase();
    final platform = await openPlayer(
      tester,
      playback: PlaybackContext(
        db: db,
        sourceId: 'synthetic',
        kind: ContentKind.episode,
        itemId: 'e1',
      ),
    );
    await platform.seek(const Duration(seconds: 21));
    final write = Completer<void>();
    db.pendingWrite = write.future;
    AppExitResponse? response;
    final exiting = binding.handleRequestAppExit().then((value) {
      response = value;
    });
    await tester.pump();
    try {
      expect(db.lastPosition, const Duration(seconds: 21));
      expect(response, isNull);
    } finally {
      write.complete();
      await exiting;
    }
    expect(response, AppExitResponse.exit);
    await closePlayer(tester);
  }, skip: !Platform.isWindows);

  testWidgets('Space and media keys control playback once per press', (
    tester,
  ) async {
    final platform = await openPlayer(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(platform.commands, ['toggle']);
    expect(platform.state.playing, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
    await tester.pump();
    expect(platform.commands, ['toggle', 'toggle']);
    expect(platform.state.playing, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.mediaPause);
    await tester.pump();
    expect(platform.commands, ['toggle', 'toggle', 'pause']);
    expect(platform.state.playing, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlay);
    await tester.pump();
    expect(platform.commands, ['toggle', 'toggle', 'pause', 'play']);
    expect(platform.state.playing, isTrue);
    await closePlayer(tester);
  }, skip: !Platform.isWindows);

  testWidgets('Left and Right seek ten seconds and clamp at the beginning', (
    tester,
  ) async {
    final platform = await openPlayer(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 80));
    expect(platform.seeks, [const Duration(seconds: 15)]);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 80));
    expect(platform.seeks, [const Duration(seconds: 15), Duration.zero]);
    expect(platform.commands, isEmpty);
    await closePlayer(tester);
  }, skip: !Platform.isWindows);

  testWidgets('native picture and keyboard commands reach the same transport', (
    tester,
  ) async {
    final platform = await openPlayer(tester);
    await sendNativeControl('playPause');
    await tester.pump();
    expect(platform.commands, ['toggle']);
    expect(platform.state.playing, isFalse);

    await sendNativeControl('seekForward');
    await tester.pump();
    await sendNativeControl('seekBack');
    await tester.pump(const Duration(milliseconds: 80));
    expect(platform.seeks, [const Duration(seconds: 5)]);
    expect(platform.state.playing, isFalse);
    await closePlayer(tester);
  }, skip: !Platform.isWindows);
}

class _TransportPlayer extends PlatformPlayer {
  _TransportPlayer() : super(configuration: const PlayerConfiguration()) {
    state = const PlayerState(
      playing: true,
      position: Duration(seconds: 5),
      duration: Duration(minutes: 2),
    );
  }

  final commands = <String>[];
  final seeks = <Duration>[];
  final opened = <String>[];

  void progress(Duration position) {
    state = state.copyWith(position: position);
    positionController.add(position);
  }

  void finish() {
    state = state.copyWith(completed: true, playing: false);
    completedController.add(true);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opened.add((playable as Media).uri);
    state = state.copyWith(completed: false, playing: play);
  }

  @override
  Future<void> play() async {
    commands.add('play');
    state = state.copyWith(playing: true);
  }

  @override
  Future<void> pause() async {
    commands.add('pause');
    state = state.copyWith(playing: false);
  }

  @override
  Future<void> stop() async {
    commands.add('stop');
    state = state.copyWith(playing: false, position: Duration.zero);
  }

  @override
  Future<void> playOrPause() async {
    commands.add('toggle');
    state = state.copyWith(playing: !state.playing);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    state = state.copyWith(position: position);
  }

  @override
  Future<void> setVolume(double volume) async {
    state = state.copyWith(volume: volume);
  }
}

class _NoIoPlaybackDatabase implements AppDatabase {
  Duration? lastPosition;
  Future<void>? pendingWrite;

  @override
  Future<void> savePlaybackPosition(
    String sourceId,
    ContentKind kind,
    String itemId, {
    required Duration position,
    required Duration duration,
  }) async {
    lastPosition = position;
    await pendingWrite;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unexpected database access in transport test');
}
