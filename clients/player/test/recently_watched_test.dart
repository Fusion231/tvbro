import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/recently_watched_store.dart';
import 'package:iptvs/screens/library_home_view.dart';
import 'package:iptvs/screens/recently_watched_view.dart';
import 'package:iptvs/sources/demo_source.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/theme.dart';

class _HistoryDatabase implements AppDatabase {
  final channel = const Channel(id: 'tv', name: 'News TV');
  final movie = const MediaItem(
    id: 'film',
    title: 'Movie',
    kind: ContentKind.movie,
  );
  final episode = const MediaItem(
    id: 'episode',
    title: 'Series · S01E02',
    kind: ContentKind.episode,
  );
  final episodes = <MediaItem>[];
  final parents = <MediaItem>[];
  final reads = <ContentKind, List<List<String>>>{};
  final positions = <PlaybackPosition>[];

  @override
  Future<List<Channel>> readChannelsByIds(
    String sourceId,
    List<String> ids,
  ) async {
    reads.putIfAbsent(ContentKind.live, () => []).add(ids);
    return [if (ids.contains(channel.id)) channel];
  }

  @override
  Future<List<MediaItem>> readMediaItemsByIds(
    String sourceId,
    ContentKind kind,
    List<String> ids,
  ) async {
    if (ids.isNotEmpty) reads.putIfAbsent(kind, () => []).add(ids);
    return [
      for (final item in [movie, episode, ...episodes, ...parents])
        if (item.kind == kind && ids.contains(item.id)) item,
    ];
  }

  @override
  Future<List<PlaybackPosition>> readRecentPositions(
    String sourceId, {
    int limit = 20,
  }) async => positions;

