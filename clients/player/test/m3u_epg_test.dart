import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/sources/epg_mapping.dart';
import 'package:iptvs/sources/m3u_source.dart';
import 'package:iptvs/sources/source.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});
  // This suite uses only its own loopback server, not widget HTTP mocks.
  HttpOverrides.global = null;

  late _GuideServer server;

  setUp(() async => server = await _GuideServer.start());
  tearDown(() => server.close());

  test('selected M3U channel uses only a matching Xtream stream locator', () async {
    final source = M3uSource(sourceId:'m3u',playlistUrl:server.credentialPlaylistUrl);
    addTearDown(source.dispose);
    final origin = Uri.parse(server.credentialPlaylistUrl).origin;
    Channel channel(String url) => Channel(id:'opaque',name:'Channel',extra:{'url':url});

    expect(await source.epgForSelectedChannel(channel('$origin/live/foreign/pass/42.ts')),isEmpty);
    expect(await source.epgForSelectedChannel(channel('https://foreign.invalid/live/user/pass/42.ts')),isEmpty);
    expect(server.requestPaths,isEmpty);
    final rows = await source.epgForSelectedChannel(channel('$origin/user/pass/42.ts'));
    expect(rows.single.channelId,'opaque');
    expect(rows.single.title,'Short guide');
    expect(server.requestPaths,['/player_api.php']);
    expect(server.shortGuideId,'42');
  });

  test('provider aliases extend short schedules without stealing other rows', () async {
    server.guideBody =
        '<tv>'
        '<channel id="TVP 1"><display-name>PL| AXN SPIN FHD</display-name></channel>'
        '<channel id="TVP 2"><display-name>PL| TVP 2 HD (NA)</display-name></channel>'
        '<channel id="TVP Kultura"><display-name>PL| TVP KULTURA HD (NA)</display-name></channel>'
        '<channel id="Kids"><display-name>PL| Kids HD</display-name></channel>'
        '<channel id="Kids"><display-name>BG| Kids HD</display-name></channel>'
        '<channel id="Film 2"><display-name>PL| Film 2</display-name></channel>'
        '<channel id="Film2"><display-name>PL| Film 2 HD</display-name></channel>'
        '<programme channel="TVP 1" start="20261212165000 +0100" stop="20261212173500 +0100"><title>Overlap</title></programme>'
        '<programme channel="TVP 1" start="20261212173500 +0100" stop="20261213001000 +0100"><title>Evening</title></programme>'
        '<programme channel="TVP 1" start="20261212182000 +0100" stop="20261212184000 +0100"><title>Duplicate</title></programme>'
        '<programme channel="Film 2" start="20261212173500 +0100" stop="20261213001000 +0100"><title>Ambiguous</title></programme>'
        '<programme channel="TVP 2" start="20261212171500 +0100" stop="20261213001000 +0100"><title>Two</title></programme>'
        '<programme channel="TVP Kultura" start="20261212171500 +0100" stop="20261213001000 +0100"><title>Culture</title></programme>'
        '<programme channel="Kids" start="20261212171500 +0100" stop="20261213001000 +0100"><title>Other region</title></programme>'
        '<programme channel="TVP1.pl" start="20261212170000 +0100" stop="20261212173500 +0100"><title>News</title></programme>'
        '</tv>';
    final source = M3uSource(
      sourceId: 'variants',
      playlistUrl: server.playlistUrl,
      epgUrl: server.guideUrl,
    );
    addTearDown(source.dispose);
    final channels = parseM3uPlaylist(
      '#EXTM3U\n'
      '#EXTINF:-1 tvg-id="TVP1.pl",PL| TVP 1 FHD\nhttp://test/1\n'
      '#EXTINF:-1,PL| TVP 1 HD\nhttp://test/2\n'
      '#EXTINF:-1 tvg-id="TVP 1",PL| AXN SPIN FHD\nhttp://test/3\n'
      '#EXTINF:-1,PL| AXN SPIN HD\nhttp://test/4\n'
      '#EXTINF:-1 tvg-id="TVP2.pl",PL-VIP| TVP 2 RAW\nhttp://test/5\n'
      '#EXTINF:-1,PL| TVP KULTURA HD\nhttp://test/6\n'
      '#EXTINF:-1,PL| Kids HD\nhttp://test/7\n'
      '#EXTINF:-1,PL| Film 2 HD\nhttp://test/film\n'
      '#EXTINF:-1,PL| TVP 1 HD (NA)\nhttp://test/8\n',
    ).channels;
    source.epgMapping.begin([
      EpgChannelOverride(
        channelId: channels.last.id,
        guideId: epgGuideId(source.id, server.guideUrl),
        guideChannelId: 'TVP1.pl',
      ),
    ]);

    final rows = await source.epg(channels);
    expect([
      for (final c in channels)
        rows.where((p) => p.channelId == c.id).map((p) => p.title).toList(),
    ], [
      ['News', 'Evening'],
      ['News', 'Evening'],
      [],
      [],
      ['Two'],
      ['Culture'],
      [],
      [],
      ['News'],
    ]);
    expect(server.guideRequests, 1);
  });

  for (final batched in [false, true]) {
    test('one additional guide without a primary matches channel names '
        '(${batched ? 'batched' : 'unbatched'})', () async {
      server.headerGuide = false;
      server.playlistTvgId = 'provider-specific';
      final source = M3uSource(
        sourceId: 'm3u',
        playlistUrl: server.playlistUrl,
        extraEpgUrls: [server.guideUrl, server.guideUrl],
      );
      addTearDown(source.dispose);
      final channels = await source.channels();

      final programmes = batched
          ? (await source.epgBatched(channels)!.toList())
                .expand((batch) => batch)
                .toList()
          : await source.epg(channels);

      expect(programmes.single.channelId, channels.single.id);
      expect(programmes.single.title, 'First guide');
      expect(server.guideRequests, 1);
    });
  }

  test('a header primary retains exact tvg-id matching', () async {
    server.playlistTvgId = 'provider-specific';
    final source = M3uSource(sourceId: 'm3u', playlistUrl: server.playlistUrl);
    addTearDown(source.dispose);

    expect(await source.epg(await source.channels()), isEmpty);
    expect(server.guideRequests, 1);
  });

  for (final primary in [true, false]) {
    test('a ${primary ? 'primary' : 'supplemental'} guide prefers a unique '
        'tvg-name after the exact ID', () async {
      server.headerGuide = primary;
      server.guideId = 'display.pl';
      server.guideName = 'PL| Display';
      server.playlistTvgId = server.guideId;
      server.guideVariants = {
        'alias': 'Provider Alias',
        'ambiguous-a': 'Shared Alias',
        'ambiguous-b': 'Shared Alias',
      };
      server.playlistVariants =
          '#EXTINF:-1 tvg-id="obsolete" tvg-name="provider_alias",PL| Display\n'
          'http://stream.example.invalid/two.ts\n'
          '#EXTINF:-1 tvg-id="display.pl" tvg-name="Provider Alias",Exact\n'
          'http://stream.example.invalid/three.ts\n'
          '#EXTINF:-1 tvg-name="Shared Alias",PL| Display\n'
          'http://stream.example.invalid/four.ts\n';
      final source = M3uSource(
        sourceId: 'aliases',
        playlistUrl: server.playlistUrl,
        extraEpgUrls: primary ? const [] : [server.guideUrl],
      );
      addTearDown(source.dispose);
      final channels = await source.channels();

      final programmes = await source.epg(channels);

      expect(
        programmes.map((p) => (p.channelId, p.title)),
        unorderedEquals([
          (channels[0].id, 'First guide'),
          (channels[1].id, 'Provider Alias'),
          (channels[2].id, 'First guide'),
        ]),
      );
    });
  }

  test('tvg-shift defaults to the header and can be overridden per channel', () async {
    server.playlistHeader = 'url-tvg="${server.guideUrl}" tvg-shift="+2"';
    server.playlistVariants =
        '#EXTINF:-1 tvg-id="guide-one" tvg-shift="-1.5",Decimal hours\n'
        'http://stream.example.invalid/two.ts\n'
        '#EXTINF:-1 tvg-id="guide-one" tvg-shift="0",Zero override\n'
        'http://stream.example.invalid/three.ts\n'
        '#EXTINF:-1 tvg-id="guide-one" tvg-shift="NaN",Invalid override\n'
        'http://stream.example.invalid/four.ts\n'
        '#EXTINF:-1 tvg-id="guide-one" tvg-shift="5400",Seconds\n'
        'http://stream.example.invalid/five.ts\n';
    final source = M3uSource(sourceId: 'shifts', playlistUrl: server.playlistUrl);
    addTearDown(source.dispose);
    final channels = await source.channels();
    final xmltvStart = server.now.subtract(const Duration(hours: 1));
    final xmltvStop = server.now.add(const Duration(hours: 1));
    final offsets = [120, -90, 0, 120, 90];

    final programmes = await source.epg(channels);

    expect(
      programmes.map((p) => (
        p.channelId,
        p.start.millisecondsSinceEpoch ~/ 1000,
        p.stop.millisecondsSinceEpoch ~/ 1000,
      )),
      unorderedEquals([
        for (var i = 0; i < channels.length; i++)
          (
            channels[i].id,
            xmltvStart.millisecondsSinceEpoch ~/ 1000 + offsets[i] * 60,
            xmltvStop.millisecondsSinceEpoch ~/ 1000 + offsets[i] * 60,
          ),
      ]),
    );
  });

  test('M3U archive placeholders use times before the playlist guide shift', () async {
    server.playlistHeader = 'url-tvg="${server.guideUrl}" tvg-shift="-2" '
        'catchup-source="https://archive.example.invalid/?from={start}&to={end}"';
    final source = M3uSource(sourceId: 'shift-archive', playlistUrl: server.playlistUrl);
    addTearDown(source.dispose);
    final channels = await source.channels();
    final displayedStart = DateTime.utc(2026, 1, 1, 10);
    final displayedStop = DateTime.utc(2026, 1, 1, 11);

    final archive = await source.resolveArchive(
      channels.single,
      Programme(
        channelId: channels.single.id,
        start: displayedStart,
        stop: displayedStop,
        title: 'Shifted programme',
      ),
    );

    expect(Uri.parse(archive.url).queryParameters, {
      'from': '${DateTime.utc(2026, 1, 1, 12).millisecondsSinceEpoch ~/ 1000}',
      'to': '${DateTime.utc(2026, 1, 1, 13).millisecondsSinceEpoch ~/ 1000}',
    });
  });

  test('a primary guide fills region-matched HD and FHD rows without IDs', () async {
    server.guideId = 'PolsatGames.pl';
    server.guideName = 'PL-VIP| POLSAT GAMES RAW';
    server.playlistVariants =
        '#EXTINF:-1,PL| POLSAT GAMES HD\nhttp://stream.example.invalid/two.ts\n'
        '#EXTINF:-1,PL| POLSAT GAMES FHD\nhttp://stream.example.invalid/three.ts\n'
        '#EXTINF:-1,US| POLSAT GAMES HD\nhttp://stream.example.invalid/four.ts\n'
        '#EXTINF:-1 tvg-id="other-country",US| POLSAT GAMES FHD\n'
        'http://stream.example.invalid/five.ts\n'
        '#EXTINF:-1 tvg-id="outdated-id",PL| POLSAT GAMES FHD\n'
        'http://stream.example.invalid/six.ts\n'
        '#EXTINF:-1,PL-VIP| POLSAT GAMES RAW\n'
        'http://stream.example.invalid/seven.ts\n';
    final source = M3uSource(
      sourceId: 'variants',
      playlistUrl: server.playlistUrl,
    );
    addTearDown(source.dispose);
    final channels = await source.channels();
    final programmes = await source.epg(channels);
    expect(
      programmes.map((p) => p.channelId),
      unorderedEquals([channels[1].id, channels[2].id, channels[5].id, channels[6].id]),
    );
    expect(server.guideRequests, 1);
  });

  test(
    'a provider guide serves HD and Full HD variants from one tvg-id',
    () async {
      server.playlistVariants =
          '#EXTINF:-1 catchup-days="3" '
          'catchup-source="https://archive.example.invalid/{start}",Guide One Full HD\n'
          'http://stream.example.invalid/two.ts\n';
      final source = M3uSource(
        sourceId: 'variants',
        playlistUrl: server.playlistUrl,
      );
      addTearDown(source.dispose);
      final channels = await source.channels();

      final programmes = await source.epg(channels);

      expect(programmes.map((p) => p.channelId), channels.map((c) => c.id));
      expect(programmes.map((p) => p.title), ['First guide', 'First guide']);
      expect(channels.map((c) => c.archiveDays), [0, 3]);
      expect(server.playlistRequests, 1);
      expect(server.guideRequests, 1);
    },
  );

  for (final exactId in [true, false]) {
    test('header guide lists fetch separate deduplicated bounded URLs '
        'with ${exactId ? 'matching' : 'unmatched'} tvg-ids', () async {
      final origin = Uri.parse(server.guideUrl).resolve('/');
      String guide(int index) => origin.resolve('guide-$index.xml').toString();
      server.playlistHeader =
          'url-tvg="${guide(1)},${guide(2)}" '
          'x-tvg-url="${guide(2)} ${guide(3)}" '
          'tvg-url="${guide(4)},${guide(5)}"';
      server.playlistTvgId = exactId ? 'guide-one' : 'provider-specific';
      final source = M3uSource(
        sourceId: 'header-list',
        playlistUrl: server.playlistUrl,
      );
      addTearDown(source.dispose);
      final channels = await source.channels();

      final programmes = await source.epg(channels);

      expect(server.guidePaths, [
        '/guide-1.xml',
        '/guide-2.xml',
        '/guide-3.xml',
        '/guide-4.xml',
      ]);
      expect(server.guideRequests, 4);
      expect(programmes, exactId ? hasLength(1) : isEmpty);
      if (exactId) expect(programmes.single.channelId, channels.single.id);
    });
  }

  test(
    'a redirected get.php guide uses final credentials and survives restart',
    () async {
      final destination = await _GuideServer.start();
      addTearDown(destination.close);
      destination.headerGuide = false;
      server.playlistRedirect = Uri.parse(destination.playlistUrl).replace(
        path: '/panel/get.php',
        queryParameters: {'username': 'final-user', 'password': 'final-pass'},
      );
      final first = M3uSource(
        sourceId: 'redirected-get',
        playlistUrl: server.credentialPlaylistUrl,
      );
      addTearDown(first.dispose);
      final channels = await first.channels();

      expect((await first.epg(channels)).single.title, 'First guide');
      await first.dispose();
      final restarted = M3uSource(
        sourceId: 'redirected-get',
        playlistUrl: server.credentialPlaylistUrl,
      );
      addTearDown(restarted.dispose);
      expect((await restarted.epg(channels)).single.title, 'First guide');

      expect(server.playlistRequests, 1);
      expect(server.guideRequests, 0);
      expect(destination.playlistRequests, 1);
      expect(destination.guidePaths, ['/panel/xmltv.php', '/panel/xmltv.php']);
      expect(
        destination.guideParameters,
        everyElement({'username': 'final-user', 'password': 'final-pass'}),
      );
    },
  );

  test('relative header guides use the final playlist base after redirect and restart', () async {
    final destination = await _GuideServer.start();
    addTearDown(destination.close);
    destination.playlistHeader = 'tvg-url="guide.xml"';
    server.playlistRedirect = Uri.parse(destination.playlistUrl)
        .replace(path: '/panel/playlist.m3u');
    final first = M3uSource(
      sourceId: 'relative-guide',
      playlistUrl: server.playlistUrl,
    );
    addTearDown(first.dispose);
    final channels = await first.channels();

    expect((await first.epg(channels)).single.title, 'First guide');
    await first.dispose();
    final restarted = M3uSource(
      sourceId: 'relative-guide',
      playlistUrl: server.playlistUrl,
    );
    addTearDown(restarted.dispose);
    expect((await restarted.epg(channels)).single.title, 'First guide');

    expect(server.playlistRequests, 1);
    expect(server.guideRequests, 0);
    expect(destination.playlistRequests, 1);
    expect(destination.guidePaths, ['/panel/guide.xml', '/panel/guide.xml']);
  });

  test('a redirect without credentials does not forward original credentials to its origin', () async {
    final destination = await _GuideServer.start();
    addTearDown(destination.close);
    destination.headerGuide = false;
    server.playlistRedirect = Uri.parse(destination.playlistUrl)
        .replace(path: '/panel/get.php');
    final source = M3uSource(
      sourceId: 'redirect-no-credentials',
      playlistUrl: server.credentialPlaylistUrl,
    );
    addTearDown(source.dispose);

    expect(
      (await source.epg(await source.channels())).single.title,
      'First guide',
    );
    expect(server.guidePaths, ['/xmltv.php']);
    expect(server.guideParameters.single, {
      'username': 'user',
      'password': 'pass',
    });
    expect(destination.guideRequests, 0);
  });

  test('a credentialed get.php playlist without a header uses XMLTV', () async {
    server.headerGuide = false;
    final source = M3uSource(
      sourceId: 'm3u',
      playlistUrl: server.credentialPlaylistUrl,
    );
    addTearDown(source.dispose);
    final channels = await source.channels();

    final programmes = await source.epg(channels);

    expect(source.sourceCapabilities.epg, CapabilityAvailability.supported);
    expect(programmes.single.channelId, channels.single.id);
    expect(programmes.single.title, 'First guide');
    expect(server.playlistRequests, 1);
    expect(server.guideRequests, 1);
    expect(server.guidePaths, ['/xmltv.php']);
    expect(server.guideParameters.single, {
      'username': 'user',
      'password': 'pass',
    });
    expect(server.requestPaths, ['/get.php', '/xmltv.php']);
  });

  for (final explicit in [false, true]) {
    test(
      '${explicit ? 'explicit' : 'header'} guide wins over inferred XMLTV',
      () async {
        if (explicit) {
          final other = Uri.parse(server.guideUrl).resolve('/guide-2.xml');
          server.playlistHeader = 'url-tvg="${server.guideUrl},$other"';
        }
        final source = M3uSource(
          sourceId: 'm3u',
          playlistUrl: server.credentialPlaylistUrl,
          epgUrl: explicit ? '${server.guideUrl}?explicit=1' : null,
        );
        addTearDown(source.dispose);

        final programmes = await source.epg(await source.channels());

        expect(programmes.single.title, 'First guide');
        expect(server.guidePaths, ['/guide.xml']);
        expect(
          server.guideParameters.single,
          explicit ? {'explicit': '1'} : isEmpty,
        );
        expect(server.requestPaths, ['/get.php', '/guide.xml']);
      },
    );
  }

  test('a parsed playlist without any guide reports EPG unavailable', () async {
    server.headerGuide = false;
    final source = M3uSource(sourceId: 'm3u', playlistUrl: server.playlistUrl);
    addTearDown(source.dispose);

    expect(source.sourceCapabilities.epg, CapabilityAvailability.unknown);
    final channels = await source.channels();
    expect(source.sourceCapabilities.epg, CapabilityAvailability.unavailable);
    expect(await source.epg(channels), isEmpty);
    final rebuilt = M3uSource(sourceId: 'm3u', playlistUrl: server.playlistUrl);
    addTearDown(rebuilt.dispose);
    expect(await rebuilt.epg(channels), isEmpty);
    expect(rebuilt.sourceCapabilities.epg, CapabilityAvailability.unavailable);
    expect(server.playlistRequests, 1);
    expect(server.guideRequests, 0);
  });

  test(
    'a fresh cached source infers XMLTV despite its saved empty header',
    () async {
      server.headerGuide = false;
      final temp = await Directory.systemTemp.createTemp('iptvs_m3u_epg_');
      addTearDown(() => temp.delete(recursive: true));
      final db = await AppDatabase.openAt('${temp.path}/cache.db');
      addTearDown(db.close);
      final first = M3uSource(
        sourceId: 'm3u',
        playlistUrl: server.credentialPlaylistUrl,
      );
      addTearDown(first.dispose);
      final firstRepo = LibraryRepository(source: first, db: db);
      final cold = await firstRepo.load();
      await firstRepo.pendingEpgRefresh;
      await db.invalidateEpg('m3u');
      server.programmeTitle = 'Refreshed inferred guide';

      final fresh = M3uSource(
        sourceId: 'm3u',
        playlistUrl: server.credentialPlaylistUrl,
      );
      addTearDown(fresh.dispose);
      final repo = LibraryRepository(source: fresh, db: db);
      expect((await repo.load()).fromCache, isTrue);
      await repo.pendingEpgRefresh;

      expect(server.playlistRequests, 1);
      expect(server.guidePaths, ['/xmltv.php', '/xmltv.php']);
      expect(server.requestPaths, ['/get.php', '/xmltv.php', '/xmltv.php']);
      expect(fresh.sourceCapabilities.epg, CapabilityAvailability.supported);
      expect(
        (await db.nowNext(
          'm3u',
          server.now,
        )).now[cold.channels.single.id]?.title,
        'Refreshed inferred guide',
      );
      expect(repo.lastEpgRefreshFailed, isFalse);
    },
  );

  test(
    'a new source reuses the saved header while refreshing cached channels',
    () async {
      final temp = await Directory.systemTemp.createTemp('iptvs_m3u_epg_');
      addTearDown(() => temp.delete(recursive: true));
      final db = await AppDatabase.openAt('${temp.path}/cache.db');
      addTearDown(db.close);
      final first = M3uSource(sourceId: 'm3u', playlistUrl: server.playlistUrl);
      addTearDown(first.dispose);
      final firstRepo = LibraryRepository(source: first, db: db);
      final cold = await firstRepo.load();
      await firstRepo.pendingEpgRefresh;
      final channelId = cold.channels.single.id;
      expect(
        (await db.nowNext('m3u', server.now)).now[channelId]?.title,
        'First guide',
      );
      await db.invalidateEpg('m3u');
      server.programmeTitle = 'Refreshed guide';

      final fresh = M3uSource(sourceId: 'm3u', playlistUrl: server.playlistUrl);
      addTearDown(fresh.dispose);
      final repo = LibraryRepository(source: fresh, db: db);
      final cached = await repo.load();
      expect(cached.fromCache, isTrue);
      await repo.pendingEpgRefresh;

      expect(server.playlistRequests, 1);
      expect(server.guideRequests, 2);
      expect(
        (await db.nowNext('m3u', server.now)).now[channelId]?.title,
        'Refreshed guide',
      );
      expect(repo.lastEpgRefreshFailed, isFalse);
    },
  );

  test(
    'failed header discovery retains the previous guide and allows retry',
    () async {
      final temp = await Directory.systemTemp.createTemp('iptvs_m3u_epg_');
      addTearDown(() => temp.delete(recursive: true));
      final db = await AppDatabase.openAt('${temp.path}/cache.db');
      addTearDown(db.close);
      final first = M3uSource(sourceId: 'm3u', playlistUrl: server.playlistUrl);
      addTearDown(first.dispose);
      final firstRepo = LibraryRepository(source: first, db: db);
      final cold = await firstRepo.load();
      await firstRepo.pendingEpgRefresh;
      final channelId = cold.channels.single.id;
      await db.invalidateEpg('m3u');
      server.failPlaylist = true;
      // Simulate an older install with no persisted playlist header.
      FlutterSecureStorage.setMockInitialValues({});

      final fresh = M3uSource(sourceId: 'm3u', playlistUrl: server.playlistUrl);
      addTearDown(fresh.dispose);
      final repo = LibraryRepository(source: fresh, db: db);
      expect((await repo.load()).fromCache, isTrue);
      await repo.pendingEpgRefresh;

      expect(repo.lastEpgRefreshFailed, isTrue);
      expect(await db.lastEpgSynced('m3u'), isNull);
      expect(
        (await db.nowNext('m3u', server.now)).now[channelId]?.title,
        'First guide',
      );

      server.failPlaylist = false;
      server.programmeTitle = 'Retry guide';
      await repo.load(forceRefresh: true);
      await repo.pendingEpgRefresh;
      expect(repo.lastEpgRefreshFailed, isFalse);
      expect(
        (await db.nowNext('m3u', server.now)).now[channelId]?.title,
        'Retry guide',
      );
    },
  );
}

