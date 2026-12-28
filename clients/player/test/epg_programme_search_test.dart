import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/programme_search.dart';
import 'package:iptvs/sources/epg_mapping.dart';
import 'package:iptvs/sources/source.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/historical_database_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('iptvs_epg_search'));
  tearDown(() => temp.deleteSync(recursive: true));

  Programme programme(
    String channel,
    String title, {
    String? description,
    int start = 1000,
  }) => Programme(
    channelId: channel,
    start: DateTime.fromMillisecondsSinceEpoch(start, isUtc: true),
    stop: DateTime.fromMillisecondsSinceEpoch(start + 1000, isUtc: true),
    title: title,
    description: description,
  );

  Future<void> seed(AppDatabase db) async {
    await db.replaceLibrary('s', 'Source', const [], const [
      Channel(id: 'a', name: 'Public channel'),
      Channel(id: 'b', name: 'Hidden channel'),
    ]);
    await db.replaceLibrary('other', 'Other source', const [], const [
      Channel(id: 'a', name: 'Other channel'),
    ]);
  }

  for (final engine in ProgrammeSearchEngine.values) {
    test('$engine reuses unchanged rows across streamed refreshes', () async {
      final path = '${temp.path}/db';
      final db = await AppDatabase.openAt(path, searchEngine: engine);
      addTearDown(db.close);
      await seed(db);
      final keep = programme('a', 'Unchanged');
      await db.replaceEpg('s', [
        programme('a', 'Expired', start: 0),
        keep,
        programme('b', 'News', description: 'Yesterday'),
      ]);
      await db.replaceEpg('other', [keep]);
      final raw = await databaseFactoryFfi.openDatabase(path);
      Future<List<int>> ids() async => [
        for (final row in await raw.rawQuery(
          "SELECT rowid FROM programmes WHERE source_id='s' AND title='Unchanged'",
        ))
          row['rowid'] as int,
      ];
      final original = (await ids()).single;
      await db.replaceEpgStream(
        's',
        Stream.fromIterable([
          [keep, programme('b', 'News', description: 'Today')],
          [keep],
        ]),
      );
      expect(await ids(), contains(original));
      expect(await ids(), hasLength(2));
      expect(await db.searchProgrammes('unchanged'), hasLength(3));
      expect(await db.searchProgrammes('expired'), isEmpty);
      expect(await db.searchProgrammes('yesterday'), isEmpty);
      expect(await db.searchProgrammes('today'), hasLength(1));
    });

    test(
      '$engine indexes titles/descriptions and replaces atomically',
      () async {
        final db = await AppDatabase.openAt(
          '${temp.path}/db',
          searchEngine: engine,
        );
        addTearDown(db.close);
        expect(
          db.programmeSearchEngine.index,
          greaterThanOrEqualTo(engine.index),
        );
        await seed(db);
        await db.replaceEpg('s', [
          programme(
            'a',
            'Space News',
            description: 'A telescope discovers Mars',
          ),
          programme('b', 'Space History', description: 'Mars exploration'),
        ]);
        await db.replaceEpg('other', [programme('a', 'Space News')]);

        final found = await db.searchProgrammes('telescope mar', sourceId: 's');
        expect(found.single.programme.title, 'Space News');
        expect(found.single.channel.name, 'Public channel');
        expect(found.single.sourceName, 'Source');
        expect((await db.searchProgrammes('space')).length, 3);
        expect(
          await db.searchProgrammes(
            'space',
            sourceId: 's',
            allowedChannelIds: {},
          ),
          isEmpty,
        );
        expect(
          (await db.searchProgrammes(
            'SPACE',
            sourceId: 's',
            allowedChannelIds: {'a'},
          )).length,
          1,
        );
        expect(
          await db.searchProgrammes(
            'space',
            from: DateTime.fromMillisecondsSinceEpoch(5000),
          ),
          isEmpty,
        );
        for (final query in [
          '"',
          '*) : (',
          'news" OR title:* - (',
          'NEAR(news)',
          "' ; DROP TABLE programmes; --",
        ]) {
          await db.searchProgrammes(query, sourceId: 's');
        }
        expect((await db.readChannels('s')).length, 2);

        Stream<List<Programme>> broken() async* {
          yield [programme('a', 'Should Roll Back')];
          throw StateError('provider disconnected');
        }

        await expectLater(db.replaceEpgStream('s', broken()), throwsStateError);
        expect((await db.searchProgrammes('space', sourceId: 's')).length, 2);
        expect(await db.searchProgrammes('roll', sourceId: 's'), isEmpty);
        await db.replaceEpgStream(
          's',
          Stream.value([programme('a', 'Fresh Documentary')]),
        );
        expect(await db.searchProgrammes('space', sourceId: 's'), isEmpty);
        expect(
          (await db.searchProgrammes('document', sourceId: 's')).length,
          1,
        );
        await db.replaceEpg('s', []);
        expect(await db.searchProgrammes('fresh', sourceId: 's'), isEmpty);
        expect((await db.searchProgrammes('space')).length, 1);
      },
    );
  }

  test('large channel searches see the committed guide during import', () async {
    final db = await AppDatabase.openAt('${temp.path}/import');
    addTearDown(db.close);
    await seed(db);
    await db.replaceEpg('s', [
      programme('b', 'News hidden'),
      programme('a', 'News first'),
      programme('a', 'News second'),
    ]);
    final started = Completer<void>();
    final resume = Completer<void>();
    Stream<List<Programme>> stalled() async* {
      started.complete();
      await resume.future;
      yield [programme('a', 'News replacement')];
    }

    final importing = db.replaceEpgStream('s', stalled());
    try {
      await started.future;
      for (final count in [400, 401, 1000, 50000]) {
        final hits = await db.searchProgrammes(
          'news',
          sourceId: 's',
          allowedChannelIds: {for (var i = 1; i < count; i++) 'missing-$i', 'a'},
          limit: 1,
        ).timeout(const Duration(seconds: 3));
        expect(hits.single.programme.title, 'News first');
      }
    } finally {
      resume.complete();
      await importing;
    }
  });

  test(
    'channel policy is applied before the result limit across search pages',
    () async {
      final db = await AppDatabase.openAt('${temp.path}/db');
      addTearDown(db.close);
      await seed(db);
      await db.replaceEpg('s', [
        for (var i = 0; i < 260; i++) programme('b', 'Daily News', start: i),
        programme('a', 'Daily News', start: 500),
      ]);
      final results = await db.searchProgrammes(
        'news',
        sourceId: 's',
        allowedChannelIds: {'a'},
        limit: 1,
      );
      expect(results.single.channel.id, 'a');
    },
  );

  test(
    'large channel policies keep concurrent searches isolated before limiting',
    () async {
      final path = '${temp.path}/large-policies';
      final db = await AppDatabase.openAt(path);
      addTearDown(db.close);
      await seed(db);
      await db.replaceEpg('s', [
        for (var i = 0; i < 260; i++) programme('b', 'Daily News', start: i),
        programme('a', 'Daily News', start: 500),
      ]);
      final public = {
        for (var i = 0; i < 1200; i++) 'missing-public-$i',
        'a',
      };
      final hidden = {
        for (var i = 0; i < 400; i++) 'missing-hidden-$i',
        'b',
        for (var i = 400; i < 1200; i++) 'missing-hidden-$i',
      };
      final results = await Future.wait([
        db.searchProgrammes(
          'news',
          sourceId: 's',
          allowedChannelIds: public,
          limit: 1,
        ),
        db.searchProgrammes(
          'news',
          sourceId: 's',
          allowedChannelIds: hidden,
          limit: 1,
        ),
      ]);
      expect(results[0].single.channel.id, 'a');
      expect(results[1].single.channel.id, 'b');
      final unusualIds = {...public, 'b\u0000suffix', "b' OR 1=1 --", 'łódź'};
      final hits = await db.searchProgrammes(
        'news',
        sourceId: 's',
        allowedChannelIds: unusualIds,
        limit: 1,
      );
      expect(hits.single.channel.id, 'a');
    },
  );

  test('failed search cannot affect the next channel policy', () async {
    final path = '${temp.path}/failed-policy';
    final db = await AppDatabase.openAt(path);
    addTearDown(db.close);
    await seed(db);
    await db.replaceEpg('s', [
      programme('a', 'Daily News'),
      programme('b', 'Daily News'),
    ]);
    final allowed = {'a', for (var i = 0; i < 1200; i++) 'missing-$i'};
    expect(
      (await db.searchProgrammes(
        'news',
        sourceId: 's',
        allowedChannelIds: allowed,
      )).single.channel.id,
      'a',
    );
    final raw = await databaseFactoryFfi.openDatabase(path);
    await raw.update(
      'channels',
      {'extra': 'malformed provider JSON'},
      where: 'source_id = ? AND id = ?',
      whereArgs: ['s', 'a'],
    );
    await expectLater(
      db.searchProgrammes('news', sourceId: 's', allowedChannelIds: allowed),
      throwsFormatException,
    );
    expect(
      (await db.searchProgrammes(
        'news',
        sourceId: 's',
        allowedChannelIds: {'b', for (var i = 0; i < 1200; i++) 'missing-$i'},
      )).single.channel.id,
      'b',
    );
  });

  test(
    'released v12 guide is searchable after migration and repeated upgrade',
    () async {
      final path = '${temp.path}/legacy';
      await createReleasedDatabaseFixture(path, 12);
      var db = await AppDatabase.openAt(path);
      expect(
        (await db.searchProgrammes('fixture programme')).single.channel.id,
        'channel-1',
      );
      await db.setEpgMapping(
        'released-source',
        const EpgChannelOverride(channelId: 'channel-1', offsetMinutes: 60),
      );
      await db.close();
      final raw = await databaseFactoryFfi.openDatabase(path);
      await raw.setVersion(14);
      await raw.close();
      db = await AppDatabase.openAt(path);
      expect(
        (await db.readEpgMappings('released-source')).single.offsetMinutes,
        60,
      );
      expect(
        (await db.searchProgrammes('fixture')).single.programme.title,
        'Fixture Programme',
      );
      await db.close();
    },
  );

  test('FTS update/delete triggers remove old terms', () async {
    for (final engine in [
      ProgrammeSearchEngine.fts5,
      ProgrammeSearchEngine.fts4,
    ]) {
      final path = '${temp.path}/${engine.name}';
      var db = await AppDatabase.openAt(path, searchEngine: engine);
      if (db.programmeSearchEngine != engine) {
        // This Windows DLL ships FTS5 without FTS4. The indexed fallback is
        // covered above; do not assume a module just because FTS5 is present.
        await db.close();
        continue;
      }
      await seed(db);
      await db.replaceEpg('s', [programme('a', 'Old Term')]);
      await db.close();
      final raw = await databaseFactoryFfi.openDatabase(path);
      await raw.update(
        'programmes',
        {'title': 'New Story'},
        where: 'source_id = ?',
        whereArgs: ['s'],
      );
      await raw.close();
      db = await AppDatabase.openAt(path);
      expect(await db.searchProgrammes('old'), isEmpty);
      expect((await db.searchProgrammes('story')).length, 1);
      await db.close();
    }
  });

  test(
    'token fallback rebuilds after an older writer replaces the guide',
    () async {
      final path = '${temp.path}/older-writer';
      var db = await AppDatabase.openAt(
        path,
        searchEngine: ProgrammeSearchEngine.tokens,
      );
      await seed(db);
      await db.replaceEpg('s', [programme('a', 'Original Schedule')]);
      await db.close();
      final older = await databaseFactoryFfi.openDatabase(path);
      await older.delete(
        'programmes',
        where: 'source_id = ?',
        whereArgs: ['s'],
      );
      await older.insert('programmes', {
        'source_id': 's',
        'channel_id': 'a',
        'start': 1000,
        'stop': 2000,
        'title': 'Older Build Update',
        'description': 'Replacement without the newer Dart tokenizer',
      });
      await older.setVersion(14);
      await older.close();
      db = await AppDatabase.openAt(path);
      addTearDown(db.close);
      expect(db.programmeSearchEngine, ProgrammeSearchEngine.tokens);
      expect(await db.searchProgrammes('original'), isEmpty);
      expect(
        (await db.searchProgrammes('older update')).single.programme.title,
        'Older Build Update',
      );
    },
  );
}
