import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// The image provider exposes this cache interface for replacing I/O in tests.
// ignore: depend_on_referenced_packages
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/screens/global_search_view.dart';
import 'package:iptvs/screens/media_tab_view.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/theme.dart';
import 'package:iptvs/widgets/routed_focus_node.dart';

/// Keeps artwork in its placeholder state without networking, disk or timers.
class _SearchArtworkCache implements BaseCacheManager {
  final requested = <String>[];

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    requested.add(url);
    return const Stream.empty();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SearchRepository implements LibraryRepository {
  @override
  final AppDatabase db = _SearchDatabase();

  final calls = <(ContentKind, String, String?)>[];
  final pages = <(int?, int)>[];
  String? lastAnchor;
  bool Function()? cancelled;
  final pending = <(ContentKind, String), Completer<List<MediaItem>>>{};

  @override
  Future<List<MediaItem>> searchMedia(
    ContentKind kind,
    String query, {
    String? categoryId,
    int? limit,
    int offset = 0,
    String? afterId,
    bool Function()? isCancelled,
  }) {
    lastAnchor = afterId;
    cancelled = isCancelled;
    calls.add((kind, query, categoryId));
    pages.add((limit, offset));
    final result = Completer<List<MediaItem>>();
    pending[(kind, query)] = result;
    return result.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SearchDatabase implements AppDatabase {
  @override
  Stream<String> get epgChanged => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _SearchRepository repo;
  late _SearchArtworkCache artworkCache;

  setUp(() {
    repo = _SearchRepository();
    artworkCache = _SearchArtworkCache();
    // Assign before reading the default: its lazy initializer opens disk caches.
    CachedNetworkImageProvider.defaultCacheManager = artworkCache;
  });

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  void useWindow(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Widget search(
    String query, {
    ContentKind kind = ContentKind.movie,
    ValueChanged<MediaItem>? onOpenMedia,
    bool Function(MediaItem)? isMediaAllowed,
    double textScale = 1,
  }) => MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Scaffold(
      body: GlobalSearchView(
        repo: repo,
        kind: kind,
        query: query,
        channels: const [Channel(id: 'live', name: 'Live match')],
        channelsLoading: false,
        channelsError: null,
        hiddenMovieCategories: const {'hidden'},
        hiddenSeriesCategories: const {},
        isMediaAllowed: isMediaAllowed ?? (item) => item.id != 'locked',
        onPlayChannel: (_) {},
        onOpenMedia: onOpenMedia ?? (_) {},
      ),
    ),
  );

  testWidgets('waits for a typing pause and cancels pending searches', (
    tester,
  ) async {
    await tester.pumpWidget(search('s'));
    await tester.pump(const Duration(milliseconds: 299));
    expect(repo.calls, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    final singleLetterCalls = [(ContentKind.movie, 's', null)];
    expect(repo.calls, singleLetterCalls);

    await tester.pumpWidget(search('sp'));
    expect(repo.cancelled?.call(), isTrue);
    await tester.pump(const Duration(milliseconds: 200));
    expect(repo.calls, singleLetterCalls);
    await tester.pumpWidget(search('spa'));
    await tester.pump(const Duration(milliseconds: 299));
    expect(repo.calls, singleLetterCalls);
    await tester.pump(const Duration(milliseconds: 1));
    final expectedCalls = [
      ...singleLetterCalls,
      (ContentKind.movie, 'spa', null),
    ];
    expect(repo.calls, expectedCalls);

    await tester.pumpWidget(search('spa '));
    await tester.pump(const Duration(milliseconds: 800));
    expect(repo.calls, expectedCalls);

    await tester.pumpWidget(search('space'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(search(''));
    await tester.pump(const Duration(milliseconds: 800));
    expect(repo.calls, expectedCalls);

    await tester.pumpWidget(search('space'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 800));
    expect(repo.calls, expectedCalls);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hidden first page still allows reaching later results', (
    tester,
  ) async {
    await tester.pumpWidget(search('movie'));
    await tester.pump(const Duration(milliseconds: 300));
    repo.pending[(ContentKind.movie, 'movie')]!.complete([
      for (var i = 0; i < 65; i++)
        MediaItem(
          id: '$i', kind: ContentKind.movie, title: 'Movie $i',
          categoryId: i < 64 ? 'hidden' : null,
        ),
    ]);
    await tester.pump();
    expect(find.text('No movies found'), findsNothing);
    await tester.tap(find.text('Load more'));
    await tester.pump();
    expect(repo.pages, [(65, 0), (65, 64)]);
    expect(repo.lastAnchor, '63');
    repo.pending[(ContentKind.movie, 'movie')]!.completeError(StateError('busy'));
    await tester.pump();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(find.text('Load more'), findsNothing);
    expect(repo.pages.last, (65, 64));
    repo.pending[(ContentKind.movie, 'movie')]!.complete(const [
      MediaItem(id: '64', kind: ContentKind.movie, title: 'Movie 64'),
    ]);
    await tester.pump();
    expect(find.text('Movie 64'), findsOneWidget);
    expect(find.text('Load more'), findsNothing);
  });

  testWidgets('rechecks cached results when parental permissions change', (
    tester,
  ) async {
    var permissionChecks = 0;
    var allowMovies = true;
    bool isAllowed(MediaItem item) {
      permissionChecks++;
      return allowMovies || item.kind != ContentKind.movie;
    }

    await tester.pumpWidget(search('match', isMediaAllowed: isAllowed));
    await tester.pump(const Duration(milliseconds: 800));
    repo.pending[(ContentKind.movie, 'match')]!.complete([
      for (var i = 0; i < 64; i++)
        MediaItem(id: 'movie-$i', title: 'Movie $i', kind: ContentKind.movie),
    ]);
    await tester.pump();
    expect(permissionChecks, 64);

    // A stable callback may read changed parental-control state.
    allowMovies = false;
    await tester.pumpWidget(search('match', isMediaAllowed: isAllowed));
    expect(permissionChecks, 128);
    expect(find.text('No movies found'), findsOneWidget);
    expect(find.text('Movie 0'), findsNothing);
    expect(repo.calls, hasLength(1));
  });

  testWidgets('debounces, searches all categories and ignores stale replies', (
    tester,
  ) async {
    useWindow(tester, const Size(1280, 960));
    await tester.pumpWidget(search('old'));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpWidget(search('ne'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(search('new'));
    await tester.pump(const Duration(milliseconds: 800));
    expect(repo.calls, [
      (ContentKind.movie, 'old', null),
      (ContentKind.movie, 'new', null),
    ]);

    repo.pending[(ContentKind.movie, 'new')]!.complete(const [
      MediaItem(id: 'new', title: 'New movie', kind: ContentKind.movie),
      MediaItem(id: 'locked', title: 'Locked movie', kind: ContentKind.movie),
      MediaItem(
        id: 'hidden',
        title: 'Hidden movie',
        kind: ContentKind.movie,
        categoryId: 'hidden',
      ),
    ]);
    await tester.pump();
    expect(find.text('New movie'), findsOneWidget);
    expect(find.text('Hidden movie'), findsNothing);
    expect(find.text('Locked movie'), findsNothing);

    repo.pending[(ContentKind.movie, 'old')]!.complete(const [
      MediaItem(id: 'old', title: 'Old movie', kind: ContentKind.movie),
    ]);
    await tester.pump();
    expect(find.text('New movie'), findsOneWidget);
    expect(find.text('Old movie'), findsNothing);

    await tester.pumpWidget(search('unmounted'));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpWidget(const SizedBox());
    repo.pending[(ContentKind.movie, 'unmounted')]!.complete(const []);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed search retries the selected kind and opens its result', (
    tester,
  ) async {
    MediaItem? opened;
    await tester.pumpWidget(
      search('match', onOpenMedia: (item) => opened = item),
    );
    await tester.pump(const Duration(milliseconds: 800));
    repo.pending[(ContentKind.movie, 'match')]!.completeError(
      Exception('Unavailable'),
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Retry'));
    await tester.pump();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(repo.calls.length, 2);
    expect(repo.calls.last, (ContentKind.movie, 'match', null));
    repo.pending[(ContentKind.movie, 'match')]!.complete(const [
      MediaItem(id: 'movie', title: 'Matching movie', kind: ContentKind.movie),
    ]);
    await tester.pump();
    expect(find.text('Matching movie'), findsOneWidget);
    expect(find.text('Live match'), findsNothing);
    expect(find.text('Series'), findsNothing);
    await tester.tap(find.text('Matching movie'));
    expect(opened?.id, 'movie');
  });

  testWidgets('same query switches scope and ignores the previous kind reply', (
    tester,
  ) async {
    await tester.pumpWidget(search('match'));
    await tester.pump(const Duration(milliseconds: 800));
    expect(repo.calls, [(ContentKind.movie, 'match', null)]);
    expect(find.text('Channels'), findsNothing);
    expect(find.text('Series'), findsNothing);

    await tester.pumpWidget(search('match', kind: ContentKind.series));
    await tester.pump(const Duration(milliseconds: 800));
    expect(repo.calls, [
      (ContentKind.movie, 'match', null),
      (ContentKind.series, 'match', null),
    ]);
    repo.pending[(ContentKind.series, 'match')]!.complete(const [
      MediaItem(
        id: 'series',
        title: 'Matching series',
        kind: ContentKind.series,
      ),
    ]);
    await tester.pump();
    repo.pending[(ContentKind.movie, 'match')]!.complete(const [
      MediaItem(id: 'movie', title: 'Stale movie', kind: ContentKind.movie),
    ]);
    await tester.pump();
    expect(find.text('Matching series'), findsOneWidget);
    expect(find.text('Stale movie'), findsNothing);
    expect(find.text('Movies'), findsNothing);
    expect(find.text('Live match'), findsNothing);
  });

  testWidgets('TV context shows channels without searching movies or series', (
    tester,
  ) async {
    await tester.pumpWidget(search('match', kind: ContentKind.live));
    await tester.pump(const Duration(milliseconds: 800));
    expect(repo.calls, isEmpty);
    expect(find.text('Live match'), findsOneWidget);
    expect(find.text('Movies'), findsNothing);
    expect(find.text('Series'), findsNothing);
  });

  for (final (size, textScale) in const [
    (Size(1280, 960), 1.0),
    (Size(390, 844), 1.0),
    (Size(667, 375), 1.0),
    (Size(390, 844), 2.0),
  ]) {
    testWidgets('search artwork and card actions fit $size at $textScale', (
      tester,
    ) async {
      useWindow(tester, size);
      final opened = <MediaItem>[];
      const movie = MediaItem(
        id: 'movie',
        title: 'Matching movie',
        kind: ContentKind.movie,
        poster: 'https://artwork.invalid/movie.jpg',
        year: '2025',
      );
      const series = MediaItem(
        id: 'series',
        title: 'Matching series',
        kind: ContentKind.series,
        poster: 'https://artwork.invalid/series.jpg',
        year: '2026',
      );
      final isGrid =
          size.width >= kMediaGridMinWidth && size.height >= kMediaGridMinHeight;
      for (final item in const [movie, series]) {
        await tester.pumpWidget(
          search(
            'match',
            kind: item.kind,
            onOpenMedia: opened.add,
            textScale: textScale,
          ),
        );
        await tester.pump(const Duration(milliseconds: 800));
        repo.pending[(item.kind, 'match')]!.complete([item]);
        await tester.pump();
        await tester.pump();
        final route = 'search.${item.kind.name}.${item.id}';
        final card = find.byKey(ValueKey(route));
        await tester.ensureVisible(card);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.descendant(
            of: card,
            matching: find.byType(isGrid ? MediaGridTile : MediaListTile),
            matchRoot: true,
          ),
          findsOneWidget,
        );
        final poster = find.descendant(
          of: card,
          matching: find.byType(CachedNetworkImage),
        );
        final image = tester.widget<CachedNetworkImage>(poster);
        expect(image.imageUrl, item.poster);
        expect(image.fit, BoxFit.cover);
        expect(image.memCacheWidth, isNotNull);
        expect(image.memCacheWidth, greaterThan(0));
        expect(image.memCacheHeight, isNull);
        final imageSize = tester.getSize(poster);
        if (isGrid) {
          expect(
            imageSize.aspectRatio,
            closeTo(MediaGridMetrics.posterAspectRatio, 0.001),
          );
        } else {
          expect(imageSize, const Size(58, 84));
        }

        await tester.tap(card);
        expect(opened.last, same(item));
        final action = tester.widget<FocusableActionDetector>(
          find.descendant(
            of: card,
            matching: find.byType(FocusableActionDetector),
          ),
        );
        action.focusNode!.requestFocus();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(focusRouteKey(FocusManager.instance.primaryFocus), route);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(opened.last, same(item));
        expect(tester.takeException(), isNull);
      }
      expect(opened, [movie, movie, series, series]);
      expect(
        artworkCache.requested,
        containsAll([movie.poster, series.poster]),
      );
    });
  }

  testWidgets('missing movie and series artwork retains usable cards', (
    tester,
  ) async {
    useWindow(tester, const Size(1280, 960));
    for (final item in const [
      MediaItem(
        id: 'movie',
        title: 'No movie artwork',
        kind: ContentKind.movie,
      ),
      MediaItem(
        id: 'series',
        title: 'No series artwork',
        kind: ContentKind.series,
        poster: '',
      ),
    ]) {
      await tester.pumpWidget(search('match', kind: item.kind));
      await tester.pump(const Duration(milliseconds: 800));
      repo.pending[(item.kind, 'match')]!.complete([item]);
      await tester.pump();
      final route = 'search.${item.kind.name}.${item.id}';
      final icon = item.kind == ContentKind.movie
          ? Icons.movie_outlined
          : Icons.tv_outlined;
      final card = find.byKey(ValueKey(route));
      await tester.ensureVisible(card);
      expect(
        find.descendant(of: card, matching: find.text(item.title)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.byIcon(icon)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.byType(CachedNetworkImage)),
        findsNothing,
      );
    }
    expect(artworkCache.requested, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
