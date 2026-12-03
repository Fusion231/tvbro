import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/media_info.dart';
import 'package:iptvs/data/metadata_provider.dart';
import 'package:iptvs/data/source_identity_migration.dart';
import 'package:iptvs/sources/demo_source.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/sources/xtream_source.dart';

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
