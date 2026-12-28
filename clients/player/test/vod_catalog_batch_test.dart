import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/sources/source.dart';
// ignore: depend_on_referenced_packages
import 'package:sqflite_common/sqflite_logger.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<SqfliteLoggerBatchEvent> batches;
  late DatabaseFactory factory;
  late String path;
  late AppDatabase db;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp(
      'vod_catalog_batch',
    );
    addTearDown(() => directory.delete(recursive: true));
    path = '${directory.path}/catalog.db';
    batches = [];
    // Observe real batch commits through sqflite's test logger.
    // ignore: experimental_member_use
    factory = SqfliteDatabaseFactoryLogger(
      databaseFactoryFfi,
      options: SqfliteLoggerOptions(
        log: (event) {
          if (event is SqfliteLoggerBatchEvent) batches.add(event);
        },
      ),
    );
    db = await AppDatabase.openAt(path, factory: factory);
    addTearDown(db.close);
    batches.clear();
  });

  test('TV catalog pages use added dates, with provider order for ties and undated titles', () async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    for (final kind in [ContentKind.movie, ContentKind.series]) {
      final dates = [
        null,
        '1750000000',
        1760000000000,
        '1760000000',
        'invalid',
      ];
      await db.replaceMediaLibrary('source', kind, const [], [
        for (var i = 0; i < dates.length; i++)
          MediaItem(
            id: '$i',
            kind: kind,
            title: 'Title ${9 - i}',
            extra: {'added': dates[i]},
          ),
      ], completeCatalog: true);
      final page = await db.readMediaItems('source', kind, limit: 2);
      final rest = await db.readMediaItems('source', kind, offset: 2);
      expect(page.map((item) => item.id), ['2', '3']);
      expect(rest.map((item) => item.id), ['1', '0', '4']);
    }
  });

  test(
    'a complete VOD catalog uses batches of at most 500 operations',
    () async {
      const kind = ContentKind.series;
      final categories = List.generate(
        501,
        (i) =>
            MediaCategory(id: 'category-$i', title: 'Category $i', kind: kind),
      );
      final items = List.generate(
        501,
        (i) => MediaItem(id: 'series-$i', title: 'Series $i', kind: kind),
      );
      final seasons = List.generate(
        499,
        (i) => MediaItem(
          id: 'season-$i',
          title: 'Season $i',
          kind: ContentKind.season,
        ),
      );

      await db.replaceMediaLibrary(
        'source',
        kind,
        categories,
        items,
        completeCatalog: true,
        refreshSeriesChildren: true,
        seriesChildren: {
          'series-0': seasons,
          'series-1': const [
            MediaItem(
              id: 'last-season',
              title: 'Final season',
              kind: ContentKind.season,
            ),
          ],
        },
      );

      expect(batches.map((event) => event.operations.length), [
        500,
        500,
        4,
        500,
        2,
      ]);
      final transaction = batches.first.client;
      expect(transaction, isA<Transaction>());
      expect(
        batches.map((event) => event.client),
        everyElement(same(transaction)),
      );
      expect(
        (await db.readMediaCategories(
          'source',
          kind,
        )).map((category) => category.id),
        categories.map((category) => category.id),
      );
      expect(
        (await db.readMediaItems('source', kind)).map((item) => item.id),
        items.map((item) => item.id),
      );
      expect(await db.m3uSeriesCacheComplete('source'), isTrue);
    },
  );

  test('appending VOD pages bounds messages within one transaction', () async {
    const kind = ContentKind.movie;
    final items = List.generate(
      999,
      (i) => MediaItem(id: 'movie-$i', title: 'Movie $i', kind: kind),
    );
    await db.appendMediaItems(
      'source',
      kind,
      items,
      loadedPages: 2,
      totalPages: 3,
    );

    expect(
      batches.map((event) => event.operations.length),
      everyElement(lessThanOrEqualTo(500)),
    );
    expect(
      batches.map((event) => event.client),
      everyElement(same(batches.first.client)),
    );
    expect(await db.countMediaItems('source', kind), items.length);
    final sync = await db.mediaSyncState('source', kind);
    expect(sync?.loadedPages, 2);
    expect(sync?.totalPages, 3);
  });

  test('a failed later VOD batch restores the previous catalog', () async {
    const kind = ContentKind.movie;
    await db.replaceMediaLibrary(
      'source',
      kind,
      const [MediaCategory(id: 'original', title: 'Original', kind: kind)],
      const [MediaItem(id: 'old', title: 'Old movie', kind: kind)],
      completeCatalog: true,
    );
    final before = await db.lastCatalogSynced('source', kind);
    final sqlite = await factory.openDatabase(path);
    await sqlite.execute('''
      CREATE TRIGGER reject_later_vod_row BEFORE INSERT ON media_items
      WHEN NEW.id = 'movie-600'
      BEGIN SELECT RAISE(ABORT, 'rejected VOD row'); END
    ''');
    batches.clear();

    await expectLater(
      db.replaceMediaLibrary(
        'source',
        kind,
        const [
          MediaCategory(id: 'replacement', title: 'Replacement', kind: kind),
        ],
        List.generate(
          602,
          (i) => MediaItem(id: 'movie-$i', title: 'Movie $i', kind: kind),
        ),
        completeCatalog: true,
      ),
      throwsA(isA<DatabaseException>()),
    );

    expect(batches.map((event) => event.operations.length), [500, 0]);
    expect((await db.readMediaItems('source', kind)).single.id, 'old');
    expect(
      (await db.readMediaCategories('source', kind)).single.id,
      'original',
    );
    expect(await db.lastCatalogSynced('source', kind), before);
  });
}
