import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/secret_locator_vault.dart';
import 'package:iptvs/sources/m3u_source.dart';
import 'package:iptvs/sources/source.dart';

// A cached playback locator must not need another channel/catalogue query.
class _ResolveOnlyDatabase implements AppDatabase {
  _ResolveOnlyDatabase(this.delegate);
  final AppDatabase delegate;

  @override
  Future<Channel> revealChannel(Channel channel) =>
      delegate.revealChannel(channel);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected database operation during M3U playback');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test('a credentialed M3U movie can open one matching Xtream detail record', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final requests = <Uri>[];
    server.listen((request) async {
      requests.add(request.uri);
      if (request.uri.queryParameters['vod_id'] == '42') {
        request.response.write('{"info":{"plot":"Opis od dostawcy.","rating":"7,7"}}');
      } else if (request.uri.queryParameters['vod_id'] == '44') {
        request.response.write('{}');
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    final source = M3uSource(
      sourceId: 'mixed',
      playlistUrl: '$base/panel/get.php?username=user&password=test',
    );
    addTearDown(source.dispose);
    MediaItem film(String path) => MediaItem(
      id:'m3u-stable-id', title:'A film', kind:ContentKind.movie,
      extra:{'url':'$base/panel/movie/$path'},
    );

    final details = await source.mediaDetails(film('user/test/42.mp4'));
    expect(details.id, 'm3u-stable-id');
    expect(details.description, 'Opis od dostawcy.');
    expect(requests.single.path, '/panel/player_api.php');
    expect(requests.single.queryParameters['action'], 'get_vod_info');
    expect(requests.single.queryParameters['vod_id'], '42');
    final foreign = film('different/test/42.mp4');
    expect(await source.mediaDetails(foreign), same(foreign));
    expect(requests, hasLength(1));
    final missing = film('user/test/43.mp4');
    expect(await source.mediaDetails(missing), same(missing));
    expect(requests, hasLength(2));
    final empty = await source.mediaDetails(film('user/test/44.mp4'));
    expect(empty.id, 'm3u-stable-id');
    expect(empty.extra['details'], isEmpty);
    expect(requests, hasLength(3));
  });


  test(
    'cached M3U playback reveals one locator without fetching a playlist',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final directory = await Directory.systemTemp.createTemp('m3u_playback_');
      final db = await AppDatabase.openAt('${directory.path}/library.db');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <Uri>[];
      server.listen((request) async {
        requests.add(request.uri);
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
      });
      final source = M3uSource(
        sourceId: 'playlist',
        playlistUrl: 'http://127.0.0.1:${server.port}/unavailable.m3u',
        userAgent: 'M3U fixture',
      );
      try {
        const channel = Channel(
          id: 'episode',
          name: 'Series S01E01',
          categoryId: 'Series',
          extra: {'url': 'https://example.test/episode.mp4'},
        );
        await db.replaceLibrary(source.id, source.name, const [], [channel]);
        final cached = (await db.readChannel(source.id, channel.id))!;
        expect(hasSealedLocator(cached.extra), isTrue);
        final before = db.vault.decryptCount;
        final repo = LibraryRepository(
          source: source,
          db: _ResolveOnlyDatabase(db),
        );

        final stream = await repo.resolve(cached);
        expect(stream.url, channel.extra['url']);
        expect(stream.headers, {'User-Agent': 'M3U fixture'});
        expect(db.vault.decryptCount, before + 1);
        expect(requests, isEmpty);
      } finally {
        await source.dispose();
        await server.close(force: true);
        await db.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
