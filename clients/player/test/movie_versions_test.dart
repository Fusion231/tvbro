import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/movie_versions.dart';
import 'package:iptvs/sources/source.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

MediaItem movie(
  String id,
  String title, {
  Map<String, dynamic> extra = const {},
}) => MediaItem(id: id, title: title, kind: ContentKind.movie, extra: extra);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('keeps the first playable item for each movie in provider order', () {
    final first = movie('a', 'Demo Flight (2026)');
    final other = movie('b', '[4K] Another Film');
    final episode = first.copyWith(kind: ContentKind.episode);
    final items = [
      first,
      other,
      movie('c', 'Demo Flight (2026) 720p'),
      movie('d', 'another film'),
      episode,
      movie('e', '4K | DEMO  FLIGHT (2026)'),
    ];
    expect(groupMovieVersions(items), [first, other, episode]);
    expect(items, hasLength(6));
  });

  test('uses the original provider title and explicit resolution tags', () {
    final translated = movie(
      'a',
      'Inny tytuł',
      extra: {'providerTitle': 'Film [UHD]'},
    );
    final standard = movie('b', 'Film', extra: {'resolution': '1920x1080'});
    expect(sameMovieVersionGroup(standard, translated), isTrue);
    expect(movieQualityLabel(translated), '4K');
    expect(movieQualityLabel(standard), 'FHD');
    expect(
      movieQualityLabel(
        standard.copyWith(
          kind: ContentKind.episode,
          extra: {'quality': '720p'},
        ),
      ),
      'HD',
    );
    expect(movieQualityLabel(movie('x', 'Shadow 4Kids HDR')), isNull);
  });

  test('matches catalog TMDB IDs to details, including after enrichment', () {
    final catalog = movie('a', 'Film', extra: {'tmdb': 123});
    final details = movie(
      'b',
      'Film',
      extra: {
        'details': {
          'info': {'tmdb_id': '123'},
        },
      },
    ).copyWith(providerId: 'other-metadata-id');
    expect(sameMovieVersionGroup(catalog, details), isTrue);
    final other = movie('c', 'Film (4K)', extra: {'tmdb': '456'});
    final missing = movie('d', 'Film (4K)', extra: {'tmdb': '0'});
    expect(sameMovieVersionGroup(catalog, other), isFalse);
    expect(sameMovieVersionGroup(catalog, missing), isTrue);
    final unknown = movie('f', 'Film', extra: {'tmdb': 'N/A'});
    expect(sameMovieVersionGroup(unknown, unknown.copyWith(id: 'g')), isFalse);
  });

  test(
    'keeps ambiguous titles, cuts, languages and unrelated metadata separate',
    () {
      final original = movie('a', 'Home');
      final uhd = movie('b', 'Home 4K');
      for (final other in [
        movie('c', 'Home'),
        movie('d', 'Home Extended 4K'),
        movie('e', 'Home 4K [PL]'),
        movie('f', 'Home 4K', extra: {'audio_language': 'PL'}),
        movie('g', 'Home 4K', extra: {'audio_codec': 'DTS'}),
        movie('h', 'Home 4K', extra: {'source_id': 'other'}),
        movie('i', 'Home 4K', extra: {'edition': 'Extended'}),
      ]) {
        expect(
          sameMovieVersionGroup(original, other),
          isFalse,
          reason: other.id,
        );
      }
      final known = original.copyWith(year: '2000', providerId: '37');
      expect(
        sameMovieVersionGroup(known, uhd.copyWith(year: '2021-08-01')),
        isFalse,
      );
      expect(
        sameMovieVersionGroup(known, uhd.copyWith(providerId: '38')),
        isFalse,
      );
      expect(
        groupMovieVersions([
          original,
          uhd.copyWith(year: '2000'),
          uhd.copyWith(id: 'remake', year: '2021'),
        ]),
        hasLength(2),
      );
    },
  );

  test(
    'one source can offer cached streams from other pages and categories',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = await AppDatabase.openAt(inMemoryDatabasePath);
      addTearDown(db.close);
      const kind = ContentKind.movie;
      final base = movie(
        '1',
        'Demo Flight (2026)',
      ).copyWith(categoryId: 'movies');
      final hd = movie(
        '2',
        'Demo Flight (2026) 720p',
        extra: {'url': 'https://example.test/hd'},
      ).copyWith(categoryId: 'hd');
      final uhd = movie(
        '3',
        '4K | Demo Flight (2026)',
      ).copyWith(categoryId: '4k');
      await db.replaceMediaLibrary('one', kind, [], [base], totalPages: 2);
      await db.appendMediaItems(
        'one',
        kind,
        [hd, uhd, movie('4', 'Demo Flight (1999) 4K')],
        loadedPages: 2,
        totalPages: 2,
      );
      await db.replaceMediaLibrary('two', kind, [], [
        uhd.copyWith(id: 'other'),
      ]);
      await db.replaceMediaLibrary('one', ContentKind.series, [], [
        uhd.copyWith(id: 'show', kind: ContentKind.series),
      ]);

      final selected = uhd.copyWith(
        title: 'Lot',
        providerId: '523',
        year: '2026',
        extra: {'providerTitle': uhd.title},
      );
      await db.updateMediaDisplayFields('one', [selected]);
      final versions = await movieVersions(db, 'one', selected);
      expect(versions.first, same(selected));
      expect(versions.map((item) => item.id), ['3', '1', '2']);
      expect((await movieVersions(db, 'one', base)).map((item) => item.id), [
        '1',
        '2',
        '3',
      ]);
      expect(db.vault.decryptCount, 0);
      expect(
        (await db.revealMediaItem(versions.last)).extra['url'],
        'https://example.test/hd',
      );
      expect(await db.countMediaItems('one', kind), 4);
    },
  );

  test('narrows non-ASCII titles and keeps a translated stream with the same catalog ID', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = await AppDatabase.openAt(inMemoryDatabasePath);
    addTearDown(db.close);
    final original = movie('base', 'ŁÓDŹ', extra: {'tmdb': 42});
    final translated = movie(
      'other',
      'The Boat',
      extra: {'providerTitle': 'Łódź (4K)', 'tmdb': 42},
    ).copyWith(providerId: 'other-metadata-id');
    await db.replaceMediaLibrary('one', ContentKind.movie, [], [
      original,
      movie('unrelated', 'Łady'),
      translated,
    ]);
    expect(
      (await db.readMovieCandidates('one', 'łódź')).map((item) => item.id),
      ['base', 'other'],
    );
    expect((await movieVersions(db, 'one', original)).map((item) => item.id), [
      'base',
      'other',
    ]);
  });

  test('renamed streams retain catalog identity regardless of enriched provider IDs', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = await AppDatabase.openAt(inMemoryDatabasePath);
    addTearDown(db.close);
    final selected = movie(
      'a',
      'Flight HD',
      extra: {'tmdb': 123},
    ).copyWith(providerId: '123');
    final dubbed = movie(
      'b',
      'Lot',
      extra: {'tmdb': 123, 'providerTitle': 'Flight UHD'},
    ).copyWith(providerId: 'tt456');
    final plain = movie(
      'c',
      'Lot',
      extra: {'tmdb': 123, 'providerTitle': 'Flight'},
    );
    await db.replaceMediaLibrary('one', ContentKind.movie, [], [
      selected,
      dubbed,
      plain,
    ]);
    final versions = await movieVersions(db, 'one', selected);
    expect(versions.map((item) => item.id), ['a', 'b', 'c']);
  });

  test('hidden candidates cannot exclude a visible version by year', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = await AppDatabase.openAt(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.replaceMediaLibrary('one', ContentKind.movie, [], [
      movie('hidden', 'Film 4K').copyWith(year: '1997'),
      movie('visible', 'Film HD').copyWith(year: '2022'),
    ]);
    final versions = await movieVersions(
      db,
      'one',
      movie('a', 'Film'),
      visible: (item) => item.id != 'hidden',
    );
    expect(versions.map((item) => item.id), ['a', 'visible']);
  });

  test('long provider title cannot exceed SQLite pattern limits', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = await AppDatabase.openAt(inMemoryDatabasePath);
    addTearDown(db.close);
    final title = 'x' * 16000;
    await db.replaceMediaLibrary('one', ContentKind.movie, [], [
      movie('b', '$title 4K'),
    ]);
    final versions = await movieVersions(db, 'one', movie('a', title));
    expect(versions.map((item) => item.id), ['a', 'b']);
  });
}
