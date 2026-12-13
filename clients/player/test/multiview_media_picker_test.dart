import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/metadata_provider.dart';
import 'package:iptvs/screens/media_tab_view.dart';
import 'package:iptvs/screens/multiview_media_picker.dart';
import 'package:iptvs/sources/demo_source.dart';
import 'package:iptvs/sources/source.dart';

const _movie = MediaItem(
  id: '1',
  title: 'Movie A',
  kind: ContentKind.movie,
  categoryId: 'featured',
);
const _nextMovie = MediaItem(
  id: '2',
  title: 'Movie B',
  kind: ContentKind.movie,
  categoryId: 'drama',
);
const _thirdMovie = MediaItem(
  id: '3',
  title: 'Movie C',
  kind: ContentKind.movie,
  categoryId: 'drama',
);
const _fourthMovie = MediaItem(
  id: '4',
  title: 'Movie D',
  kind: ContentKind.movie,
  categoryId: 'drama',
);
const _favoriteMovie = MediaItem(
  id: 'favorite',
  title: 'Saved title',
  kind: ContentKind.movie,
);
const _restrictedMovie = MediaItem(
  id: 'hidden',
  title: 'Hidden movie',
  kind: ContentKind.movie,
  categoryId: 'private',
);
const _series = MediaItem(
  id: '1',
  title: 'Series A',
  kind: ContentKind.series,
  categoryId: 'series-private',
);
const _season = MediaItem(
  id: 's',
  title: 'Season A',
  kind: ContentKind.season,
  parentId: '1',
  seasonNumber: 1,
);
const _secondSeason = MediaItem(
  id: 's2',
  title: 'Season B',
  kind: ContentKind.season,
  parentId: '1',
  seasonNumber: 2,
);
const _blocked = MediaItem(
  id: 'blocked',
  title: 'Blocked episode',
  kind: ContentKind.episode,
  parentId: 's',
);
const _episode = MediaItem(
  id: 'e',
  title: 'Episode A',
  kind: ContentKind.episode,
  parentId: 's',
  seasonNumber: 1,
  episodeNumber: 2,
);
const _nextEpisode = MediaItem(
  id: 'e2',
  title: 'Episode B',
  kind: ContentKind.episode,
  parentId: 's',
  seasonNumber: 1,
  episodeNumber: 3,
);

