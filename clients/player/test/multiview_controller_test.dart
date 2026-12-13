import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/diagnostics_log.dart';
import 'package:iptvs/data/provider_stream_gate.dart';
import 'package:iptvs/player/multiview_controller.dart';
import 'package:iptvs/sources/source.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

const _first = Channel(id: 'first', name: 'First');
const _second = Channel(id: 'second', name: 'Second');
const _third = Channel(id: 'third', name: 'Third');
const _movie = MediaItem(id: 'first', title: 'Movie', kind: ContentKind.movie);
const _episode = MediaItem(
  id: 'first',
  title: 'Episode',
  kind: ContentKind.episode,
);
const _series = MediaItem(
  id: 'first',
  title: 'Series',
  kind: ContentKind.series,
);
const _firstStream = StreamInfo(
  url: 'https://provider.test/first.m3u8',
  headers: {'User-Agent': 'TVBro test'},
  providerAccount: ProviderStreamAccount(id: 'provider', maximumStreams: 2),
);
const _secondStream = StreamInfo(
  url: 'https://provider.test/second.m3u8',
  headers: {'Referer': 'https://provider.test/'},
  providerAccount: ProviderStreamAccount(id: 'provider', maximumStreams: 2),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderStreamGate gate;
  late List<_FakePlayer> players;
  late List<String> operations;
  late DateTime now;

  setUp(() {
    gate = ProviderStreamGate();
    players = [];
    operations = [];
    now = DateTime.utc(2026, 12, 2);
  });

  MultiViewController controller({
    required Future<StreamInfo> Function(Channel) resolve,
    Future<StreamInfo> Function(MediaItem)? resolveMedia,
    Future<bool> Function()? hasAccess,
    Future<bool> Function(int)? confirmStreamLimit,
    Duration openTimeout = const Duration(seconds: 10),
    void Function(_FakePlayer player)? configurePlayer,
  }) => MultiViewController(
    resolve: resolve,
    resolveMedia: resolveMedia,
    hasAccess: hasAccess ?? () async => true,
    providerStreamGate: gate,
    confirmStreamLimit: confirmStreamLimit,
    now: () => now,
    openTimeout: openTimeout,
    createPlayer: () {
      final player = _FakePlayer(operations);
      configurePlayer?.call(player);
      players.add(player);
      return Player(platformPlayer: player);
    },
    createVideoController: (_) => _FakeVideoController(),
    buildVideo: (_, _) => const SizedBox.shrink(),
  );

  test(
    'movies and episodes share playback slots, audio, and typed IDs',
    () async {
      final resolved = <MediaItem>[];
      final multi = controller(
        resolve: (_) async => _firstStream,
        resolveMedia: (item) async {
          resolved.add(item);
          return _secondStream;
        },
      );
      addTearDown(multi.close);

      expect((await multi.open(0, _first)).opened, isTrue);
      expect((await multi.openMedia(1, _movie)).opened, isTrue);
      expect(multi.playerAt(0), isNotNull);
      expect(multi.playerAt(1), isNotNull);
      expect(multi.playerAt(0)?.platform, same(players[0]));
      expect(multi.playerAt(1)?.platform, same(players[1]));
      expect(multi.channelAt(1), isNull);
      expect(multi.itemAt(0)?.channel, same(_first));
      expect(multi.itemAt(1)?.media, same(_movie));
      expect(
        (await multi.openMedia(0, _movie)).status,
        MultiViewOpenStatus.duplicate,
      );
      expect(
        (await multi.openMedia(0, _series)).status,
        MultiViewOpenStatus.failed,
      );
      expect(multi.channelAt(0), same(_first));
      now = now.add(const Duration(seconds: 4));
      expect((await multi.openMedia(0, _episode)).opened, isTrue);
      expect(resolved, [_movie, _episode]);
      expect(multi.itemAt(0)?.title, 'Episode');
      expect(multi.itemAt(0)?.kind, ContentKind.episode);
      expect(players.last.openedMedia?.httpHeaders, _secondStream.headers);

      await multi.selectAudio(1);
      final movie = players[1];
      now = now.add(const Duration(minutes: 2));
      movie.playedFor(const Duration(minutes: 2));
      movie.emitCompleted();
      await Future<void>.delayed(Duration.zero);

      expect(movie.opens, 1);
      expect(movie.disposals, 1);
      expect(multi.errorAt(1), MultiViewOpenStatus.ended);
      expect(multi.audioSlot, 0);
      expect(multi.itemAt(1), isNull);
      expect(multi.playerAt(1), isNull);
      expect(multi.playerAt(0), isNotNull);
      expect(multi.itemAt(0)?.media, same(_episode));
      expect(gate.activeStreams('provider'), 1);
    },
  );

  test('VOD without Supporter access is never resolved or played', () async {
    var resolves = 0;
    final multi = controller(
      resolve: (_) async => _firstStream,
      resolveMedia: (_) async {
        resolves++;
        return _secondStream;
      },
      hasAccess: () async => false,
    );
    addTearDown(multi.close);

    expect(
      (await multi.openMedia(1, _movie)).status,
      MultiViewOpenStatus.accessDenied,
    );
    expect(
      (await multi.openMedia(0, _movie, stream: _secondStream)).status,
      MultiViewOpenStatus.accessDenied,
    );
    expect(resolves, 0);
    expect(players, isEmpty);
  });

  for (final item in [_movie, _episode]) {
    test(
      'transferred ${item.kind.name} reuses its stream and position',
      () async {
        final multi = controller(
          resolve: (_) => throw StateError('A VOD transfer is not live.'),
          resolveMedia: (_) =>
              throw StateError('The current stream is already resolved.'),
        );
        addTearDown(multi.close);

        const position = Duration(minutes: 23, seconds: 14, milliseconds: 280);
        const vod = StreamInfo(
          url: 'https://provider.test/handoff.mp4',
          headers: {'Referer': 'https://provider.test/'},
          isLive: false,
        );
        final result = await multi.openMedia(
          0,
          item,
          resumeFrom: position,
          stream: vod,
        );

        expect(result.opened, isTrue);
        expect(multi.itemAt(0)?.media, same(item));
        expect(multi.itemAt(1), isNull);
        expect(players.single.opens, 1);
        expect(players.single.openedMedia?.uri, vod.url);
        expect(players.single.openedMedia?.httpHeaders, vod.headers);
        expect(players.single.openedMedia?.start, position);
      },
    );
  }

  test('a movie ending without starting is a failure, never a retry', () async {
    final multi = controller(
      resolve: (_) async => _firstStream,
      resolveMedia: (_) async => _secondStream,
    );
    addTearDown(multi.close);
    await multi.openMedia(0, _movie);
    final player = players.single;
    now = now.add(const Duration(seconds: 10));
    player.emitCompleted();
    await Future<void>.delayed(Duration.zero);

    expect(player.opens, 1);
    expect(multi.errorAt(0), MultiViewOpenStatus.failed);
    expect(gate.activeStreams('provider'), 0);
  });

  test(
    'denied Supporter access never resolves or opens the second channel',
    () async {
      var resolves = 0;
      final multi = controller(
        resolve: (_) async {
          resolves++;
          return _firstStream;
        },
        hasAccess: () async => false,
      );
      addTearDown(multi.close);

      final result = await multi.open(1, _second);

      expect(result.status, MultiViewOpenStatus.accessDenied);
      expect(resolves, 0);
      expect(players, isEmpty);
    },
  );

  test('every new multiview stream checks Supporter access first', () async {
    var resolves = 0;
    final multi = controller(
      resolve: (_) async {
        resolves++;
        return _firstStream;
      },
      hasAccess: () async => false,
    );
    addTearDown(multi.close);

    final result = await multi.open(0, _first);

    expect(result.status, MultiViewOpenStatus.accessDenied);
    expect(resolves, 0);
    expect(players, isEmpty);
  });

  test('a recording also counts when opening the first pane', () async {
    final stream = _firstStream.withProviderAccount(
      const ProviderStreamAccount(id: 'provider', maximumStreams: 1),
    );
    gate.reserve(stream, owner: Object());
    final multi = controller(
      resolve: (_) async => stream,
      confirmStreamLimit: (_) async => false,
    );
    addTearDown(multi.close);
    expect((await multi.open(0, _first)).status, MultiViewOpenStatus.cancelled);
    expect(players, isEmpty);
    expect(gate.activeStreams('provider'), 1);
  });

  test('declining the stream limit warning keeps the first player running', () async {
    final warnings = <int>[];
    final multi = controller(
      resolve: (channel) async => channel == _first
          ? _firstStream.withProviderAccount(
              const ProviderStreamAccount(id: 'provider', maximumStreams: 1),
            )
          : _secondStream,
      confirmStreamLimit: (limit) async {
        warnings.add(limit);
        return false;
      },
    );
    addTearDown(multi.close);
    expect((await multi.open(0, _first)).opened, isTrue);
    expect((await multi.open(1, _second)).status, MultiViewOpenStatus.cancelled);
    expect(warnings, [1]);
    expect(players.single.disposals, 0);
    expect(gate.activeStreams('provider'), 1);
  });

  test(
    'local provider quota does not block the second MultiView channel',
    () async {
      var resolves = 0;
      final multi = controller(
        resolve: (channel) async {
          resolves++;
          return channel.id == _first.id
              ? _firstStream.withProviderAccount(
                  const ProviderStreamAccount(
                    id: 'provider',
                    maximumStreams: 1,
                  ),
                )
              : _secondStream;
        },
      );
      addTearDown(multi.close);
      expect((await multi.open(0, _first)).opened, isTrue);
      final primary = players.single;

      final result = await multi.open(1, _second);

      expect(result.opened, isTrue);
      expect(resolves, 2);
      expect(players, hasLength(2));
      expect(multi.channelAt(0), same(_first));
      expect(multi.channelAt(1), same(_second));
      expect(primary.disposals, 0);
      expect(gate.activeStreams('provider'), 2);
    },
  );

  test(
    'local provider quota does not block the primary MultiView channel',
    () async {
      var resolves = 0;
      final oneStream = _secondStream.withProviderAccount(
        const ProviderStreamAccount(id: 'provider', maximumStreams: 1),
      );
      final multi = controller(
        resolve: (channel) async {
          resolves++;
          return oneStream;
        },
      );
      addTearDown(multi.close);
      expect((await multi.open(1, _second)).opened, isTrue);

      final result = await multi.open(0, _third);

      expect(result.opened, isTrue);
      expect(resolves, 2);
      expect(multi.channelAt(1), same(_second));
      expect(multi.channelAt(0), same(_third));
      expect(players.first.disposals, 0);
      expect(gate.activeStreams('provider'), 2);
    },
  );

  test(
    'two channels use distinct players and preserve resolved headers',
    () async {
      final multi = controller(
        resolve: (channel) async =>
            channel.id == _first.id ? _firstStream : _secondStream,
      );
      addTearDown(multi.close);

      expect((await multi.open(0, _first)).opened, isTrue);
      expect((await multi.open(1, _second)).opened, isTrue);

      expect(players, hasLength(2));
      expect(players[0].openedMedia!.uri, _firstStream.url);
      expect(players[0].openedMedia!.httpHeaders, _firstStream.headers);
      expect(players[1].openedMedia!.uri, _secondStream.url);
      expect(players[1].openedMedia!.httpHeaders, _secondStream.headers);
      expect(multi.videoAt(0), isA<Widget>());
      expect(multi.videoAt(1), isA<Widget>());
      expect(multi.audioSlot, 0);
      expect(gate.activeStreams('provider'), 2);
    },
  );

  test('duplicate channel does not resolve or create another player', () async {
    var resolves = 0;
    final multi = controller(
      resolve: (_) async {
        resolves++;
        return _firstStream;
      },
    );
    addTearDown(multi.close);
    await multi.open(0, _first);

    final result = await multi.open(1, _first);

    expect(result.status, MultiViewOpenStatus.duplicate);
    expect(resolves, 1);
    expect(players, hasLength(1));
  });

  test('a concurrent open is rejected instead of queued', () async {
    final resolving = Completer<StreamInfo>();
    var resolves = 0;
    final multi = controller(
      resolve: (_) {
        resolves++;
        return resolving.future;
      },
    );
    addTearDown(multi.close);
    final firstOpen = multi.open(0, _first);
    final secondOpen = await multi.open(1, _second);

    expect(secondOpen.status, MultiViewOpenStatus.busy);
    expect(resolves, 1);
    resolving.complete(_firstStream);
    expect((await firstOpen).opened, isTrue);
    expect(players, hasLength(1));
  });

  test('leaving during resolution prevents a late player open', () async {
    final resolving = Completer<StreamInfo>();
    final multi = controller(resolve: (_) => resolving.future);
    final opening = multi.open(0, _first);

    await multi.close();
    resolving.complete(_firstStream);

    expect((await opening).status, MultiViewOpenStatus.cancelled);
    expect(players, isEmpty);
    expect(gate.activeStreams('provider'), 0);
  });

  test(
    'a timed-out resolver stays single-flight until the source request settles',
    () async {
      final resolving = Completer<StreamInfo>();
      final multi = controller(
        resolve: (_) => resolving.future,
        openTimeout: Duration.zero,
      );
      addTearDown(multi.close);

      final timeout = await multi.open(0, _first);
      final duplicateRequest = await multi.open(1, _second);

      expect(timeout.status, MultiViewOpenStatus.timeout);
      expect(multi.opening, isTrue);
      expect(duplicateRequest.status, MultiViewOpenStatus.busy);
      resolving.complete(_firstStream);
      await Future<void>.delayed(Duration.zero);
      expect(players, isEmpty);
      expect(multi.opening, isFalse);
      expect(gate.activeStreams('provider'), 0);
    },
  );

  test(
    'replacement disposes the old slot before resolving the new channel',
    () async {
      final multi = controller(
        resolve: (channel) async {
          if (channel.id == _third.id) {
            expect(players[1].disposals, 1);
            return _secondStream;
          }
          return channel.id == _first.id ? _firstStream : _secondStream;
        },
      );
      addTearDown(multi.close);
      await multi.open(0, _first);
      await multi.open(1, _second);
      now = now.add(const Duration(seconds: 4));

      final result = await multi.open(1, _third);

      expect(result.opened, isTrue);
      expect(players[1].disposals, 1);
      expect(multi.channelAt(0), same(_first));
      expect(multi.channelAt(1), same(_third));
      expect(players, hasLength(3));
      expect(players[0].disposals, 0);
    },
  );

  test(
    'same-slot retry is rate-limited without blocking the other slot',
    () async {
      var resolves = 0;
      final multi = controller(
        resolve: (_) async {
          resolves++;
          return _firstStream;
        },
      );
      addTearDown(multi.close);
      await multi.open(0, _first);
      await multi.closeSlot(0);

      final retry = await multi.open(0, _third);
      final otherSlot = await multi.open(1, _second);

      expect(retry.status, MultiViewOpenStatus.rateLimited);
      expect(otherSlot.status, MultiViewOpenStatus.opened);
      expect(resolves, 2);
    },
  );

  test(
    'switching audio mutes both players before unmuting the selected one',
    () async {
      final multi = controller(
        resolve: (channel) async =>
            channel.id == _first.id ? _firstStream : _secondStream,
      );
      addTearDown(multi.close);
      await multi.open(0, _first);
      await multi.open(1, _second);
      operations.clear();

      await multi.selectAudio(1);

      expect(operations, ['volume:0.0', 'volume:0.0', 'volume:100.0']);
      expect(multi.audioSlot, 1);
    },
  );

  test(
    'a second-player open failure leaves the primary session alive',
    () async {
      final multi = controller(
        resolve: (channel) async =>
            channel.id == _first.id ? _firstStream : _secondStream,
        configurePlayer: (player) {
          if (players.isNotEmpty) player.openFailure = StateError('failed');
        },
      );
      addTearDown(multi.close);
      await multi.open(0, _first);
      final primary = players.single;

      final result = await multi.open(1, _second);

      expect(result.status, MultiViewOpenStatus.failed);
      expect(multi.channelAt(0), same(_first));
      expect(multi.channelAt(1), isNull);
      expect(primary.disposals, 0);
      expect(players[1].disposals, 1);
      expect(gate.activeStreams('provider'), 1);
    },
  );

  test(
    'video controller construction failure disposes the new player',
    () async {
      final multi = MultiViewController(
        resolve: (_) async => _firstStream,
        hasAccess: () async => true,
        providerStreamGate: gate,
        createPlayer: () {
          final player = _FakePlayer(operations);
          players.add(player);
          return Player(platformPlayer: player);
        },
        createVideoController: (_) => throw StateError('surface unavailable'),
      );
      addTearDown(multi.close);

      final result = await multi.open(0, _first);

      expect(result.status, MultiViewOpenStatus.failed);
      expect(players.single.disposals, 1);
      expect(gate.activeStreams('provider'), 0);
    },
  );

  test('repeat close keeps a reservation until disposal', () async {
    final multi = controller(
      resolve: (channel) async =>
          channel == _first ? _firstStream : _secondStream,
    );
    addTearDown(multi.close);
    await multi.open(0, _first);
    await multi.open(1, _second);
    final dispose = Completer<void>();
    players.last.disposalPending = dispose.future;
    final closing = multi.closeSlot(1);
    try {
      await multi.closeSlot(1);
      expect(gate.activeStreams('provider'), 2);
    } finally {
      dispose.complete();
      await closing;
    }
    expect(gate.activeStreams('provider'), 1);
  });

  test('library return has a deadline without releasing quota', () async {
    final multi = controller(resolve: (_) async => _firstStream);
    await multi.open(0, _first);
    final disposal = Completer<void>();
    players.single.disposalPending = disposal.future;
    try {
      expect(await multi.closeForLibraryReturn(), isFalse);
      expect(gate.activeStreams('provider'), 1);
    } finally {
      disposal.complete();
      await Future<void>.delayed(Duration.zero);
      multi.dispose();
    }
    expect(gate.activeStreams('provider'), 0);
  });

  test('an open timeout releases only the failed second reservation', () async {
    final owned = <_FakePlayer>[];
    final open = Completer<void>();
    final disposalStarted = Completer<void>();
    final disposal = Completer<void>();
    final multi = MultiViewController(
      resolve: (channel) async =>
          channel.id == _first.id ? _firstStream : _secondStream,
      hasAccess: () async => true,
      providerStreamGate: gate,
      openTimeout: Duration.zero,
      createPlayer: () {
        final player = _FakePlayer(operations);
        if (owned.isNotEmpty) {
          player.openPending = open.future;
          player.disposalStarted = disposalStarted;
          player.disposalPending = disposal.future;
        }
        owned.add(player);
        return Player(platformPlayer: player);
      },
      createVideoController: (_) => _FakeVideoController(),
      buildVideo: (_, _) => const SizedBox.shrink(),
    );
    addTearDown(multi.close);
    await multi.open(0, _first);

    final opening = multi.open(1, _second);
    try {
      await disposalStarted.future;
      expect(multi.opening, isTrue);
      open.complete();
      await Future<void>.delayed(Duration.zero);
      expect(gate.activeStreams('provider'), 2);
    } finally {
      disposal.complete();
    }
    final result = await opening;

    expect(result.status, MultiViewOpenStatus.timeout);
    expect(multi.channelAt(0), same(_first));
    expect(multi.channelAt(1), isNull);
    expect(multi.opening, isFalse);
    expect(owned.first.disposals, 0);
    expect(gate.activeStreams('provider'), 1);
  });

  test(
    'a broken audio frame leaves both streams open without resolving again',
    () async {
      var resolves = 0;
      final multi = controller(
        resolve: (channel) async {
          resolves++;
          return channel.id == _first.id ? _firstStream : _secondStream;
        },
      );
      addTearDown(multi.close);
      await multi.open(0, _first);
      await multi.open(1, _second);

      players[0].emitError('Error decoding audio.');
      await Future<void>.delayed(Duration.zero);

      expect(multi.channelAt(0), same(_first));
      expect(multi.channelAt(1), same(_second));
      expect(multi.errorAt(0), isNull);
      expect(multi.audioSlot, 0);
      expect(gate.activeStreams('provider'), 2);
      expect(resolves, 2);
    },
  );

  test(
    'seek warnings during live startup keep the first channel open',
    () async {
      final nativeOpen = Completer<void>();
      var resolves = 0;
      final multi = controller(
        resolve: (_) async {
          resolves++;
          return _firstStream;
        },
        configurePlayer: (player) => player.openPending = nativeOpen.future,
      );
      addTearDown(multi.close);

      final opening = multi.open(0, _first);
      await Future<void>.delayed(Duration.zero);
      final player = players.single;
      expect(player.opens, 1);
      player.emitError('Cannot seek in this stream.');
      player.emitError("You can force it with '--force-seekable=yes'.");
      await Future<void>.delayed(Duration.zero);
      nativeOpen.complete();

      expect((await opening).status, MultiViewOpenStatus.opened);
      expect(multi.channelAt(0), same(_first));
      expect(multi.errorAt(0), isNull);
      expect(gate.activeStreams('provider'), 1);
      expect(resolves, 1);
      expect(player.disposals, 0);
    },
  );

  test('buffering transitions notify the view for the active pane', () async {
    final multi = controller(
      resolve: (channel) async =>
          channel.id == _first.id ? _firstStream : _secondStream,
    );
    addTearDown(multi.close);
    await multi.open(0, _first);
    await multi.open(1, _second);
    var notifications = 0;
    multi.addListener(() => notifications++);

    players[1].emitBuffering(true);
    players[1].emitBuffering(true);
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 1);
    expect(multi.bufferingAt(0), isFalse);
    expect(multi.bufferingAt(1), isTrue);
    expect(players[0].opens, 1);
    expect(players[1].opens, 1);

    players[1].emitBuffering(false);
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 2);
    expect(multi.bufferingAt(1), isFalse);
    expect(gate.activeStreams('provider'), 2);
  });

  void step(FakeAsync clock, [int seconds = 0]) {
    clock.flushMicrotasks();
    final delay = Duration(seconds: seconds);
    now = now.add(delay);
    clock.elapse(delay);
  }

  test('two live interruptions queue and refresh one at a time', () {
    fakeAsync((clock) {
      final requests = <String>[];
      final multi = controller(
        resolve: (channel) async {
          requests.add(channel.id);
          return requests.where((id) => id == channel.id).length > 1
              ? StreamInfo(
                  url: 'https://provider.test/${channel.id}-fresh.m3u8',
                )
              : channel == _first
              ? _firstStream
              : _secondStream;
        },
      );
      unawaited(multi.open(0, _first));
      step(clock);
      unawaited(multi.open(1, _second));
      step(clock, 10);
      for (final player in players) {
        player.playedFor(const Duration(seconds: 10));
        player.emitCompleted();
      }
      step(clock);
      expect(multi.errorAt(0), isNull);
      expect(multi.errorAt(1), isNull);
      expect(requests, [_first.id, _second.id]);

      step(clock, 2);
      expect(requests, [_first.id, _second.id, _first.id]);
      expect(players[0].openedMedia?.uri, endsWith('/first-fresh.m3u8'));
      expect(players[1].opens, 1);

      step(clock, MultiViewController.openCooldown.inSeconds);
      expect(requests, [_first.id, _second.id, _first.id, _second.id]);
      expect(players[1].openedMedia?.uri, endsWith('/second-fresh.m3u8'));
      expect(multi.errorAt(1), isNull);
      unawaited(multi.close());
      step(clock);
    });
  });

  test('prolonged live buffering reconnects while VOD buffers alone', () {
    fakeAsync((clock) {
      final multi = controller(
        resolve: (_) async => _firstStream,
        resolveMedia: (_) async => _secondStream,
      );
      unawaited(multi.open(0, _first));
      step(clock);
      unawaited(multi.openMedia(1, _movie));
      step(clock);
      for (final player in players) {
        player.emitBuffering(true);
      }
      step(clock, 7);
      expect(players.map((p) => p.opens), [1, 1]);
      step(clock, 1);
      expect(players.map((p) => p.opens), [2, 1]);
      unawaited(multi.close());
      step(clock);
    });
  });

  test('a live EOF during the initial cooldown waits and retries', () {
    fakeAsync((clock) {
      var resolves = 0;
      final multi = controller(
        resolve: (_) async {
          resolves++;
          return _firstStream;
        },
      );
      unawaited(multi.open(0, _first));
      step(clock);
      players.single.emitCompleted();
      step(clock, 2);
      expect(players.single.opens, 1);
      expect(multi.reconnectingAt(0), isTrue);
      step(clock, 1);
      expect(players.single.opens, 2);
      expect(resolves, 2);
      expect(multi.errorAt(0), isNull);
      unawaited(multi.close());
      step(clock);
    });
  });

  test(
    'live recovery slows down after three attempts without asking for input',
    () async {
      final clock = FakeAsync();
      late MultiViewController multi;
      clock.run((clock) {
        multi = controller(
          resolve: (channel) async =>
              channel == _first ? _firstStream : _secondStream,
        );
        unawaited(multi.open(0, _first));
        step(clock);
        unawaited(multi.open(1, _second));
        step(clock);
        unawaited(multi.selectAudio(1));
        step(clock, 10);
        final player = players[1];
        for (final (index, seconds) in [2, 16, 24].indexed) {
          player.emitCompleted();
          player.emitCompleted();
          step(clock);
          expect(player.opens, index + 1);
          expect(multi.reconnectingAt(1), isTrue);
          step(clock, seconds);
          expect(player.opens, index + 2);
          expect(multi.audioSlot, 1);
        }
        player.emitCompleted();
        step(clock);
        expect(player.opens, 4);
        expect(multi.reconnectingAt(1), isTrue);
        expect(multi.errorAt(1), isNull);
        step(clock, 59);
        expect(player.opens, 4);
        step(clock, 1);
        expect(player.opens, 5);
        player.emitCompleted();
        step(clock, 59);
        expect(player.opens, 5);
        expect(players.first.opens, 1);
      });
      await Future<void>.delayed(Duration.zero);
      clock.run((clock) {
        step(clock);
        expect(gate.activeStreams('provider'), 2);
        unawaited(multi.close());
        step(clock);
      });
    },
  );

  test('steady playback replenishes the live retry budget', () {
    fakeAsync((clock) {
      DiagnosticsLog.instance.clear();
      final multi = controller(resolve: (_) async => _firstStream);
      unawaited(multi.open(0, _first));
      step(clock, 10);
      final player = players.single;
      player.emitCompleted();
      step(clock, 2);
      for (var second = 1; second <= 32; second++) {
        player.playedFor(Duration(seconds: second));
        step(clock, 1);
      }
      player.emitCompleted();
      step(clock, 2);
      expect(player.opens, 3);
      expect(
        DiagnosticsLog.instance.entries.last.message,
        contains('attempt=1'),
      );
      unawaited(multi.close());
      step(clock);
    });
  });

  test('closing a pane cancels its pending live reload', () {
    fakeAsync((clock) {
      var resolves = 0;
      final multi = controller(
        resolve: (_) async {
          resolves++;
          return _firstStream;
        },
      );
      unawaited(multi.open(0, _first));
      step(clock);
      players.single.emitCompleted();
      step(clock);
      unawaited(multi.closeSlot(0));
      step(clock, 30);
      expect(resolves, 1);
      expect(multi.channelAt(0), isNull);
      unawaited(multi.close());
      step(clock);
    });
  });

  test('a timed-out live reconnect blocks opens until it settles', () async {
    final clock = FakeAsync();
    late MultiViewController multi;
    final pending = Completer<void>();
    clock.run((clock) {
      multi = controller(
        resolve: (_) async => _firstStream,
        openTimeout: const Duration(milliseconds: 25),
      );
      unawaited(multi.open(0, _first));
      step(clock, 10);
      final player = players.single;
      player.openPending = pending.future;
      player.emitCompleted();
      step(clock, 3);

      expect(multi.errorAt(0), MultiViewOpenStatus.interrupted);
      MultiViewOpenStatus? status;
      unawaited(multi.open(1, _second).then((value) => status = value.status));
      step(clock);
      expect(status, MultiViewOpenStatus.busy);
      pending.complete();
    });
    await Future<void>.delayed(Duration.zero);
    clock.run((clock) {
      step(clock);
      MultiViewOpenStatus? status;
      unawaited(multi.open(1, _second).then((value) => status = value.status));
      step(clock);
      expect(status, MultiViewOpenStatus.opened);
      unawaited(multi.close());
      step(clock);
    });
  });

  test('a provider refusal cancels the queued live retry', () {
    fakeAsync((clock) {
      var resolves = 0;
      final multi = controller(
        resolve: (_) async {
          resolves++;
          return const StreamInfo(url: 'https://recovery-refusal.test/live');
        },
      );
      unawaited(multi.open(0, _first));
      step(clock);
      players.single.emitCompleted();
      step(clock);
      players.single.emitError('HTTP error 429');
      step(clock, 60);
      expect(multi.errorAt(0), MultiViewOpenStatus.providerRefused);
      expect(multi.providerRetryAt(0), isNotNull);
      expect(resolves, 1);
      unawaited(multi.close());
      step(clock);
    });
  });

  test('a transport error and EOF coalesce into one live reload', () {
    fakeAsync((clock) {
      final multi = controller(resolve: (_) async => _firstStream);
      unawaited(multi.open(0, _first));
      step(clock, 10);
      final player = players.single;
      player.emitError('tcp: Connection reset by peer');
      player.emitCompleted();
      step(clock, 2);
      expect(player.opens, 2);
      expect(multi.channelAt(0), same(_first));
      expect(gate.activeStreams('provider'), 1);
      unawaited(multi.close());
      step(clock);
    });
  });
  test(
    'unclassified errors stay terminal and diagnostics omit stream URLs',
    () async {
      final multi = controller(resolve: (_) async => _firstStream);
      addTearDown(multi.close);
      await multi.open(0, _first);
      final player = players.single;
      now = now.add(const Duration(seconds: 10));
      player.playedFor(const Duration(seconds: 10));
      player.emitError(
        'tcp: HTTP error 500 playing https://upstream.test/secret',
      );
      await Future<void>.delayed(Duration.zero);

      expect(player.opens, 1);
      expect(multi.errorAt(0), MultiViewOpenStatus.interrupted);
      expect(
        DiagnosticsLog.instance.entries.map((entry) => entry.message),
        contains(
          'pane=1 terminal player error: tcp: HTTP error 500 playing [URL]',
        ),
      );
      expect(
        DiagnosticsLog.instance.asText(),
        isNot(contains('upstream.test')),
      );
    },
  );

  test('a completion signal before opening does not close the slot', () async {
    final volume = Completer<void>();
    final multi = controller(
      resolve: (_) async => _firstStream,
      configurePlayer: (player) => player.volumePending = volume.future,
    );
    addTearDown(multi.close);
    final opening = multi.open(0, _first);
    await Future<void>.delayed(Duration.zero);
    expect(players.single.openedMedia, isNull);

    players.single.emitCompleted();
    await Future<void>.delayed(Duration.zero);
    volume.complete();

    expect((await opening).opened, isTrue);
    expect(multi.channelAt(0), same(_first));
    expect(multi.errorAt(0), isNull);
  });

  test(
    'provider error after opening closes only the failed secondary player',
    () async {
      final multi = controller(
        resolve: (channel) async =>
            channel.id == _first.id ? _firstStream : _secondStream,
      );
      addTearDown(multi.close);
      await multi.open(0, _first);
      await multi.open(1, _second);

      now = now.add(const Duration(seconds: 10));
      players[1].playedFor(const Duration(seconds: 10));
      players[1].emitError('HTTP error 403');
      players[1].emitCompleted();
      await Future<void>.delayed(Duration.zero);

      expect(multi.channelAt(0), same(_first));
      expect(multi.channelAt(1), isNull);
      expect(players[0].disposals, 0);
      expect(players[1].disposals, 1);
      expect(players[1].opens, 1);
      expect(gate.activeStreams('provider'), 1);
      expect(multi.errorAt(1), MultiViewOpenStatus.providerRefused);
    },
  );

  test(
    'close waits for an in-flight slot disposal before releasing it',
    () async {
      final multi = controller(
        resolve: (channel) async =>
            channel.id == _first.id ? _firstStream : _secondStream,
      );
      addTearDown(multi.close);
      await multi.open(0, _first);
      await multi.open(1, _second);
      final disposal = Completer<void>();
      players[1].disposalPending = disposal.future;
      now = now.add(const Duration(seconds: 4));

      final replacement = multi.open(1, _third);
      await Future<void>.delayed(Duration.zero);
      var closeFinished = false;
      final closing = multi.close().then((_) => closeFinished = true);
      await Future<void>.delayed(Duration.zero);

      expect(closeFinished, isFalse);
      expect(gate.activeStreams('provider'), 1);
      disposal.complete();
      await closing;
      expect((await replacement).status, MultiViewOpenStatus.cancelled);
      expect(gate.activeStreams('provider'), 0);
    },
  );
}