class _GuideServer {
  _GuideServer(this._server);

  final HttpServer _server;
  final DateTime now = DateTime.now().toUtc();
  bool headerGuide = true;
  String? playlistHeader;
  Uri? playlistRedirect;
  bool failPlaylist = false;
  String playlistTvgId = 'guide-one';
  String playlistVariants = '';
  String programmeTitle = 'First guide';
  String guideId = 'guide-one';
  String guideName = 'Guide One';
  Map<String, String> guideVariants = {};
  String? guideBody;
  int playlistRequests = 0;
  int guideRequests = 0;
  String? shortGuideId;
  final requestPaths = <String>[];
  final guidePaths = <String>[];
  final guideParameters = <Map<String, String>>[];

  String get playlistUrl => 'http://127.0.0.1:${_server.port}/playlist.m3u';
  String get credentialPlaylistUrl =>
      'http://127.0.0.1:${_server.port}/get.php'
      '?username=user&password=pass&type=m3u_plus&output=ts';
  String get guideUrl => 'http://127.0.0.1:${_server.port}/guide.xml';

  static Future<_GuideServer> start() async {
    final fixture = _GuideServer(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    fixture._server.listen(fixture._serve);
    return fixture;
  }

  Future<void> _serve(HttpRequest request) async {
    try {
      requestPaths.add(request.uri.path);
      switch (request.uri.path) {
        case '/player_api.php':
          expect(request.uri.queryParameters['action'],'get_short_epg');
          shortGuideId = request.uri.queryParameters['stream_id'];
          request.response.write(jsonEncode({'epg_listings': [{
            'start_timestamp':now.subtract(const Duration(minutes:10)).millisecondsSinceEpoch ~/ 1000,
            'stop_timestamp':now.add(const Duration(minutes:10)).millisecondsSinceEpoch ~/ 1000,
            'title':base64Encode(utf8.encode('Short guide')),
          }]}));
        case '/playlist.m3u':
        case '/get.php':
        case '/panel/playlist.m3u':
        case '/panel/get.php':
          playlistRequests++;
          if (playlistRedirect != null) {
            request.response.statusCode = HttpStatus.found;
            request.response.headers.set(
              HttpHeaders.locationHeader,
              playlistRedirect.toString(),
            );
            break;
          }
          if (failPlaylist) {
            request.response.statusCode = HttpStatus.serviceUnavailable;
            break;
          }
          request.response.write(
            '#EXTM3U ${playlistHeader ?? (headerGuide ? 'url-tvg="$guideUrl"' : '')}\n'
            '#EXTINF:-1 tvg-id="$playlistTvgId",Guide One HD\n'
            'http://stream.example.invalid/one.ts\n'
            '$playlistVariants',
          );
        case '/guide.xml':
        case '/xmltv.php':
        case '/panel/guide.xml':
        case '/panel/xmltv.php':
        case final path when RegExp(r'^/guide-[1-5]\.xml$').hasMatch(path):
          guideRequests++;
          guidePaths.add(request.uri.path);
          guideParameters.add(request.uri.queryParameters);
          final start = _stamp(now.subtract(const Duration(hours: 1)));
          final stop = _stamp(now.add(const Duration(hours: 1)));
          request.response.write(
            guideBody ?? '<?xml version="1.0"?><tv>'
            '<channel id="$guideId"><display-name>$guideName</display-name></channel>'
            '${guideVariants.entries.map((entry) => '<channel id="${entry.key}">'
                '<display-name>${entry.value}</display-name></channel>').join()}'
            '<programme channel="$guideId" start="$start +0000" stop="$stop +0000">'
            '<title>$programmeTitle</title></programme>'
            '${guideVariants.entries.map((entry) => '<programme channel="${entry.key}" '
                'start="$start +0000" stop="$stop +0000"><title>${entry.value}</title>'
                '</programme>').join()}</tv>',
          );
        default:
          request.response.statusCode = HttpStatus.notFound;
      }
    } finally {
      await request.response.close();
    }
  }

  Future<void> close() => _server.close(force: true);
}

String _stamp(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}'
    '${value.month.toString().padLeft(2, '0')}'
    '${value.day.toString().padLeft(2, '0')}'
    '${value.hour.toString().padLeft(2, '0')}'
    '${value.minute.toString().padLeft(2, '0')}'
    '${value.second.toString().padLeft(2, '0')}';
