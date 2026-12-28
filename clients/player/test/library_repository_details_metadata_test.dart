import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/mdblist_client.dart';
import 'package:iptvs/data/media_info.dart';
import 'package:iptvs/data/metadata_provider.dart';
import 'package:iptvs/data/source_identity_migration.dart';
import 'package:iptvs/data/tvmaze_client.dart';
import 'package:iptvs/data/wikimedia_client.dart';
import 'package:iptvs/sources/demo_source.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/sources/xtream_source.dart';

import 'support/metadata_http.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});
  late Directory tempDir;
  late AppDatabase db;
  late _TmdbProvider provider;
  late LibraryRepository repo;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('iptvs_details_metadata');
    db = await AppDatabase.openAt('${tempDir.path}/iptv.db');
    provider = _TmdbProvider();
    final source = DemoSource();
    await db.migrateSourceCacheIdentity(
      source.id,
      source.name,
      sourceCacheIdentityForSource(source)!,
    );
    repo = LibraryRepository(
      source: source,
      db: db,
      metadataProvider: provider,
    );
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> cache(MediaItem item, {bool complete = false}) =>
      db.cacheExternalMetadata(
        'demo',
        item,
        ExternalMetadata(
          provider: 'tmdb',
          providerKey: '42',
          title: 'Cached title',
          overview: 'Cached synopsis',
          poster: 'https://images.test/cached.jpg',
          payload: {
            'id': 42,
            'overview': 'Cached synopsis',
            if (complete) 'credits': {'cast': []},
          },
          refreshedAt: DateTime(2026),
        ),
      );

  test('series prefetch shares work, caches misses and never searches single titles', () async {
    final http = MetadataHttp((uri) => const MetadataReply({'entities': {
      'Q1': {
        'labels': {'pl': {'value': 'Plotkara'}},
        'claims': {
          'P31': [{'mainsnak': {'datavalue': {'value': {'id': 'Q5398426'}}}}],
          'P8600': [{'mainsnak': {'datavalue': {'value': '42'}}}],
        },
      },
    }}));
    final tv = TvmazeClient(http: http, requestInterval: Duration.zero);
    final wiki = WikimediaClient(language: 'pl', http: http, requestInterval: Duration.zero);
    addTearDown(tv.close);
    addTearDown(wiki.close);
    final library = LibraryRepository(source: repo.source, db: db, metadataProviders: [tv, wiki]);
    const items = [
      MediaItem(id: '1', title: 'PL - Plotkara', kind: ContentKind.series),
      MediaItem(id: '2', title: 'Other', kind: ContentKind.series),
      MediaItem(id: '3', title: 'url?token=secret', kind: ContentKind.series),
    ];
    await library.cacheExternalMetadata(items.first, ExternalMetadata(
      provider: 'wikimedia', providerKey: 'Q9', refreshedAt: DateTime.now(),
      payload: const {'match_identity': 'old title'},
    ));
    await library.previewMediaBatch([items.first]);
    expect(http.urls, isEmpty);
    await Future.wait([library.previewMediaBatch(items), library.previewMediaBatch(items)]);
    final rows = await library.previewMediaBatch(items);
    expect(rows.first.extra['metadata']['wikimedia']['tvmaze_id'], '42');
    expect(rows.last.extra, isEmpty);
    expect(http.urls, hasLength(1));
    expect(http.urls.single.queryParameters['sites'], 'plwiki');
    expect(http.urls.single.queryParameters['titles'], contains('Plotkara|'));
    expect(http.urls.single.toString(), isNot(contains('secret')));
  });

  test('MDBList sends one JSON batch and applies ratings by validated ID', () async {
    final http = MetadataHttp((uri) => const MetadataReply([
      {'ids': {'tmdb': 34}, 'score': 73},
      {'ids': {'tmdb': 12}, 'score': 82},
    ]));
    final mdb = MdblistClient(apiKey: 'fixture', http: http);
    addTearDown(mdb.close);
    final library = LibraryRepository(source: repo.source, db: db, metadataProvider: mdb);
    final items = [
      for (final id in ['12', '34'])
        MediaItem(id: id, title: 'Movie', kind: ContentKind.movie, extra: {'tmdb_id': id}),
    ];
    final rows = await library.previewMediaBatch(items);
    expect(rows.map((item) => item.rating), [8.2, 7.3]);
    await library.previewMediaBatch(items);
    expect(http.loginBodies, ['{"ids":[12,34]}']);
    final changed = items.first.copyWith(extra: {'tmdb_id': '56'});
    expect((await library.mergeCachedMediaMetadata([changed])).single.rating, isNull);
  });

  test('untyped numeric provider IDs are not necessarily TMDB IDs', () async {
    final http = MetadataHttp((uri) => const MetadataReply([]));
    final mdb = MdblistClient(apiKey: 'fixture', http: http);
    addTearDown(mdb.close);
    await mdb.previewBatch([
      for (final id in ['12', '34'])
        MediaItem(id: id, title: 'Film', kind: ContentKind.movie,
            providerId: id, extra: {'kinopoisk_id': id}),
    ]);
    expect(http.loginBodies, isEmpty);
  });

  test('a cached year added by a preview does not trigger a repeat lookup', () async {
    final http = MetadataHttp((uri) => const MetadataReply({'entities': {}}));
    final wiki = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(wiki.close);
    final library = LibraryRepository(source: repo.source, db: db, metadataProvider: wiki);
    final rows = [
      for (final id in ['12', '34'])
        MediaItem(id: id, title: 'Show $id', kind: ContentKind.series),
    ];
    for (final item in rows) {
      await library.cacheExternalMetadata(item, ExternalMetadata(
        provider: 'wikimedia', providerKey: 'Q${item.id}', year: '2024',
        payload: {'match_identity': wiki.matchIdentity(item)}, refreshedAt: DateTime.now(),
      ));
    }
    final tiles = await library.previewMediaBatch(rows);
    await library.previewMediaBatch(tiles);
    expect(tiles.first.year, '2024');
    expect(http.urls, isEmpty);
  });

  test('a batch waiting behind Home checks current access before sending', () async {
    final http = MetadataHttp((uri) => const MetadataReply({'entities': {}}));
    final wiki = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(wiki.close);
    final library = LibraryRepository(source: repo.source, db: db, metadataProvider: wiki);
    final rows = [
      for (final id in ['12', '34', '56', '78'])
        MediaItem(id: id, title: 'Series $id', kind: ContentKind.series),
    ];
    var allowed = true;
    final home = library.previewMediaBatch(rows.sublist(0, 2));
    final grid = library.previewMediaBatch(rows.sublist(2), allowed: (_) => allowed);
    allowed = false;
    await Future.wait([home, grid]);
    expect(http.urls, hasLength(1));
    expect(http.urls.single.queryParameters['titles'], isNot(contains('Series 56')));
  });

  test('one result from an ID batch does not trigger a retry or a single lookup', () async {
    final http = MetadataHttp((uri) => const MetadataReply({
      'query': {'search': [{'title': 'Q1'}]},
    }));
    final wiki = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(wiki.close);
    final library = LibraryRepository(source: repo.source, db: db, metadataProvider: wiki);
    final rows = [
      for (final id in ['12', '34'])
        MediaItem(id: id, title: 'Film', kind: ContentKind.movie, extra: {'tmdb_id': id}),
    ];
    await library.previewMediaBatch(rows);
    await library.previewMediaBatch(rows);
    expect(http.urls, hasLength(1));
  });

  test('a late batch never replaces focused credits with a different identity', () async {
    const row = MediaItem(id: '1', title: 'First', kind: ContentKind.series);
    final http = MetadataHttp((uri) => const MetadataReply({}));
    final wiki = _LateWiki(http, () => db.cacheExternalMetadata('demo', row, ExternalMetadata(
      provider: 'wikimedia', providerKey: 'Q9', refreshedAt: DateTime.now(),
      payload: const {'match_identity': 'details', 'film_credits_checked': true},
    )));
    addTearDown(wiki.close);
    final library = LibraryRepository(source: repo.source, db: db, metadataProvider: wiki);
    await library.previewMediaBatch([row, row.copyWith(id: '2', title: 'Second')]);
    final saved = await library.cachedExternalMetadata(row, 'wikimedia');
    expect(saved?.providerKey, 'Q9');
  });

  test('list merges Wikimedia gaps and keeps IPTV fields', () async {
    const item = MediaItem(id: 'wm', title: 'Movie', kind: ContentKind.movie);
    final library = LibraryRepository(
      source: repo.source, db: db, metadataProvider: _TmdbProvider(name: 'wikimedia'),
    );
    await library.cacheExternalMetadata(item, ExternalMetadata(
      provider: 'wikimedia', providerKey: 'Q42', refreshedAt: DateTime.now(),
      overview: 'PL', rating: 8.2, poster: 'https://upload.wikimedia.org/poster',
      payload: const {'rating_source': 'IMDb', 'wikipedia_url': 'https://pl.wikipedia.org/wiki/Test'},
    ));
    final row = (await library.mergeCachedMediaMetadata([item])).single;
    expect(row.description, 'PL');
    expect(row.rating, 8.2);
    expect(row.extra['metadata']['wikimedia']['rating_source'], 'IMDb');
    expect(row.poster, endsWith('/poster'));
    final again = (await library.mergeCachedMediaMetadata([row])).single;
    expect(again.extra['metadata']['wikimedia'], row.extra['metadata']['wikimedia']);
    final provider = item.copyWith(rating: 6.7, description: 'IPTV');
    final preferred = (await library.mergeCachedMediaMetadata([provider])).single;
    expect(preferred.description, 'IPTV');
    expect(preferred.rating, 6.7);
    expect(preferred.extra['metadata']['wikimedia']['rating_source'], isNull);
  });

  test('Polish title links to TVmaze, upgrades once and restores offline', () async {
    const item = MediaItem(id: 'pl', title: 'Plotkara', kind: ContentKind.series);
    final http = MetadataHttp((uri) {
      if (uri.host == 'api.tvmaze.com') {
        if (uri.path == '/search/shows') return const MetadataReply([]);
        return const MetadataReply({
          'id': 42, 'name': 'Gossip Girl', 'summary': 'English summary',
          'rating': {'average': 7.6}, 'premiered': '2007-09-19',
          '_embedded': {'cast': [], 'images': []},
        });
      }
      if (uri.host == 'pl.wikipedia.org') {
        return const MetadataReply({
          'query': {'pages': [{'title': 'Plotkara', 'extract': 'Polski opis.'}]},
        });
      }
      if (uri.queryParameters['action'] == 'wbsearchentities') {
        return const MetadataReply({'search': [{'id': 'Q1'}]});
      }
      return const MetadataReply({'entities': {'Q1': {
        'labels': {'pl': {'value': 'Plotkara'}},
        'claims': {
          'P31': [{'mainsnak': {'datavalue': {'value': {'id': 'Q5398426'}}}}],
          'P8600': [{'mainsnak': {'datavalue': {'value': '42'}}}],
        },
        'sitelinks': {'plwiki': {'title': 'Plotkara'}},
      }}});
    });
    final tv = TvmazeClient(http: http, requestInterval: Duration.zero);
    final wiki = WikimediaClient(language: 'pl', http: http, requestInterval: Duration.zero);
    addTearDown(tv.close);
    addTearDown(wiki.close);
    final library = LibraryRepository(source: repo.source, db: db, metadataProviders: [tv, wiki]);
    final tile = await library.browseMediaItem(item);
    expect(tile.rating, 7.6);
    final localized = await library.browseMediaItem(tile, supplement: true);
    expect(localized.description, 'Polski opis.');
    final previews = <MediaItem>[];
    final subscription = library.detailsProgress.listen(previews.add);
    addTearDown(subscription.cancel);
    final details = await library.mediaDetails(item);
    expect(previews.first.description, 'English summary');
    expect(previews.first.id, item.id);
    expect(details.description, 'Polski opis.');
    expect(details.extra['metadata']['tvmaze']['images_checked'], isTrue);
    final restored = (await library.mergeCachedMediaMetadata([item])).single;
    expect(restored.description, 'Polski opis.');
    expect(restored.rating, 7.6);
    expect(http.urls.where((u) => u.path == '/search/shows'), hasLength(1));
    expect(http.urls.where((u) => u.host == 'pl.wikipedia.org'), hasLength(1));
  });

  test('TVmaze retains a series synopsis already supplied by IPTV', () async {
    const item = MediaItem(
      id: 'series-with-synopsis',
      title: 'PL - Zmora',
      kind: ContentKind.series,
      description: 'Polski opis dostawcy.',
    );
    final source = DemoSource();
    final repository = LibraryRepository(
      source: source,
      db: db,
      metadataProvider: _EnglishTvmaze(),
    );
    final details = await repository.mediaDetails(item);
    expect(details.description, item.description);
    expect(details.extra['metadata']['tvmaze']['id'], 42);
  });

  test('recovers the IPTV synopsis from a cached TVmaze overwrite', () async {
    const item = MediaItem(
      id: 'legacy-overview',
      title: 'PL - Zmora',
      kind: ContentKind.series,
      description: 'An English synopsis from TVmaze.',
      extra: {
        'details': {'info': {'plot': 'Zachowany polski opis IPTV.'}},
        'metadata': {'tvmaze': {'overview': 'An English synopsis from TVmaze.'}},
      },
    );
    final repository = LibraryRepository(
      source: DemoSource(),
      db: db,
      metadataProvider: _EnglishTvmaze(),
    );
    final details = await repository.mediaDetails(item);
    expect(details.description, 'Zachowany polski opis IPTV.');
  });

  for (final kind in [ContentKind.movie, ContentKind.series]) {
    test(
      'Xtream searches for a ${kind.name} synopsis after its detail request fails',
      () async {
        final action = kind == ContentKind.movie
            ? 'get_vod_info'
            : 'get_series_info';
        var failDetails = true;
        final source = XtreamSource(
          sourceId: 'metadata-recovery',
          host: 'https://xtream-metadata-recovery.test',
          username: 'test',
          password: 'test',
          debugApi: (params) async {
            if (params.isEmpty) return {'user_info': {'auth': 1}};
            expect(params['action'], action);
            if (failDetails) {
              if (kind == ContentKind.series) {
                throw const FormatException('Invalid JSON');
              }
              throw StateError('HTTP 404 from local fixture');
            }
            return {'info': {'plot': 'Xtream synopsis after recovery'}};
          },
        );
        addTearDown(source.dispose);
        await db.migrateSourceCacheIdentity(
          source.id,
          source.name,
          sourceCacheIdentityForSource(source)!,
        );
        final repository = LibraryRepository(
          source: source,
          db: db,
          metadataProvider: provider,
        );
        final item = MediaItem(id: '42', title: 'Catalog title', kind: kind);
        await db.replaceMediaLibrary(source.id, kind, const [], [item]);

        final details = await repository.mediaDetails(item);
        expect(details.description, 'Detailed synopsis');
        expect(provider.searched, ['42']);
        expect(details.extra, isNot(contains('details')));

        failDetails = false;
        final recovered = await repository.prepareMediaDetails(item);
        expect(recovered.item.description, 'Xtream synopsis after recovery');
      },
    );

    test(
      'opening ${kind.name} details upgrades an old TMDB cache once',
      () async {
        final item = MediaItem(
          id: 'item-1',
          title: 'Provider title',
          kind: kind,
        );
        await cache(item);

        final details = await repo.mediaDetails(item);
        final cached = await db.readExternalMetadata('demo', item, 'tmdb');

        expect(provider.searched, ['item-1']);
        expect(details.description, 'Detailed synopsis');
        expect(details.extra['metadata']['tmdb']['credits'], {
          'cast': [
            {'name': 'Actor Name', 'character': 'Lead'},
          ],
        });
        expect(
          cached?.payload['credits'],
          details.extra['metadata']['tmdb']['credits'],
        );

        await repo.mediaDetails(item);
        expect(provider.searched, ['item-1']);
      },
    );
  }

  test(
    'ordinary enrichment reuses old metadata without a details lookup',
    () async {
      const item = MediaItem(
        id: 'item-1',
        title: 'Provider title',
        kind: ContentKind.movie,
      );
      await cache(item);

      final items = await repo.enrichMediaMetadata([item]);

      expect(provider.searched, isEmpty);
      expect(items.single.description, 'Cached synopsis');
      expect(items.single.poster, 'https://images.test/cached.jpg');
    },
  );

  test('empty cached credits do not trigger another lookup', () async {
    const item = MediaItem(
      id: 'item-1',
      title: 'Provider title',
      kind: ContentKind.movie,
    );
    await cache(item, complete: true);

    final details = await repo.mediaDetails(item);

    expect(provider.searched, isEmpty);
    expect(details.description, 'Cached synopsis');
    expect(details.extra['metadata']['tmdb']['credits'], {'cast': []});
  });

  test(
    'public movie data fills gaps after provider details and stays cached',
    () async {
      final free = _TmdbProvider(name: 'wikimedia', refreshedAt: DateTime.now());
      final repository = LibraryRepository(
        source: repo.source,
        db: db,
        metadataProvider: free,
      );
      const movie = MediaItem(
        id: 'movie-1',
        title: 'IPTV title',
        kind: ContentKind.movie,
        poster: 'https://iptv.test/poster.jpg',
        providerId: 'iptv-id',
      );
      expect(
        (await repository.enrichMediaMetadata([movie])).single,
        same(movie),
      );
      expect(free.searched, isEmpty);

      final prepared = await repository.prepareMediaDetails(movie);
      expect(prepared.item.description, isNull);
      expect(free.searched, isEmpty);
      final details = await prepared.enrich();
      expect(details.title, movie.title);
      expect(details.poster, movie.poster);
      expect(details.providerId, movie.providerId);
      expect(details.description, 'Detailed synopsis');
      expect(
        (await repository.mediaDetails(movie)).description,
        'Detailed synopsis',
      );
      expect(free.searched, ['movie-1']);
    },
  );

  for (final throwsError in [true, false]) {
    test(
      'a ${throwsError ? 'failed' : 'missing'} details match preserves cached metadata',
      () async {
        const item = MediaItem(
          id: 'item-1',
          title: 'Provider title',
          kind: ContentKind.movie,
        );
        await cache(item);
        provider
          ..fail = throwsError
          ..noMatch = !throwsError;

        final details = await repo.mediaDetails(item);
        final cached = await db.readExternalMetadata('demo', item, 'tmdb');

        expect(provider.searched, ['item-1']);
        expect(details.title, 'Cached title');
        expect(details.description, 'Cached synopsis');
        expect(details.poster, 'https://images.test/cached.jpg');
        expect(details.extra['metadata']['tmdb'], {
          'id': 42,
          'overview': 'Cached synopsis',
        });
        expect(cached?.overview, 'Cached synopsis');
        expect(cached?.payload.containsKey('credits'), isFalse);
      },
    );
  }

  test('manual metadata refresh upgrades an old TMDB cache', () async {
    const item = MediaItem(
      id: 'item-1',
      title: 'Provider title',
      kind: ContentKind.movie,
    );
    await cache(item);

    final metadata = await repo.refreshExternalMetadata(item);

    expect(provider.searched, ['item-1']);
    expect(metadata?.overview, 'Detailed synopsis');
    expect(metadata?.payload['credits'], isA<Map>());
  });

  test(
    'TVmaze supplies series metadata once and preserves provider IDs',
    () async {
      const item = MediaItem(
        id: 'free-series',
        title: 'Provider series',
        kind: ContentKind.series,
      );
      final free = _TmdbProvider(name: 'tvmaze');
      final freeRepo = LibraryRepository(
        source: DemoSource(),
        db: db,
        metadataProviders: [free],
      );
      final details = await freeRepo.mediaDetails(item);
      expect(details.description, 'Detailed synopsis');
      expect(details.providerId, isNull);
      expect(details.extra['metadata']['tvmaze'], isA<Map>());
      await freeRepo.mediaDetails(item);
      expect(free.searched, ['free-series']);
    },
  );

  test('TVmaze is a fallback after configured metadata fails', () async {
    const item = MediaItem(
      id: 'free-series',
      title: 'Provider series',
      kind: ContentKind.series,
    );
    provider.fail = true;
    final free = _TmdbProvider(name: 'tvmaze');
    final freeRepo = LibraryRepository(
      source: DemoSource(),
      db: db,
      metadataProviders: [provider, free],
    );
    expect(
      (await freeRepo.mediaDetails(item)).description,
      'Detailed synopsis',
    );
    expect(free.searched, ['free-series']);
  });

  test(
    'TVmaze fills a missing series synopsis while keeping configured artwork',
    () async {
      const item = MediaItem(
        id: 'series-with-artwork',
        title: 'Provider series',
        kind: ContentKind.series,
      );
      await db.cacheExternalMetadata(
        'demo',
        item,
        ExternalMetadata(
          provider: 'tmdb',
          providerKey: '950',
          title: 'Matched series',
          poster: 'https://images.test/configured.jpg',
          payload: {
            'id': 950,
            'credits': {'cast': []},
          },
          refreshedAt: DateTime(2026),
        ),
      );
      final freeRepo = LibraryRepository(
        source: DemoSource(),
        db: db,
        metadataProviders: [provider, _TmdbProvider(name: 'tvmaze')],
      );

      final details = await freeRepo.mediaDetails(item);

      expect(details.description, 'Detailed synopsis');
      expect(details.title, 'Matched series');
      expect(details.poster, 'https://images.test/configured.jpg');
      expect(details.providerId, '950');
      expect(details.extra['metadata']['tvmaze']['id'], 42);
    },
  );

  test(
    'TVmaze fills a missing series cast and upgrades cached search data once',
    () async {
      const item = MediaItem(
        id: 'series-without-cast',
        title: 'Provider series',
        kind: ContentKind.series,
      );
      await cache(item, complete: true);
      await db.cacheExternalMetadata(
        'demo',
        item,
        ExternalMetadata(
          provider: 'tvmaze',
          providerKey: '42',
          payload: const {'id': 42},
          refreshedAt: DateTime(2026),
        ),
      );
      final free = _TmdbProvider(name: 'tvmaze');
      final seriesRepo = LibraryRepository(
        source: DemoSource(),
        db: db,
        metadataProviders: [provider, free],
      );

      final details = await seriesRepo.mediaDetails(item);
      expect(details.title, 'Cached title');
      expect(details.description, 'Cached synopsis');
      expect(details.poster, 'https://images.test/cached.jpg');
      expect(MediaInfo.fromItem(details).cast.single.name, 'Actor Name');
      expect(free.searched, [item.id]);

      final reopened = await seriesRepo.mediaDetails(item);
      expect(MediaInfo.fromItem(reopened).cast.single.role, 'Lead');
      expect(free.searched, [item.id]);
    },
  );

  test(
    'series fills release details and genres without replacing synopsis or artwork',
    () async {
      const item = MediaItem(
        id: 'merged-series-fields',
        title: 'Source series',
        kind: ContentKind.series,
      );
      await db.cacheExternalMetadata(
        'demo',
        item,
        ExternalMetadata(
          provider: 'tmdb',
          providerKey: '42',
          title: 'Preferred title',
          overview: 'Preferred synopsis',
          poster: 'https://images.test/preferred.jpg',
          payload: const {
            'credits': {'cast': [{'name': 'First Actor'}]},
          },
          refreshedAt: DateTime(2026),
        ),
      );
      final free = _TmdbProvider(name: 'tvmaze', fields: const {
        'first_air_date': '2012-02-25',
        'genres': ['Drama'],
      });
      final seriesRepo = LibraryRepository(
        source: DemoSource(),
        db: db,
        metadataProviders: [provider, free],
      );
      for (var open = 0; open < 2; open++) {
        final details = await seriesRepo.mediaDetails(item);
        final info = MediaInfo.fromItem(details);
        expect(details.title, 'Preferred title');
        expect(details.description, 'Preferred synopsis');
        expect(details.poster, 'https://images.test/preferred.jpg');
        expect(info.releaseDate, '2012-02-25');
        expect(info.genres, ['Drama']);
        expect(info.cast.map((person) => person.name), ['First Actor', 'Actor Name']);
      }
      expect(free.searched, [item.id]);
    },
  );

  test('an unmatched movie provider is not called again by a new repository', () async {
    const item = MediaItem(id: 'unmatched-title', title: 'Movie', kind: ContentKind.movie);
    final missing = _TmdbProvider()..noMatch = true;
    for (var open = 0; open < 2; open++) {
      final repo = LibraryRepository(
        source: DemoSource(),
        db: db,
        metadataProviders: [missing],
      );
      final details = await repo.mediaDetails(item);
      expect(details.extra['metadata'], isNull);
    }
    expect(missing.searched, [item.id]);
  });

  test(
    'TVmaze does not overwrite configured or cached visual metadata',
    () async {
      const item = MediaItem(
        id: 'free-series',
        title: 'Provider series',
        kind: ContentKind.series,
      );
      final free = _TmdbProvider(name: 'tvmaze');
      final freeRepo = LibraryRepository(
        source: DemoSource(),
        db: db,
        metadataProviders: [provider, free],
      );
      final details = await freeRepo.mediaDetails(item);
      expect(free.searched, [item.id]);
      final freeMetadata = ExternalMetadata(
        provider: 'tvmaze',
        providerKey: '900',
        overview: 'Free synopsis',
        refreshedAt: DateTime.now(),
      );
      expect(
        freeRepo.mergeExternalMetadata(details, freeMetadata).description,
        'Detailed synopsis',
      );
    },
  );

  test('opening a movie upgrades a TVDB search-only cache', () async {
    const item = MediaItem(
      id: 'movie',
      title: 'Provider movie',
      kind: ContentKind.movie,
    );
    final tvdb = _TmdbProvider(name: 'tvdb');
    final tvdbRepo = LibraryRepository(
      source: DemoSource(),
      db: db,
      metadataProviders: [tvdb],
    );
    await db.cacheExternalMetadata(
      'demo',
      item,
      ExternalMetadata(
        provider: 'tvdb',
        providerKey: '42',
        overview: 'Search synopsis',
        payload: {'tvdb_id': '42'},
        refreshedAt: DateTime(2026),
      ),
    );
    expect(
      (await tvdbRepo.mediaDetails(item)).description,
      'Detailed synopsis',
    );
    await tvdbRepo.mediaDetails(item);
    expect(tvdb.searched, ['movie']);
  });

  test('manual metadata refresh replaces a complete TMDB cache', () async {
    const item = MediaItem(
      id: 'item-1',
      title: 'Provider title',
      kind: ContentKind.movie,
    );
    await cache(item, complete: true);

    final metadata = await repo.refreshExternalMetadata(item);
    final cached = await db.readExternalMetadata('demo', item, 'tmdb');

    expect(provider.searched, ['item-1']);
    expect(metadata?.overview, 'Detailed synopsis');
    expect(cached?.refreshedAt, DateTime(2026, 10, 23));
    expect(cached?.payload['credits'], metadata?.payload['credits']);
  });

  for (final throwsError in [true, false]) {
    test(
      'manual refresh ${throwsError ? 'reports failure' : 'reports no match'} and preserves its cache',
      () async {
        const item = MediaItem(
          id: 'item-1',
          title: 'Provider title',
          kind: ContentKind.movie,
        );
        await cache(item, complete: true);
        provider
          ..fail = throwsError
          ..noMatch = !throwsError;

        if (throwsError) {
          await expectLater(
            repo.refreshExternalMetadata(item),
            throwsA(isA<SocketException>()),
          );
        } else {
          expect(await repo.refreshExternalMetadata(item), isNull);
        }
        final cached = await db.readExternalMetadata('demo', item, 'tmdb');

        expect(provider.searched, ['item-1']);
        expect(cached?.overview, 'Cached synopsis');
        expect(cached?.refreshedAt, DateTime(2026));
        expect(cached?.payload['credits'], {'cast': []});
      },
    );
  }

  for (final throwsError in [true, false]) {
    test(
      'manual refresh returns the fallback when the first provider ${throwsError ? 'fails' : 'misses'}',
      () async {
        const item = MediaItem(
          id: 'item-1',
          title: 'Provider title',
          kind: ContentKind.movie,
        );
        await cache(item, complete: true);
        provider
          ..fail = throwsError
          ..noMatch = !throwsError;
        final fallback = _TmdbProvider(name: 'tvdb');
        final fallbackRepo = LibraryRepository(
          source: DemoSource(),
          db: db,
          metadataProviders: [provider, fallback],
        );

        final metadata = await fallbackRepo.refreshExternalMetadata(item);
        final cached = await db.readExternalMetadata('demo', item, 'tmdb');

        expect(provider.searched, ['item-1']);
        expect(fallback.searched, ['item-1']);
        expect(metadata?.provider, 'tvdb');
        expect(metadata?.overview, 'Detailed synopsis');
        expect(cached?.overview, 'Cached synopsis');
        expect(
          (await db.readExternalMetadata('demo', item, 'tvdb'))?.overview,
          'Detailed synopsis',
        );
      },
    );
  }
}

