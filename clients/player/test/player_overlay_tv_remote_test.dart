import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'package:iptvs/player/dvr_controls.dart';
import 'package:iptvs/player/playback_backend.dart';
import 'package:iptvs/player/player_overlay.dart';

void main() {
  late _TvPlatformPlayer platform;
  var plays = 0;
  var backs = 0;
  var live = 0;
  var fallbacks = 0;

  Future<void> mount(
    WidgetTester tester, {
    bool isLive = true,
    DvrControls dvr = const DvrControls(),
    double width = 1280,
  }) async {
    tester.view.physicalSize = Size(width, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    plays = backs = live = fallbacks = 0;
    platform = _TvPlatformPlayer();
    if (!isLive) {
      platform.state = const PlayerState(
        position: Duration(seconds: 30),
        duration: Duration(minutes: 5),
        tracks: Tracks(
          audio: [AudioTrack('1', null, 'eng'), AudioTrack('2', null, 'pol')],
        ),
      );
    }
    PlaybackBackend.register(
      initialize: () {},
      createPlayer: (_) => Player(platformPlayer: platform),
      ownsPlayer: (player) => identical(player.platform, platform),
      buildVideo: (_, _, _) => const ColoredBox(color: Colors.black),
    );
    final player = PlaybackBackend.createPlayer();
    addTearDown(player.dispose);
    final key = GlobalKey<PlayerVideoSurfaceState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.goBack): () {
                if (!key.currentState!.handleBackPeel()) fallbacks++;
              },
              for (final button in [
                LogicalKeyboardKey.arrowLeft,
                LogicalKeyboardKey.arrowRight,
                LogicalKeyboardKey.arrowUp,
                LogicalKeyboardKey.arrowDown,
                LogicalKeyboardKey.select,
                LogicalKeyboardKey.enter,
              ])
                SingleActivator(button): () {
                  if (!key.currentState!.handleTvKey(button)) fallbacks++;
                },
            },
            child: Focus(
              autofocus: true,
              child: PlayerVideoSurface(
                key: key,
                player: player,
                controller: null,
                title: 'TV channel',
                sourceName: null,
                epgNow: null,
                epgNext: null,
                isLive: isLive,
                onOpenMultiView: () {},
                dvr: dvr,
                onDvrSeek: platform.seeks.add,
                canFavorite: false,
                favorite: false,
                liveSynced: false,
                aspectLabel: 'Fit',
                videoFit: BoxFit.contain,
                dynamicRangeLabel: (_) => '',
                onBack: () => backs++,
                onToggleFavorite: () {},
                onPlayPause: () async => plays++,
                onGoLive: () async => live++,
                onCycleAspect: () async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('TV arrows and OK operate the existing controls', (tester) async {
    await mount(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(plays, 0);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'TV play pause');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(plays, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(backs, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    for (var index = 0; index < 5; index++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(SimpleDialog), findsOneWidget);
    expect(find.text('Playback settings'), findsOneWidget);
    expect(plays, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(SimpleDialog), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(live, 1);
    expect(fallbacks, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Up reaches the timeline and arrows seek without OK', (
    tester,
  ) async {
    await mount(tester, isLive: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 100));
    expect(platform.seeks, [const Duration(seconds: 40)]);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'TV play pause');
  });

  testWidgets('DVR arrows seek within the local window', (tester) async {
    await mount(
      tester,
      dvr: const DvrControls(
        available: true,
        active: true,
        start: Duration(seconds: 20),
        end: Duration(seconds: 80),
        position: Duration(seconds: 25),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(platform.seeks, [const Duration(seconds: 20)]);
  });

  testWidgets(
    'audio choice restores the trigger without restarting the same track',
    (tester) async {
      await mount(tester, isLive: false);
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.arrowRight);
      final trigger = FocusManager.instance.primaryFocus;
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.select);
      expect(platform.audio, ['2']);
      expect(FocusManager.instance.primaryFocus, same(trigger));
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.select);
      expect(platform.audio, ['2']);
      expect(FocusManager.instance.primaryFocus, same(trigger));
      await press(LogicalKeyboardKey.select);
      await tester.sendKeyEvent(
        LogicalKeyboardKey.goBack,
        physicalKey: PhysicalKeyboardKey.escape,
      );
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(trigger));
      expect(fallbacks, 0);
    },
  );

  for (final width in [280.0, 960.0, 1920.0]) {
    testWidgets('MultiView stays beside settings at $width', (tester) async {
      await mount(tester, isLive: false, width: width);
      final multi = tester.getCenter(find.byTooltip('MultiView'));
      final settings = tester.getCenter(find.byTooltip('Playback settings'));
      expect(multi.dy, settings.dy);
      expect(multi.dx, lessThan(settings.dx));
    });
  }
}

class _TvPlatformPlayer extends PlatformPlayer {
  _TvPlatformPlayer() : super(configuration: const PlayerConfiguration());
  final seeks = <Duration>[];
  final audio = <String>[];

  @override
  Future<void> seek(Duration target) async => seeks.add(target);

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    audio.add(track.id);
    state = state.copyWith(track: Track(audio: track));
    trackController.add(state.track);
  }
}