class _FakeVideoController implements VideoController {
  @override
  final platform = Completer<PlatformVideoController>();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer extends PlatformPlayer {
  _FakePlayer(this.operations)
    : super(configuration: const PlayerConfiguration());

  final List<String> operations;
  int disposals = 0;
  int opens = 0;
  Media? openedMedia;
  Object? openFailure;
  Future<void>? openPending;
  Future<void>? volumePending;
  Future<void>? disposalPending;
  Completer<void>? disposalStarted;

  void emitError(String message) => errorController.add(message);

  void emitCompleted([bool completed = true]) =>
      completedController.add(completed);

  void emitBuffering(bool value) {
    state = state.copyWith(buffering: value);
    bufferingController.add(value);
  }

  void playedFor(Duration position) {
    state = state.copyWith(position: position, playing: true);
    positionController.add(position);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opens++;
    state = state.copyWith(position: Duration.zero);
    emitCompleted(false);
    if (playable is Media) openedMedia = playable;
    final pending = openPending;
    if (pending != null) return pending;
    final failure = openFailure;
    if (failure != null) throw failure;
  }

  @override
  Future<void> setVolume(double volume) async {
    operations.add('volume:$volume');
    await volumePending;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {
    disposals++;
    disposalStarted?.complete();
    await disposalPending;
    await super.dispose();
  }
}