  @override
  Future<Map<String, PlaybackPosition>> readEpisodePlaybackPositions(
    String sourceId,
    List<String> itemIds,
  ) async => {for (final item in positions) if (itemIds.contains(item.itemId)) item.itemId: item};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HistoryRepository extends LibraryRepository {
  _HistoryRepository(_HistoryDatabase db) : super(source: DemoSource(), db: db);

  @override
  Future<MediaLibrarySnapshot> loadMedia(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    bool forceRefresh = false,
    bool enrichChildren = true,
    void Function(MediaLibrarySnapshot)? onCachedPreview,
  }) async {
    final catalog = db as _HistoryDatabase;
    return MediaLibrarySnapshot(
      kind: kind,
      categories: const [],
      items: [
        for (final item in [...catalog.parents, ...catalog.episodes])
          if (item.kind == kind && item.parentId == parent?.id) item,
      ],
      fromCache: true,
      syncedAt: null,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('Home batches history and resume rows by kind on each visit', (
    tester,
  ) async {
    final db = _HistoryDatabase();
    final store = RecentlyWatchedStore();
    final repo = LibraryRepository(source: DemoSource(), db: db);
    addTearDown(store.dispose);
    addTearDown(repo.source.dispose);
    for (var i = 0; i < 20; i++) {
      await store.record(
        repo.source.id,
        ContentKind.live,
        i == 19 ? 'tv' : '$i',
      );
      db.positions.add(
        PlaybackPosition(
          kind: ContentKind.movie,
          itemId: i == 19 ? 'film' : '$i',
          position: const Duration(minutes: 1),
          duration: const Duration(hours: 1),
          updatedAt: DateTime(2020, 1, i + 1),
        ),
      );
    }
    for (var visit = 0; visit < 2; visit++) {
      db.reads.clear();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RecentlyWatchedView(
              key: ValueKey(visit),
              repo: repo,
              store: store,
              channelAllowed: (_) => true,
              mediaAllowed: (_) => true,
              onPlayChannel: (_) {},
              onPlayMedia: (_) {},
              onContinueSeries: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(find.text('News TV')).dx,
        lessThan(tester.getCenter(find.text('Movie')).dx),
      );
      for (final kind in [ContentKind.live, ContentKind.movie]) {
        expect(db.reads[kind], hasLength(1));
        expect(db.reads[kind]!.single, hasLength(20));
      }
    }
  });

  test(
    'mixed history survives reopening, deduplicates and stays bounded',
    () async {
      final store = RecentlyWatchedStore();
      await Future.wait([
        store.record('source', ContentKind.live, 'tv'),
        store.record('source', ContentKind.movie, 'film'),
        store.record('source', ContentKind.episode, 'episode'),
        store.record('source', ContentKind.live, 'tv'),
      ]);
      final reopened = RecentlyWatchedStore();
      expect((await reopened.read('source')).map((e) => e.itemId), [
        'tv',
        'episode',
        'film',
      ]);
      expect(await reopened.read('another-source'), isEmpty);
      for (var i = 0; i < 25; i++) {
        await store.record('source', ContentKind.movie, '$i');
      }
      final entries = await store.read('source');
      expect(entries.length, RecentlyWatchedStore.limit);
      expect(entries.first.itemId, '24');
      store.dispose();
      reopened.dispose();
    },
  );

  test('history stays with the profile that opened the store', () async {
    const storage = FlutterSecureStorage();
    await storage.write(key: 'active_local_profile_id', value: 'one');
    final first = RecentlyWatchedStore();
    await first.record('source', ContentKind.movie, 'first');
    await storage.write(key: 'active_local_profile_id', value: 'two');
    final second = RecentlyWatchedStore();
    expect(await second.read('source'), isEmpty);
    await first.record('source', ContentKind.live, 'late-write');
    expect(await second.read('source'), isEmpty);
    await storage.write(key: 'active_local_profile_id', value: 'one');
    final restored = RecentlyWatchedStore();
    expect((await restored.read('source')).map((e) => e.itemId), [
      'late-write',
      'first',
    ]);
    first.dispose();
    second.dispose();
    restored.dispose();
  });

  testWidgets('history shows one series card and plays its latest episode', (
    tester,
  ) async {
    final store = RecentlyWatchedStore();
    final db = _HistoryDatabase();
    final repo = LibraryRepository(source: DemoSource(), db: db);
    const earlier = MediaItem(
      id: 'old',
      title: 'Old episode',
      kind: ContentKind.episode,
      parentId: 's1',
    );
    const latest = MediaItem(
      id: 'new',
      title: 'Latest episode',
      kind: ContentKind.episode,
      parentId: 's2',
    );
    db.episodes.addAll([earlier, latest]);
    db.parents.addAll(const [
      MediaItem(
        id: 's1',
        title: 'Season 1',
        kind: ContentKind.season,
        parentId: 'series',
      ),
      MediaItem(
        id: 's2',
        title: 'Season 2',
        kind: ContentKind.season,
        parentId: 'series',
      ),
      MediaItem(id: 'series', title: 'Family series', kind: ContentKind.series),
    ]);
    await store.record(repo.source.id, ContentKind.episode, earlier.id);
    await store.record(repo.source.id, ContentKind.movie, db.movie.id);
    await store.record(repo.source.id, ContentKind.episode, latest.id);
    final selected = <MediaItem>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecentlyWatchedView(
            repo: repo,
            store: store,
            channelAllowed: (_) => true,
            mediaAllowed: (_) => true,
            onPlayChannel: (_) {},
            onPlayMedia: selected.add,
            onContinueSeries: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Old episode'), findsNothing);
    expect(find.text('Family series'), findsOneWidget);
    expect(find.text('Movie'), findsOneWidget);
    await tester.tap(find.text('Family series'));
    expect(selected, [latest]);
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
    await repo.source.dispose();
  });

  testWidgets('a watched season finale continues at the next season premiere', (
    tester,
  ) async {
    final store = RecentlyWatchedStore();
    final db = _HistoryDatabase();
    final repo = _HistoryRepository(db);
    const finale = MediaItem(
      id: 'finale',
      title: 'Season finale',
      kind: ContentKind.episode,
      parentId: 's1',
      seasonNumber: 1,
      episodeNumber: 8,
    );
    const premiere = MediaItem(
      id: 'premiere',
      title: 'Season premiere',
      kind: ContentKind.episode,
      parentId: 's2',
      seasonNumber: 2,
      episodeNumber: 1,
    );
    db.episodes.addAll([finale, premiere]);
    db.parents.addAll(const [
      MediaItem(
        id: 's1',
        title: 'Season 1',
        kind: ContentKind.season,
        parentId: 'series',
        seasonNumber: 1,
      ),
      MediaItem(
        id: 's2',
        title: 'Season 2',
        kind: ContentKind.season,
        parentId: 'series',
        seasonNumber: 2,
      ),
      MediaItem(id: 'series', title: 'Family series', kind: ContentKind.series),
    ]);
    db.positions.add(PlaybackPosition(
      kind: ContentKind.episode,
      itemId: finale.id,
      position: const Duration(minutes: 20),
      duration: const Duration(minutes: 20),
      updatedAt: DateTime(2026),
    ));
    await store.record(repo.source.id, ContentKind.episode, finale.id);
    final selected = <MediaItem>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecentlyWatchedView(
            repo: repo,
            store: store,
            channelAllowed: (_) => true,
            mediaAllowed: (_) => true,
            onPlayChannel: (_) {},
            onPlayMedia: (item) => fail('Unexpected replay of ${item.id}'),
            onContinueSeries: selected.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Continue watching S2E1'), findsOneWidget);
    await tester.tap(find.text('Continue watching S2E1'));
    expect(selected.map((item) => item.id), ['premiere']);
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
    await repo.source.dispose();
  });

  testWidgets('TV history shows live and episode details with saved progress', (
    tester,
  ) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    final store = RecentlyWatchedStore();
    final db = _HistoryDatabase();
    final repo = LibraryRepository(source: DemoSource(), db: db);
    addTearDown(store.dispose);
    addTearDown(repo.source.dispose);
    db.episodes.add(
      const MediaItem(
        id: 'new',
        title: 'The storm',
        parentId: 'series',
        kind: ContentKind.episode,
        seasonNumber: 1,
        episodeNumber: 2,
      ),
    );
    db.parents.add(
      const MediaItem(
        id: 'series',
        title: 'Family series',
        kind: ContentKind.series,
      ),
    );
    await store.record(repo.source.id, ContentKind.episode, 'new');
    await store.record(repo.source.id, ContentKind.live, 'tv');
    db.positions.add(
      PlaybackPosition(
        kind: ContentKind.episode,
        itemId: 'new',
        position: const Duration(minutes: 8),
        duration: const Duration(minutes: 40),
        updatedAt: DateTime(2020),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecentlyWatchedView(
            repo: repo,
            store: store,
            channelAllowed: (_) => true,
            mediaAllowed: (_) => true,
            onPlayChannel: (_) {},
            onPlayMedia: (_) {},
            onContinueSeries: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Family series'), findsOneWidget);
    expect(find.text('S01E02 · 32 min left'), findsOneWidget);
    expect(find.text('Live'), findsOneWidget);
    final progress = find.byType(LinearProgressIndicator);
    expect(
      tester.widget<LinearProgressIndicator>(progress).value,
      closeTo(.2, .001),
    );
    final still = tester.getSize(
      find.descendant(
        of: find.byKey(const ValueKey('recent-episode-new')),
        matching: find.byType(ClipRRect),
      ),
    );
    expect(still.aspectRatio, closeTo(16 / 9, .01));
  });

  for (final (size, television) in const [
    (Size(360, 800), false),
    (Size(640, 360), true),
    (Size(768, 432), true),
    (Size(960, 540), true),
    (Size(1280, 720), true),
  ]) {
    testWidgets('home history fits at $size and opens each content kind', (
      tester,
    ) async {
      debugIsTelevision = television;
      addTearDown(() => debugIsTelevision = false);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final store = RecentlyWatchedStore();
      final db = _HistoryDatabase();
      final repo = LibraryRepository(source: DemoSource(), db: db);
      final nodes = {
        for (final kind in [
          ContentKind.live,
          ContentKind.movie,
          ContentKind.series,
        ])
          kind: FocusNode(),
      };
      final favorites = FocusNode();
      final selected = <Object>[];
      await store.record(repo.source.id, ContentKind.movie, 'film');
      await store.record(repo.source.id, ContentKind.episode, 'episode');
      await store.record(repo.source.id, ContentKind.live, 'tv');
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: SafeArea(
            minimum: television
                ? EdgeInsets.symmetric(
                    horizontal: size.width * 0.035,
                    vertical: size.height * 0.035,
                  )
                : EdgeInsets.zero,
            child: Scaffold(
              appBar: television ? AppBar(toolbarHeight: 48) : null,
              body: LibraryHomeView(
                onSelected: (_) {},
                focusNodes: nodes,
                onFavoritesSelected: () {},
                favoritesFocusNode: favorites,
                onMultiViewSelected: television ? () {} : null,
                recentlyWatched: RecentlyWatchedView(
                  repo: repo,
                  store: store,
                  channelAllowed: (_) => true,
                  mediaAllowed: (_) => true,
                  onPlayChannel: selected.add,
                  onPlayMedia: selected.add,
                  onContinueSeries: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (television) {
        expect(
          tester
              .getCenter(find.byKey(const ValueKey('recent-episode-episode')))
              .dx,
          closeTo(
            tester.getCenter(find.byKey(const ValueKey('home-movie'))).dx,
            1,
          ),
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('recent-live-tv'))).bottom,
          lessThanOrEqualTo(size.height * 0.965),
          reason: 'The first history card should clear the TV safe margin.',
        );
      }
      for (final key in [
        'recent-live-tv',
        'recent-episode-episode',
        'recent-movie-film',
      ]) {
        final card = find.byKey(ValueKey(key));
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        await tester.tap(card);
      }
      expect(selected, [db.channel, db.episode, db.movie]);
      expect(tester.takeException(), isNull);
      // The TV remote can move from the last home tile into history.
      favorites.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(selected.length, 4);
      await tester.pumpWidget(const SizedBox.shrink());
      for (final node in nodes.values) {
        node.dispose();
      }
      favorites.dispose();
      store.dispose();
      await repo.source.dispose();
    });
  }

  testWidgets(
    'missing and protected items are hidden; new playback refreshes the rail',
    (tester) async {
      final store = RecentlyWatchedStore();
      final db = _HistoryDatabase();
      final repo = LibraryRepository(source: DemoSource(), db: db);
      await store.record(repo.source.id, ContentKind.movie, 'removed');
      await store.record(repo.source.id, ContentKind.live, 'tv');
      Widget home(int visit) => MaterialApp(
        home: Scaffold(
          body: RecentlyWatchedView(
            key: ValueKey((repo, visit)),
            repo: repo,
            store: store,
            channelAllowed: (_) => false,
            mediaAllowed: (_) => true,
            onPlayChannel: (_) {},
            onPlayMedia: (_) {},
            onContinueSeries: (_) {},
          ),
        ),
      );
      await tester.pumpWidget(home(0));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('recent-live-tv')), findsNothing);
      await store.record(repo.source.id, ContentKind.movie, 'film');
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('recent-movie-film')), findsOneWidget);
      final playbackStore = RecentlyWatchedStore();
      await playbackStore.record(
        repo.source.id,
        ContentKind.episode,
        'episode',
      );
      await tester.pumpWidget(home(1));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('recent-episode-episode')),
        findsOneWidget,
      );
      playbackStore.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
      await repo.source.dispose();
    },
  );
}
