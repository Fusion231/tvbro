import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/local_profile_store.dart';
import 'package:iptvs/data/provider_stream_gate.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/downloads/vod_downloads.dart';
import 'package:iptvs/player/player_screen.dart';
import 'package:iptvs/screens/downloads_screen.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/sources/source_config.dart';
import 'package:iptvs/widgets/focusable_card.dart';

import 'support/download_access.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previous = HttpOverrides.current;
  HttpOverrides.global = null;
  tearDownAll(() => HttpOverrides.global = previous);
  late Directory root;
  late AppDatabase db;
  late LibraryRepository repo;
  late HttpServer provider;
  late StreamController<bool> wifi;
  late SourceStore store;
  late VodDownloads queue;
  late DownloadAccess access;
  final payload = Uint8List(8192)
    ..setAll(0, [0, 0, 0, 24, ...'ftypisom'.codeUnits])
    ..setAll(24, [
      0,
      0,
      0,
      8,
      ...'moov'.codeUnits,
      0,
      0,
      0,
      0,
      ...'mdat'.codeUnits,
    ]);
  final requests = <String>[];
  Completer<void>? firstRequest;
  Completer<void>? hold;

  Future<void> start() async {
    queue = VodDownloads(wifi: wifi.stream, supporterAccess: access);
    await queue.initialize(db, store);
  }

  MediaItem media(String id, {String? season}) => MediaItem(
    id: season == null ? id : 'm3u-channel:$id',
    title: 'Title $id',
    kind: season == null ? ContentKind.movie : ContentKind.episode,
    parentId: season,
    extra: {
      'url': 'http://127.0.0.1:${provider.port}/$id.mp4?token=private-token',
    },
  );

  Future<void> untilStatus(VodStatus status) {
    final done = Completer<void>();
    void check() {
      if (queue.items.isNotEmpty &&
          queue.items.every((item) => item.status == status)) {
        queue.removeListener(check);
        done.complete();
      } else if (queue.items.any(
        (item) =>
            item.status == VodStatus.failed ||
            (status == VodStatus.failed && item.status == VodStatus.ready),
      )) {
        queue.removeListener(check);
        done.completeError(
          StateError('Download failed: ${queue.items.map((e) => e.error)}'),
        );
      }
    }

    queue.addListener(check);
    check();
    return done.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        throw StateError(
          'Expected $status, got ${queue.items.map((e) => (e.status, e.error))}',
        );
      },
    );
  }

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    access = DownloadAccess();
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('tvbro-vod-');
    db = await AppDatabase.openAt('${root.path}/library.db');
    const config = SourceConfig(
      id: 'source',
      kind: SourceKind.m3u,
      label: 'Local',
      fields: {'playlistUrl': 'https://example.test/playlist'},
    );
    store = SourceStore();
    await store.save(config);
    repo = LibraryRepository(source: config.build(), db: db);
    wifi = StreamController<bool>.broadcast(sync: true);
    requests.clear();
    hold = firstRequest = null;
    provider = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    provider.listen((request) async {
      requests.add(request.uri.path);
      final response = request.response..bufferOutput = false;
      response.headers.contentType = ContentType('video', 'mp4');
      response.contentLength = payload.length;
      try {
        response.add(payload.sublist(0, 2048));
        await response.flush();
        if (requests.length == 1 && hold != null) {
          firstRequest!.complete();
          await hold!.future;
        }
        response.add(payload.sublist(2048));
        await response.close();
      } on IOException {
        // Pausing aborts the provider connection.
      }
    });
    await start();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    if (hold != null && !hold!.isCompleted) hold!.complete();
    await queue.close();
    await wifi.close();
    await provider.close(force: true);
    await repo.source.dispose();
    await db.close();
    await root.delete(recursive: true);
  });

  test('free access cannot probe files or add them to the queue', () async {
    access.active = false;
    final items = [media('movie')];
    await expectLater(
      queue.options(repo, [items]).drain<void>(),
      throwsStateError,
    );
    await expectLater(queue.enqueue(repo, items), throwsStateError);
    await expectLater(queue.setWifiOnly(true), throwsStateError);
    expect(queue.items, isEmpty);
    expect(queue.wifiOnly, isFalse);
    expect(requests, isEmpty);
  });

  test('queued episodes stay paused after Premium expires offline', () async {
    await queue.setWifiOnly(true);
    await queue.enqueue(repo, [
      media('one', season: 's1'),
      media('two', season: 's1'),
    ]);
    await queue.close();
    access.active = false;
    await start();
    wifi.add(true);
    await untilStatus(VodStatus.paused);
    await expectLater(queue.resume(queue.items.first), throwsStateError);
    expect(requests, isEmpty);
    expect(queue.items, hasLength(2));
  });

  test('quality check is sequential, cached privately, and counts only missing episodes', () async {
    final first = media('one', season: 's1');
    final last = media('two', season: 's1');
    final season = [first, last];
    final result = await queue.options(repo, [season]).toList();
    expect(result.first.single.bytes, isNull);
    expect(result.last.single.bytes, 2 * payload.length);
    expect(result.last.single.knownCount, 2);
    expect(requests, ['/one.mp4', '/two.mp4']);
    expect(queue.items, isEmpty);
    await queue.setWifiOnly(true);
    await queue.enqueue(repo, [first]);
    await queue.close();
    await start();
    expect(queue.remaining(repo, season).single.id, last.id);
    final cached = await queue.options(repo, [[last]]).last;
    expect(cached.single.bytes, payload.length);
    final other = await queue.options(repo, [[media('uncached')]]).last;
    expect(other.single.bytes, isNull);
    expect(requests, hasLength(2));
    final index = root.listSync(recursive: true).whereType<File>()
        .singleWhere((f) => f.path.endsWith('downloads.json'));
    expect(await index.readAsString(), isNot(contains('private-token')));
    await const LocalProfileStore().setActive('second');
    await queue.initialize(db, store);
    expect((await queue.options(repo, [[last]]).first).single.bytes, isNull);
  });

  test('a download can start and resume while the only stream is in use', () async {
    final gate = ProviderStreamGate.instance;
    final viewer = Object();
    final stream = await repo.resolveMedia(media('playing'));
    gate.reserve(stream, owner: viewer);
    addTearDown(() => gate.release(viewer));

    await queue.enqueue(repo, [media('movie')]);
    await untilStatus(VodStatus.ready);
    await queue.setWifiOnly(true);
    final episode = media('episode', season: 's1');
    await queue.enqueue(repo, [episode]);
    final job = queue.forItem(repo, episode)!;
    await queue.pause(job);
    await queue.setWifiOnly(false);
    await queue.resume(job);
    await untilStatus(VodStatus.ready);

    expect(requests, ['/movie.mp4', '/episode.mp4']);
    expect(gate.activeStreams(stream.providerAccount!.id), 1);
  });

  test('a saved stream-limit failure stays retryable without the old warning', () async {
    final film = media('movie');
    await db.replaceMediaLibrary('source', ContentKind.movie, [], [film]);
    await queue.setWifiOnly(true);
    await queue.enqueue(repo, [film]);
    queue.items.single
      ..status = VodStatus.failed
      ..error = 'Stop another stream and retry the download.';
    await queue.setWifiOnly(false);
    await queue.close();
    await start();

    final saved = queue.items.single;
    expect(saved.status, VodStatus.failed);
    expect(saved.error, isNull);
    await queue.resume(saved);
    await untilStatus(VodStatus.ready);
    expect(requests, ['/movie.mp4']);
  });

  test('cancelling inspection releases the provider slot for a download', () async {
    hold = Completer<void>();
    firstRequest = Completer<void>();
    final film = media('film');
    final inspecting = queue.options(repo, [[film]]).drain<void>();
    await firstRequest!.future.timeout(const Duration(seconds: 10));
    queue.cancelInspection();
    await queue.enqueue(repo, [film]);
    await untilStatus(VodStatus.ready);
    await inspecting;
    expect(requests, hasLength(2));
  });

  test(
    'download survives cold offline launch, is private and can be removed',
    () async {
      final completion = queue.completed.first;
      expect(await queue.enqueue(repo, [media('movie')]), 1);
      await untilStatus(VodStatus.ready);
      expect(await completion, same(queue.forItem(repo, media('movie'))));
      expect(queue.forItem(repo, media('other')), isNull);
      await queue.close();
      await provider.close(force: true);
      access.active = false;
      await start();
      final ready = queue.items.single;
      expect(ready.status, VodStatus.ready);
      expect(ready.bytes, payload.length);
      final local = await queue.playback(ready);
      final client = HttpClient();
      try {
        final response = await (await client.getUrl(
          Uri.parse(local.stream.url),
        )).close();
        expect(await response.expand((b) => b).toList(), payload);
      } finally {
        client.close(force: true);
        await local.close();
      }
      expect(requests, ['/movie.mp4']);
      final files = Directory('${root.path}/vod')
          .listSync(recursive: true)
          .whereType<File>();
      for (final file in files.where((f) => f.path.endsWith('.json'))) {
        expect(await file.readAsString(), isNot(contains('private-token')));
      }
      const profiles = LocalProfileStore();
      await profiles.setActive('another');
      await expectLater(queue.playback(ready), throwsStateError);
      await expectLater(queue.watchState(ready), throwsStateError);
      await queue.initialize(db, store);
      expect(queue.items, isEmpty);
      await expectLater(queue.playback(ready), throwsA(anything));
      await profiles.setActive(null);
      await queue.initialize(db, store);
      await queue.delete(queue.items.single);
      expect(queue.items, isEmpty);
      expect(
        files.where((f) => f.path.endsWith('.mp4') && f.existsSync()),
        isEmpty,
      );
    },
  );

  testWidgets('a downloaded movie resumes after a cold offline launch', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await queue.enqueue(repo, [media('movie')]);
      await untilStatus(VodStatus.ready);
      await provider.close(force: true);
    });

    Future<PlaybackContext?> openMovie() async {
      final observer = _PlayerRoute();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [observer],
          home: DownloadsScreen(service: queue),
        ),
      );
      final card = tester.widget<FocusableCard>(find.byType(FocusableCard));
      final playback = await tester.runAsync(() async {
        card.onTap();
        final route = await observer.opened.future.timeout(
          const Duration(seconds: 5),
        );
        final screen =
            route.builder(observer.navigator!.context) as PlayerScreen;
        final ended = queue.playbackEnded.first;
        observer.navigator!.removeRoute(route);
        expect(
          await ended.timeout(const Duration(seconds: 5)),
          same(queue.items.single),
        );
        return screen.playback;
      });
      await tester.pumpAndSettle();
      expect(find.text('Could not play this download.'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      return playback;
    }

    final first = await openMovie();
    expect(first, isNotNull);
    expect(first!.resumeFrom, isNull);
    await tester.runAsync(() async {
      await persistNativePlaybackProgress(first, {
        'nativeOpenId': 1,
        'positionMs': 75000,
        'durationMs': 600000,
      }, nativeOpenId: 1);
      await queue.close();
      await db.close();
      db = await AppDatabase.openAt('${root.path}/library.db');
      await start();
    });
    final next = await openMovie();
    expect(next?.resumeFrom, const Duration(seconds: 75));
    await tester.runAsync(() async {
      expect(
        (await db.readPlaybackPosition('source', ContentKind.movie, 'movie'))
            ?.position,
        const Duration(seconds: 75),
      );
      await persistNativePlaybackProgress(next, {
        'nativeOpenId': 2,
        'positionMs': 599000,
        'durationMs': 600000,
      }, nativeOpenId: 2);
      expect((await queue.watchState(queue.items.single)).resume, isNull);
    });
    expect(requests, ['/movie.mp4']);
    debugDefaultTargetPlatformOverride = null;
  });

  test('a replaced source cannot supply progress to an old episode', () async {
    final episode = media('one', season: 's1');
    await queue.enqueue(repo, [episode]);
    await untilStatus(VodStatus.ready);
    final job = queue.items.single;
    await db.savePlaybackPosition(
      'source',
      ContentKind.episode,
      episode.id,
      position: const Duration(minutes: 8),
      duration: const Duration(minutes: 40),
    );
    expect(
      (await queue.watchState(job)).resume?.position,
      const Duration(minutes: 8),
    );
    await store.save((await store.list()).single.copyWith(
      fields: {'playlistUrl': 'https://example.test/other'},
    ));
    final state = await queue.watchState(job);
    expect(state.resume, isNull);
    expect(state.sourceId, isNot('source'));
  });

  test('removing one local profile frees only its own media', () async {
    const profiles = LocalProfileStore();
    await profiles.setActive('first');
    await queue.initialize(db, store);
    await queue.enqueue(repo, [media('episode')]);
    await untilStatus(VodStatus.ready);
    await profiles.setActive('second');
    await queue.initialize(db, store);
    await queue.enqueue(repo, [media('movie')]);
    await untilStatus(VodStatus.ready);
    await queue.removeProfile(db, 'first');
    expect(queue.items.single.item.title, 'Title movie');
    final files = root.listSync(recursive: true).whereType<File>();
    expect(files.where((f) => f.path.endsWith('.mp4')), hasLength(1));
    await profiles.setActive('first');
    await queue.initialize(db, store);
    expect(queue.items, isEmpty);
  });

  test(
    'Wi-Fi gate, user pause and season de-duplication survive a restart',
    () async {
      await queue.setWifiOnly(true);
      final first = media(
        '01',
        season: 's1',
      ).copyWith(backdrop: 'https://example.test/one.jpg?token=private-token');
      final second = media('02', season: 's1');
      final third = media('01', season: 's2');
      await db.replaceMediaLibrary(
        'source',
        ContentKind.series,
        [],
        [],
        completeCatalog: true,
        refreshSeriesChildren: true,
        seriesChildren: {
          's1': [first, second],
          's2': [third],
        },
      );
      expect(
        await queue.enqueue(repo, [
          first,
          first,
          second,
          third,
        ], seriesTitle: 'Series'),
        3,
      );
      await untilStatus(VodStatus.waitingForWifi);
      expect(requests, isEmpty);
      for (final item in queue.items) {
        await queue.pause(item);
      }
      await queue.close();
      await start();
      expect(queue.wifiOnly, isTrue);
      expect(
        (await queue.artworkFor(queue.items.first))?.backdrop,
        first.backdrop,
      );
      final index = root
          .listSync(recursive: true)
          .whereType<File>()
          .singleWhere((f) => f.path.endsWith('downloads.json'));
      expect(await index.readAsString(), isNot(contains('private-token')));
      wifi.add(true);
      expect(queue.items.every((e) => e.status == VodStatus.paused), isTrue);
      for (final item in queue.items) {
        await queue.resume(item);
      }
      await untilStatus(VodStatus.ready);
      expect(requests, ['/01.mp4', '/02.mp4', '/01.mp4']);
      expect(await queue.enqueue(repo, [first, second]), 0);
    },
  );

  test(
    'replacing a playlist never resolves pending items against the new account',
    () async {
      await queue.setWifiOnly(true);
      await queue.enqueue(repo, [media('old')]);
      const newConfig = SourceConfig(
        id: 'source',
        kind: SourceKind.m3u,
        label: 'Replacement',
        fields: {'playlistUrl': 'https://example.test/other'},
      );
      await store.save(newConfig);
      wifi.add(true);
      await untilStatus(VodStatus.failed);
      expect(requests, isEmpty);
      final other = LibraryRepository(source: newConfig.build(), db: db);
      expect(await queue.enqueue(other, [media('old')]), 1);
      await other.source.dispose();
    },
  );

  test('losing Wi-Fi interrupts an active transfer and never publishes a partial item', () async {
    hold = Completer<void>();
    firstRequest = Completer<void>();
    await queue.setWifiOnly(true);
    wifi.add(true);
    await queue.enqueue(repo, [media('film')]);
    await firstRequest!.future.timeout(const Duration(seconds: 10));
    wifi.add(false);
    await untilStatus(VodStatus.waitingForWifi);
    await queue.pause(queue.items.single);
    hold!.complete();
    wifi.add(true);
    expect(queue.items.single.status, VodStatus.paused);
    await queue.resume(queue.items.single);
    await untilStatus(VodStatus.ready);
    expect(requests, hasLength(2));
  });
}

// Inspect the pushed screen before Flutter starts a native video decoder.
class _PlayerRoute extends NavigatorObserver {
  late final opened = Completer<MaterialPageRoute<void>>();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && route is MaterialPageRoute<void>) {
      opened.complete(route);
    }
  }
}