void main() {
  testWidgets('uses bounded local results and skips the playing movie on OK', (
    tester,
  ) async {
    final repo = _Repository(cached: true);
    final result = await _open(
      tester,
      repo,
      ContentKind.movie,
      playing: {(ContentKind.movie, _movie.id)},
    );
    final playingCard = find.widgetWithText(MediaGridTile, 'Movie A');
    expect(playingCard, findsOneWidget);
    expect(tester.widget<MediaGridTile>(playingCard).onTap, isNull);
    final poster = tester.getSize(
      find.descendant(of: playingCard, matching: find.byType(LayoutBuilder)).first,
    );
    expect(poster.aspectRatio, closeTo(MediaGridMetrics.posterAspectRatio, 0.01));
    expect(find.text('Hidden movie'), findsNothing);
    expect(repo.db.readLimits.single, 81);
    expect(repo.source.requests, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(await result(), same(_nextMovie));
    expect(repo.source.resolves, 0);
  });

  testWidgets('uses cached media metadata on the shared movie and series tiles', (
    tester,
  ) async {
    final metadata = _Metadata();
    final repo = _Repository(cached: true, metadataProvider: metadata);
    await _open(tester, repo, ContentKind.movie);

    MediaGridTile tile(String title) => tester.widget<MediaGridTile>(
      find.widgetWithText(MediaGridTile, title),
    );
    expect(tile('Movie A').item.rating, 8.5);
    expect(tile('Movie A').item.year, '2026');
    await tester.tap(find.byKey(const ValueKey('multiview-picker-series')));
    await tester.pumpAndSettle();
    expect(tile('Series A').item.rating, 8.5);
    expect(repo.db.metadataReads, [ContentKind.movie, ContentKind.series]);
    expect(repo.source.requests, isEmpty);
    expect(metadata.searches, 0);
  });

  testWidgets('cold catalogue fetches one page until remote selects more', (
    tester,
  ) async {
    final repo = _Repository(cached: false);
    final result = await _open(tester, repo, ContentKind.movie);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(repo.source.requests, [(ContentKind.movie, 1)]);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(repo.source.requests, [
      (ContentKind.movie, 1),
      (ContentKind.movie, 2),
    ]);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(await result(), same(_nextMovie));
  });

  testWidgets('grid OK selects the card one row below', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = _Repository(cached: true);
    final result = await _open(tester, repo, ContentKind.movie);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(await result(), same(_thirdMovie));
  });

  testWidgets('favorites chip filters to real favorite ids', (tester) async {
    final repo = _Repository(cached: true, withCategories: true);
    await _open(tester, repo, ContentKind.movie);
    await tester.tap(find.text('Favorites'));
    await tester.pumpAndSettle();
    expect(find.text('Movie A'), findsNothing);
    expect(find.text('Saved title'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Featured'));
    await tester.pumpAndSettle();
    expect(find.text('Movie A'), findsOneWidget);
    expect(find.text('Saved title'), findsNothing);
    expect(repo.db.requestedCategoryIds, ['featured', 'featured']);
  });

  testWidgets('cold catalogue requests just its first visible category', (
    tester,
  ) async {
    final repo = _Repository(cached: false, withCategories: true);
    await _open(tester, repo, ContentKind.movie);
    expect(repo.source.requests, [(ContentKind.movie, 1)]);
    expect(repo.source.requestedCategoryIds, ['featured']);
    expect(find.widgetWithText(ChoiceChip, 'Featured'), findsOneWidget);
  });

  testWidgets('inline category list filters the movie catalogue', (
    tester,
  ) async {
    final repo = _Repository(cached: true, withCategories: true);
    await _open(tester, repo, ContentKind.movie);
    final toggle = find.byKey(const ValueKey('multiview-media-category'));
    expect(find.widgetWithText(ChoiceChip, 'All'), findsNothing);
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Featured'))
          .selected,
      isTrue,
    );
    expect(repo.db.requestedCategoryIds, ['featured']);
    expect(find.text('Movie B'), findsNothing);
    final favorites = find.widgetWithText(ChoiceChip, 'Favorites');
    expect(
      tester.getRect(toggle).left,
      greaterThan(tester.getRect(favorites).right),
    );
    expect(tester.getCenter(toggle).dy, tester.getCenter(favorites).dy);
    final filters = find.ancestor(of: toggle, matching: find.byType(Row)).first;
    expect(tester.getRect(toggle).right, closeTo(tester.getRect(filters).right, 1));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final drama = find.byKey(const ValueKey('multiview-media-category-drama'));
    expect(drama, findsOneWidget);
    expect(find.text('Movie A'), findsNothing);
    await tester.tap(drama);
    await tester.pumpAndSettle();
    expect(find.text('Movie A'), findsNothing);
    expect(find.text('Movie B'), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Drama'))
          .selected,
      isTrue,
    );
    expect(repo.db.requestedCategoryIds, ['featured', 'drama']);
    expect(drama, findsNothing);
  });

  testWidgets('Escape closes category options before leaving the picker', (
    tester,
  ) async {
    final repo = _Repository(cached: true, withCategories: true);
    await _open(tester, repo, ContentKind.movie);
    final toggle = find.byKey(const ValueKey('multiview-media-category'));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('multiview-media-category-drama')),
      findsOneWidget,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(toggle, findsOneWidget);
    expect(
      find.byKey(const ValueKey('multiview-media-category-drama')),
      findsNothing,
    );
    expect(find.text('Movie A'), findsOneWidget);
  });

  testWidgets(
    'Android Back closes category options before leaving the picker',
    (tester) async {
      final repo = _Repository(cached: true, withCategories: true);
      final result = await _open(tester, repo, ContentKind.movie);
      await tester.tap(find.byKey(const ValueKey('multiview-media-category')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('multiview-media-category-drama')),
        findsOneWidget,
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('multiview-media-category-drama')),
        findsNothing,
      );
      expect(find.text('Movie A'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('multiview-media-category')),
        findsOneWidget,
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(await result(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('remote can focus and apply a category with arrow keys', (
    tester,
  ) async {
    final repo = _Repository(cached: true, withCategories: true);
    await _open(tester, repo, ContentKind.movie);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    final drama = find.byKey(const ValueKey('multiview-media-category-drama'));
    expect(drama, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.text('Movie A'), findsNothing);
    expect(find.text('Movie B'), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Drama'))
          .selected,
      isTrue,
    );
  });

  testWidgets('kind switch applies that kind’s hidden categories', (
    tester,
  ) async {
    final repo = _Repository(cached: true);
    await _open(
      tester,
      repo,
      ContentKind.movie,
      hiddenCategoriesForKind: (kind) =>
          kind == ContentKind.series ? const {'series-private'} : const {},
    );
    await tester.tap(find.byKey(const ValueKey('multiview-picker-series')));
    await tester.pumpAndSettle();
    expect(find.text('Series A'), findsNothing);
    expect(find.text('No series found'), findsOneWidget);
  });

  testWidgets('season pages load only when the selector requests more', (
    tester,
  ) async {
    final repo = _Repository(cached: true, seasonsHaveMore: true);
    await _open(tester, repo, ContentKind.series);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(repo.moreLoads, isEmpty);

    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load more seasons'));
    await tester.pumpAndSettle();
    expect(repo.moreLoads, [(ContentKind.season, _series.id)]);

    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Season 2').last);
    await tester.pumpAndSettle();
    expect(repo.children, [
      (ContentKind.season, _series.id),
      (ContentKind.episode, _season.id),
      (ContentKind.episode, _secondSeason.id),
    ]);
  });

  testWidgets('TV tab returns from episode browsing to the caller route', (
    tester,
  ) async {
    final repo = _Repository(cached: true);
    final result = await _open(tester, repo, ContentKind.series);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('multiview-picker-tv')));
    await tester.pumpAndSettle();
    expect(await result(), isNull);
    expect(repo.source.resolves, 0);
  });

  testWidgets('Android TV remote selects a real episode through one season', (
    tester,
  ) async {
    final repo = _Repository(cached: true);
    final selected = <MediaItem>[];
    final siblingLists = <List<MediaItem>>[];
    final result = await _open(
      tester,
      repo,
      ContentKind.series,
      playing: {(ContentKind.episode, _nextEpisode.id)},
      onEpisodeSelected: (episode, siblings) {
        selected.add(episode);
        siblingLists.add(siblings);
      },
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(find.text('Episode A'), findsOneWidget);
    expect(find.text('Blocked episode'), findsNothing);
    expect(find.text('S01E02'), findsOneWidget);
    expect(find.text('TV'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(await result(), same(_episode));
    expect(selected, [_episode]);
    expect(siblingLists.single, [_episode, _nextEpisode]);
    expect(() => siblingLists.single.add(_blocked), throwsUnsupportedError);
    expect(repo.children, [
      (ContentKind.season, _series.id),
      (ContentKind.episode, _season.id),
    ]);
    expect(repo.source.resolves, 0);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('episode tap reports the allowed season siblings', (
    tester,
  ) async {
    final repo = _Repository(cached: true);
    final selected = <MediaItem>[];
    final siblingLists = <List<MediaItem>>[];
    final result = await _open(
      tester,
      repo,
      ContentKind.series,
      onEpisodeSelected: (episode, siblings) {
        selected.add(episode);
        siblingLists.add(siblings);
      },
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Episode A'));
    await tester.pumpAndSettle();

    expect(await result(), same(_episode));
    expect(selected, [_episode]);
    expect(siblingLists.single, [_episode, _nextEpisode]);
    expect(() => siblingLists.single.add(_blocked), throwsUnsupportedError);
  });

  testWidgets('Android Back exits one picker level without resolving media', (
    tester,
  ) async {
    final repo = _Repository(cached: true);
    final result = await _open(tester, repo, ContentKind.series);
    await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(find.text('Episode A'), findsOneWidget);

    await tester.sendKeyEvent(
      LogicalKeyboardKey.goBack,
      physicalKey: PhysicalKeyboardKey.escape,
      platform: 'android',
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Series A'), findsOneWidget);
    expect(find.text('Season A'), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await result(), isNull);
    expect(repo.children, [
      (ContentKind.season, _series.id),
      (ContentKind.episode, _season.id),
    ]);
    expect(repo.source.resolves, 0);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));
}

Future<Future<MediaItem?> Function()> _open(
  WidgetTester tester,
  _Repository repo,
  ContentKind kind, {
  Set<(ContentKind, String)> playing = const {},
  Set<String> Function(ContentKind kind)? hiddenCategoriesForKind,
  void Function(MediaItem selected, List<MediaItem> episodes)?
  onEpisodeSelected,
}) async {
  late Future<MediaItem?> result;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () {
              result = showMultiViewMediaPicker(
                context,
                kind: kind,
                repo: repo,
                allowsItem: (item) => item.id != 'blocked',
                hiddenCategories: const {'private'},
                hiddenCategoriesForKind: hiddenCategoriesForKind,
                playingItems: playing,
                onEpisodeSelected: onEpisodeSelected,
              );
            },
            child: const Text('Open picker'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open picker'));
  await tester.pumpAndSettle();
  return () => result;
}

class _Repository extends LibraryRepository {
  _Repository({
    required bool cached,
    bool withCategories = false,
    this.seasonsHaveMore = false,
    super.metadataProvider,
  }) : super(
         source: _Source(withCategories: withCategories),
         db: _Database(cached: cached, withCategories: withCategories),
       );

  final bool seasonsHaveMore;

  @override
  _Source get source => super.source as _Source;

  @override
  _Database get db => super.db as _Database;

  final children = <(ContentKind, String)>[];
  final moreLoads = <(ContentKind, String)>[];

  @override
  Future<MediaLibrarySnapshot> loadMedia(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    bool forceRefresh = false,
    bool enrichChildren = true,
    void Function(MediaLibrarySnapshot)? onCachedPreview,
  }) async {
    expect(enrichChildren, isFalse);
    children.add((kind, parent!.id));
    return MediaLibrarySnapshot(
      kind: kind,
      categories: const [],
      items: kind == ContentKind.season
          ? [_season]
          : [_blocked, _episode, _nextEpisode],
      fromCache: true,
      syncedAt: null,
      totalPages: kind == ContentKind.season && seasonsHaveMore ? 2 : 1,
    );
  }

  @override
  Future<MediaLibrarySnapshot> loadMoreMediaFromSnapshot(
    MediaLibrarySnapshot snapshot, {
    MediaItem? parent,
  }) async {
    moreLoads.add((snapshot.kind, parent!.id));
    return MediaLibrarySnapshot(
      kind: snapshot.kind,
      categories: const [],
      items: [_season, _secondSeason],
      fromCache: true,
      syncedAt: null,
      loadedPages: 2,
      totalPages: 2,
    );
  }
}

class _Source extends DemoSource {
  _Source({required this.withCategories});

  final bool withCategories;
  final requests = <(ContentKind, int)>[];
  final requestedCategoryIds = <String?>[];
  int resolves = 0;

  @override
  Future<List<MediaCategory>> mediaCategories(ContentKind kind) async =>
      withCategories
      ? const [
          MediaCategory(
            id: 'featured',
            title: 'Featured',
            kind: ContentKind.movie,
          ),
        ]
      : [];

  @override
  Future<MediaPage> mediaItemsPage(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    int page = 1,
  }) async {
    requests.add((kind, page));
    requestedCategoryIds.add(categoryId);
    return MediaPage(
      items: page == 1 ? [_movie] : [_nextMovie],
      page: page,
      totalPages: 2,
    );
  }

  @override
  Future<StreamInfo> resolveMedia(MediaItem item) async {
    resolves++;
    throw StateError('The picker must not resolve streams');
  }
}

class _Database implements AppDatabase {
  _Database({required this.cached, required this.withCategories});
  final bool cached;
  final bool withCategories;
  final readLimits = <int?>[];
  final requestedCategoryIds = <String?>[];
  final metadataReads = <ContentKind>[];

  @override
  Future<bool> migrateSourceCacheIdentity(
    String sourceId,
    String name,
    String identity, {
    bool onlyIfUnknown = false,
  }) async => true;

  @override
  Future<bool> sourceCacheIdentityMatches(
    String sourceId,
    String identity,
  ) async => true;

  @override
  Future<Map<String, ExternalMetadata>> readExternalMetadataForItems(
    String sourceId,
    List<MediaItem> items,
    String provider,
  ) async {
    metadataReads.add(items.first.kind);
    return {
      '1': ExternalMetadata(
        provider: provider,
        providerKey: 'fixture',
        rating: 8.5,
        year: '2026',
        refreshedAt: DateTime(2026),
      ),
    };
  }

  @override
  Future<DateTime?> lastCatalogSynced(
    String sourceId,
    ContentKind kind,
  ) async => cached ? DateTime(2026) : null;

  @override
  Future<List<MediaCategory>> readMediaCategories(
    String sourceId,
    ContentKind kind,
  ) async => kind == ContentKind.movie && withCategories
      ? const [
          MediaCategory(
            id: 'featured',
            title: 'Featured',
            kind: ContentKind.movie,
          ),
          MediaCategory(id: 'drama', title: 'Drama', kind: ContentKind.movie),
        ]
      : const [];

  @override
  Future<Set<String>> readFavoriteIds(
    String sourceId,
    ContentKind kind,
  ) async => kind == ContentKind.movie ? {_favoriteMovie.id} : const {};

  @override
  Future<List<MediaItem>> readMediaItemsByIds(
    String sourceId,
    ContentKind kind,
    List<String> ids,
  ) async => [
    if (kind == ContentKind.movie && ids.contains(_favoriteMovie.id))
      _favoriteMovie,
  ];

  @override
  Future<List<MediaItem>> readMediaItems(
    String sourceId,
    ContentKind kind, {
    String? categoryId,
    String? parentId,
    int? limit,
    int offset = 0,
  }) async {
    readLimits.add(limit);
    requestedCategoryIds.add(categoryId);
    if (kind == ContentKind.series) return [_series];
    final movies = [
      _movie,
      _restrictedMovie,
      _nextMovie,
      _thirdMovie,
      _fourthMovie,
    ];
    return movies
        .where((item) => categoryId == null || item.categoryId == categoryId)
        .skip(offset)
        .take(limit ?? movies.length)
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Metadata extends MetadataProvider {
  int searches = 0;

  @override
  String get provider => 'fixture';

  @override
  String get authMode => 'none';

  @override
  Future<ExternalMetadata?> search(MediaItem item) async {
    searches++;
    return null;
  }

  @override
  void close() {}
}