class _TmdbProvider implements MetadataProvider {
  final String name;
  final DateTime? refreshedAt;
  final Map<String, dynamic> fields;
  final searched = <String>[];
  var fail = false;
  var noMatch = false;

  _TmdbProvider({this.name = 'tmdb', this.refreshedAt, this.fields = const {}});

  @override
  String get provider => name;

  @override
  String get authMode => 'none';

  @override
  bool get ratingsOnly => false;

  @override
  Future<ExternalMetadata?> search(MediaItem item) async {
    searched.add(item.id);
    if (fail) throw const SocketException('Offline');
    if (noMatch) return null;
    return ExternalMetadata(
      provider: provider,
      providerKey: '42',
      title: 'Detailed title',
      overview: 'Detailed synopsis',
      payload: {
        'id': 42,
        ...fields,
        if (provider == 'tvdb') 'details_loaded': true,
        if (provider == 'wikimedia') 'film_credits_checked': true,
        'credits': {
          'cast': [
            {'name': 'Actor Name', 'character': 'Lead'},
          ],
        },
      },
      refreshedAt: refreshedAt ?? DateTime(2026, 10, 23),
    );
  }

  @override
  Future<ExternalMetadata?> seasonMetadata(
    MediaItem series,
    MediaItem season,
  ) async => null;

  @override
  Future<ExternalMetadata?> episodeMetadata(
    MediaItem season,
    MediaItem episode,
  ) async => null;

  @override
  void close() {}
}

class _EnglishTvmaze extends MetadataProvider {
  @override
  String get provider => 'tvmaze';

  @override
  String get authMode => 'public';

  @override
  Future<ExternalMetadata?> search(MediaItem item) async => ExternalMetadata(
    provider: provider,
    providerKey: '42',
    overview: 'An English synopsis from TVmaze.',
    payload: {'id': 42, 'overview': 'An English synopsis from TVmaze.'},
    refreshedAt: DateTime(2026),
  );

  @override
  void close() {}
}

class _LateWiki extends WikimediaClient {
  _LateWiki(HttpClient http, this.onLookup) : super(http: http);
  final Future<void> Function() onLookup;

  @override
  Future<Map<String, ExternalMetadata?>> previewBatch(List<MediaItem> items) async {
    await onLookup();
    return {
      items.first.id: ExternalMetadata(
        provider: 'wikimedia', providerKey: 'Q1', refreshedAt: DateTime.now(),
        payload: {'match_identity': matchIdentity(items.first)},
      ),
    };
  }
}
