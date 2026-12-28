// Unit tests for MediaTabController's async generation guards: a monotonic
// `_loadGeneration` that only the ops which write `snapshot` — `load`
// (incl. forceRefresh) and `setCategory` (via `load`) — bump, so a later
// load/setCategory always supersedes an older in-flight one. `loadMore`
// reads the generation without bumping (extends the existing dataset, never
// replaces it). `search`/`clearSearch` are subordinate to `snapshot`: they
// publish to `searchResults`/`searchQuery` instead, are superseded by any
// load/setCategory via the same generation check, and by a newer keystroke
// via `_pendingSearch` — but must never themselves drop a still-in-flight
// load's terminal update. Uses a real AppDatabase (via AppDatabase.openAt)
// plus a Completer-gated LibraryRepository subclass so test code controls
// exactly when each "network" operation resolves, following the pattern in
// test/favorites_controller_test.dart.

import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/net.dart';
import 'package:iptvs/screens/media_tab_controller.dart';
import 'package:iptvs/sources/demo_source.dart';
import 'package:iptvs/sources/source.dart';

/// [LibraryRepository] subclass whose media-fetching methods return
/// Completer-gated futures instead of touching a [Source]. Each call looks up
/// (or lazily creates) a completer keyed by the request it answers, so a test
/// can resolve requests in whatever order it wants to force a specific
/// interleaving.
class _GatedRepo extends LibraryRepository {
  _GatedRepo({
    required super.source,
    required super.db,
    super.autoEnrichMetadata,
  });

  // Keyed by request; each key holds a queue of completers, one per call, so
  // a key can be requested more than once in a single test (e.g. an initial
  // "prime the snapshot" load and a later load racing against something
  // else) without a stale, already-completed future being handed back.
  final Map<String, List<Completer<MediaLibrarySnapshot>>> _loadGates = {};
  final Map<String, List<Completer<MediaLibrarySnapshot>>> _loadMoreGates = {};
  final Map<String, List<Completer<List<MediaItem>>>> _searchGates = {};
  final Map<String, List<Completer<List<MediaItem>>>> _enrichGates = {};

  int loadMoreCallCount = 0;

  Completer<T> _next<T>(Map<String, List<Completer<T>>> gates, String key) {
    final completer = Completer<T>();
    (gates[key] ??= []).add(completer);
    return completer;
  }

  /// The most recently issued (typically still-pending) completer for [key]
  /// — call this right after triggering the matching controller call.
  Completer<MediaLibrarySnapshot> loadGate(String key) => _loadGates[key]!.last;

  Completer<MediaLibrarySnapshot> loadMoreGate(String key) =>
      _loadMoreGates[key]!.last;

  Completer<List<MediaItem>> searchGate(String key) => _searchGates[key]!.last;

  Completer<List<MediaItem>> enrichGate(String key) => _enrichGates[key]!.last;

  final focusGates = <String, Completer<MediaItem>>{};
  MediaItem? providerResult;

  @override
  Future<({MediaItem item, Future<MediaItem> Function() enrich})>
  prepareMediaDetails(MediaItem item) async {
    final gate = focusGates[item.id] = Completer<MediaItem>();
    return (item: providerResult ?? item, enrich: () => gate.future);
  }

  final batches = <List<String>>[];
  final firstBatch = Completer<void>();

  @override
  Future<MediaLibrarySnapshot> loadMedia(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    bool forceRefresh = false,
    bool enrichChildren = true,
    void Function(MediaLibrarySnapshot)? onCachedPreview,
  }) {
    final key = '${categoryId ?? '<all>'}${forceRefresh ? '|refresh' : ''}';
    return _next(_loadGates, key).future;
  }

  @override
  Future<MediaLibrarySnapshot> loadMoreMedia(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    bool enrichChildren = true,
  }) {
    loadMoreCallCount++;
    return _next(_loadMoreGates, categoryId ?? '<all>').future;
  }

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
    return _next(_searchGates, query).future;
  }

  @override
  Future<List<MediaItem>> previewMediaBatch(
    List<MediaItem> items, {
    bool Function(MediaItem)? allowed,
  }) {
    if (items.isEmpty) return Future.value(items);
    if (!firstBatch.isCompleted) firstBatch.complete();
    batches.add(items.map((item) => item.id).toList());
    return _next(_enrichGates, items.first.id).future;
  }
}

class _GatedCatalogRead implements AppDatabase {
  _GatedCatalogRead(this.db);

  final AppDatabase db;
  final reads = <(int?, int)>[];
  int countReads = 0;

  @override
  Future<Map<String?, int>> mediaCategoryCounts(
    String sourceId,
    ContentKind kind,
  ) {
    countReads++;
    return db.mediaCategoryCounts(sourceId, kind);
  }

  @override
  Future<bool> migrateSourceCacheIdentity(
    String sourceId,
    String name,
    String identity, {
    bool onlyIfUnknown = false,
  }) => db.migrateSourceCacheIdentity(
    sourceId,
    name,
    identity,
    onlyIfUnknown: onlyIfUnknown,
  );

  @override
  Future<bool> sourceCacheIdentityMatches(String sourceId, String identity) =>
      db.sourceCacheIdentityMatches(sourceId, identity);

  @override
  Future<DateTime?> lastCatalogSynced(String sourceId, ContentKind kind) =>
      db.lastCatalogSynced(sourceId, kind);

  @override
  Future<List<MediaCategory>> readMediaCategories(
    String sourceId,
    ContentKind kind,
  ) => db.readMediaCategories(sourceId, kind);

  @override
  Future<List<PlaybackPosition>> readRecentPositions(
    String sourceId, {
    int limit = 20,
  }) async => const [];

  @override
  Future<List<MediaItem>> readMediaItems(
    String sourceId,
    ContentKind kind, {
    String? categoryId,
    String? parentId,
    int? limit,
    int offset = 0,
  }) async {
    reads.add((limit, offset));
    return db.readMediaItems(
      sourceId,
      kind,
      categoryId: categoryId,
      parentId: parentId,
      limit: limit,
      offset: offset,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MediaItem _item(String id, {String? categoryId, String? description}) =>
    MediaItem(
      id: id,
      title: id,
      kind: ContentKind.movie,
      categoryId: categoryId,
      description: description,
    );

MediaLibrarySnapshot _snapshot(List<MediaItem> items, {String? categoryId}) =>
    MediaLibrarySnapshot(
      kind: ContentKind.movie,
      categoryId: categoryId,
      categories: const [],
      items: items,
      fromCache: false,
      syncedAt: DateTime.now(),
    );

/// Lets any already-scheduled microtasks (the continuations past a completed
/// gate's `await`) run before assertions.
Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  late Directory tempDir;
  late AppDatabase db;
  late _GatedRepo repo;
  late MediaTabController controller;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('iptvs_media_tab_test');
    db = await AppDatabase.openAt('${tempDir.path}/iptv.db');
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: false);
    controller = MediaTabController(kind: ContentKind.movie, repo: repo);
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('favorites read only starred rows, even past page one', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final source = DemoSource();
    const identity = 'cached-favorites';
    await db.migrateSourceCacheIdentity(source.id, source.name, identity);
    await db.replaceMediaLibrary(
      source.id,
      ContentKind.movie,
      const [],
      [for (var index = 0; index < 100; index++) _item('movie-$index')],
      completeCatalog: true,
    );
    for (final id in ['movie-99', 'movie-2']) {
      await db.setFavorite(source.id, ContentKind.movie, id, true);
    }
    await db.setFavorite(source.id, ContentKind.series, 'movie-3', true);
    await db.setFavorite('other', ContentKind.movie, 'movie-4', true);
    final browsing = MediaTabController(
      kind: ContentKind.movie,
      repo: LibraryRepository(
        source: source,
        db: db,
        autoEnrichMetadata: false,
        sourceCacheIdentity: identity,
      ),
    );
    addTearDown(browsing.dispose);
    await browsing.setCategory(kFavoritesCategoryId);
    expect(browsing.error, isNull);
    expect(browsing.snapshot!.items.map((item) => item.id), [
      'movie-2',
      'movie-99',
    ]);
    expect(browsing.snapshot!.hasMore, isFalse);
    for (final id in ['movie-2', 'movie-99']) {
      await db.setFavorite(source.id, ContentKind.movie, id, false);
    }
    await browsing.resetFavoritesCategoryToAll();
    expect(browsing.categoryId, isNull);
    expect(browsing.snapshot!.items.first.id, 'movie-0');
    expect(browsing.snapshot!.items, hasLength(64));
    expect(browsing.snapshot!.hasMore, isTrue);
  });

  test(
    'a saved catalogue reads another page only on demand',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final source = DemoSource();
      const cacheIdentity = 'cached-media-test';
      await db.migrateSourceCacheIdentity(source.id, source.name, cacheIdentity);
      await db.replaceMediaLibrary(
        source.id,
        ContentKind.movie,
        const [],
        [
          for (var index = 0; index < 100; index++)
            _item('movie-$index', categoryId: index < 80 ? 'action' : null),
        ],
        completeCatalog: true,
      );
      final gatedDb = _GatedCatalogRead(db);
      final browsing = MediaTabController(
        kind: ContentKind.movie,
        repo: LibraryRepository(
          source: source,
          db: gatedDb,
          autoEnrichMetadata: false,
          sourceCacheIdentity: cacheIdentity,
        ),
      );
      addTearDown(browsing.dispose);
      await browsing.load();
      expect(browsing.error, isNull);
      expect(gatedDb.reads, [(65, 0)]);
      expect(browsing.snapshot?.categoryCounts, {'action': 80, null: 20});
      expect(browsing.snapshot?.items.first.id, 'movie-0');
      expect(browsing.snapshot?.items, hasLength(64));
      expect(browsing.snapshot?.hasMore, isTrue);
      await browsing.loadMore();
      expect(gatedDb.reads, [(65, 0), (65, 64)]);
      expect(browsing.snapshot?.items, hasLength(100));
      expect(browsing.snapshot?.items.last.id, 'movie-99');
      expect(browsing.snapshot?.hasMore, isFalse);
      expect(browsing.loading, isFalse);
      await browsing.setCategory('action');
      expect(browsing.snapshot?.categoryCounts?['action'], 80);
      expect(gatedDb.countReads, 1);
      await db.replaceMediaLibrary(
        source.id,
        ContentKind.movie,
        const [],
        [for (var i = 0; i < 90; i++) _item('movie-$i', categoryId: 'action')],
        completeCatalog: true,
      );
      await browsing.load();
      expect(browsing.snapshot?.categoryCounts?['action'], 90);
      expect(gatedDb.countReads, 2);
    },
  );

  test(
    'a failed provider refresh preserves the catalogue and can be retried',
    () async {
      final initial = controller.load();
      repo.loadGate('<all>').complete(_snapshot([_item('cached')]));
      await initial;

      const failure = SocketException('Connection reset by peer');
      final refresh = controller.load(forceRefresh: true);
      repo.loadGate('<all>|refresh').completeError(failure);
      await refresh;

      expect(controller.loading, isFalse);
      expect(controller.error, sourceLoadErrorMessage(failure));
      expect(controller.snapshot!.items.single.id, 'cached');

      final retry = controller.load(forceRefresh: true);
      expect(controller.error, isNull);
      repo
          .loadGate('<all>|refresh')
          .complete(_snapshot([_item('reconnected')]));
      await retry;

      expect(controller.loading, isFalse);
      expect(controller.error, isNull);
      expect(controller.snapshot!.items.single.id, 'reconnected');
      // Each load also queues an unawaited resume-row read. Finish those
      // SQLite reads before teardown closes the database.
      await controller.loadContinueWatching();
    },
  );

  test('provider errors leave pagination and search retryable', () async {
    final initial = controller.load();
    repo.loadGate('<all>').complete(_snapshot([_item('cached')]));
    await initial;

    final failure = TimeoutException('private provider URL');
    final pagination = controller.loadMore();
    repo.loadMoreGate('<all>').completeError(failure);
    await pagination;
    expect(controller.loadingMore, isFalse);
    expect(controller.error, sourceLoadErrorMessage(failure));
    expect(controller.snapshot!.items.single.id, 'cached');

    final retry = controller.loadMore();
    repo
        .loadMoreGate('<all>')
        .complete(_snapshot([_item('cached'), _item('next')]));
    await retry;
    expect(controller.error, isNull);
    expect(controller.snapshot!.items, hasLength(2));

    final search = controller.search('movie');
    repo.searchGate('movie').completeError(failure);
    await search;
    expect(controller.searching, isFalse);
    expect(controller.error, sourceLoadErrorMessage(failure));

    final searchRetry = controller.search('movie');
    repo.searchGate('movie').complete([_item('found')]);
    await searchRetry;
    expect(controller.error, isNull);
    expect(controller.searchResults.single.id, 'found');
    await controller.loadContinueWatching();
  });

  test(
    'a category load returning after a newer one cannot replace it',
    () async {
      unawaited(controller.setCategory('A'));
      unawaited(controller.setCategory('B'));

      // B is now current; complete it first, then let the stale A land late.
      repo.loadGate('B').complete(_snapshot([_item('b1')], categoryId: 'B'));
      await _flush();
      repo.loadGate('A').complete(_snapshot([_item('a1')], categoryId: 'A'));
      await _flush();

      expect(controller.categoryId, 'B');
      expect(controller.snapshot!.items.map((i) => i.id), ['b1']);
    },
  );

  test('refresh supersedes an outstanding pagination', () async {
    // Prime a snapshot.
    final initialLoad = controller.load();
    await _flush();
    repo.loadGate('<all>').complete(_snapshot([_item('p1')]));
    await _flush();

    final pagination = controller.loadMore();
    await _flush();
    final refresh = controller.load(forceRefresh: true);
    await _flush();

    // Complete the refresh first, then let the superseded pagination land.
    repo.loadGate('<all>|refresh').complete(_snapshot([_item('r1')]));
    await _flush();
    repo.loadMoreGate('<all>').complete(_snapshot([_item('p1'), _item('lm1')]));
    await _flush();

    expect(controller.snapshot!.items.map((i) => i.id), ['r1']);
    expect(controller.loadingMore, isFalse);

    // While a fresh load is in flight, loadMore must refuse to even start.
    final callsBefore = repo.loadMoreCallCount;
    final finalLoad = controller.load();
    await _flush();
    expect(controller.loading, isTrue);

    await controller.loadMore();
    expect(repo.loadMoreCallCount, callsBefore);

    // Drain the outstanding gate so nothing dangles past the test.
    repo.loadGate('<all>').complete(_snapshot(const []));
    await Future.wait([initialLoad, pagination, refresh, finalLoad]);
  });

  test(
    'dispose during an in-flight load causes no notification or exception',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);

      unawaited(controller.load());
      await _flush();
      final countBeforeDispose = notifications;

      controller.dispose();

      repo.loadGate('<all>').complete(_snapshot([_item('x1')]));
      await _flush();

      expect(notifications, countBeforeDispose);

      // Swap in a fresh, never-disposed instance so the shared tearDown's
      // dispose() call is safe (this controller is already disposed).
      controller = MediaTabController(kind: ContentKind.movie, repo: repo);
    },
  );

  test('home warms eight permitted local titles before a tab is loaded', () async {
    controller.dispose();
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: true);
    controller = MediaTabController(
      kind: ContentKind.movie, repo: repo, isPreviewAllowed: (row) => row.id != 'm0',
    );
    final rows = List.generate(12, (i) => _item('m$i', categoryId: i == 1 ? 'hidden' : null));
    await db.replaceMediaLibrary('demo', ContentKind.movie, const [], rows, completeCatalog: true);
    final first = repo.firstBatch.future;
    final preload = controller.preload({'hidden'});
    await first;
    expect(repo.batches.single, [for (var i = 2; i < 10; i++) 'm$i']);
    expect(controller.snapshot, isNull);
    expect(repo.focusGates, isEmpty);
    repo.enrichGate('m2').complete([]);
    await preload;
  });

  test('TV prepares a batch ahead, skips locked rows and waits for focus for details', () async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    controller.dispose();
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: true);
    controller = MediaTabController(
      kind: ContentKind.movie, repo: repo, isPreviewAllowed: (row) => row.id != 'm1',
    );
    final rows = List.generate(20, (i) => _item('m$i'));
    controller.snapshot = _snapshot(rows);
    controller.browseWindow(rows, 0, 2, visibleCount: 2);
    await _flush();
    expect(repo.focusGates, isEmpty);
    expect(repo.batches.single, ['m0', 'm2', 'm3', 'm4', 'm5', 'm6', 'm7', 'm8']);
    controller.browseWindow(const [], 0, 2);
    repo.enrichGate('m0').complete([_item('m0', description: 'Late')]);
    await _flush();
    expect(controller.snapshot!.items.first.description, isNull);
    expect(repo.batches, hasLength(1));
  });

  test('scrolling by one row keeps the next titles together', () async {
    controller.dispose();
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: true);
    controller = MediaTabController(kind: ContentKind.movie, repo: repo);
    final rows = List.generate(30, (i) => _item('m$i'));
    controller.snapshot = _snapshot(rows);
    controller.browseWindow(rows, 0, 1, visibleCount: 8);
    repo.enrichGate('m0').complete(rows.sublist(0, 8));
    await _flush();
    repo.enrichGate('m8').complete(rows.sublist(8, 16));
    await _flush();
    controller.browseWindow(rows, 1, 1, visibleCount: 8);
    expect(repo.batches, hasLength(2));
    controller.browseWindow(rows, 8, 1, visibleCount: 8);
    expect(repo.batches.last, [for (var i = 16; i < 24; i++) 'm$i']);
  });

  test('scroll replaces pending batches and publishes the latest window once', () async {
    controller.dispose();
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: true);
    controller = MediaTabController(kind: ContentKind.movie, repo: repo);
    final rows = List.generate(64, (i) => _item('m$i'));
    controller.snapshot = _snapshot(rows);
    var updates = 0;
    controller.addListener(() => updates++);
    controller.browseWindow(rows, 0, 2, visibleCount: 2);
    controller.browseWindow(rows, 56, 2, visibleCount: 2);
    expect(repo.batches.single, hasLength(8));
    repo.enrichGate('m0').complete([_item('m0', description: 'First')]);
    await _flush();
    expect(repo.batches.last, [for (var i = 56; i < 64; i++) 'm$i']);
    repo.enrichGate('m56').complete([
      for (var i = 56; i < 64; i++) _item('m$i', description: 'Done'),
    ]);
    await _flush();
    expect(updates, 1);
    expect(controller.snapshot!.items.first.description, isNull);
    expect(controller.snapshot!.items.last.description, 'Done');
    controller.browseWindow(controller.snapshot!.items, 56, 2, visibleCount: 2);
    expect(repo.batches, hasLength(2));
  });

  test('next focus does not wait for slow enrichment of the previous title', () async {
    controller.dispose();
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: true);
    controller = MediaTabController(kind: ContentKind.movie, repo: repo);
    final first = _item('one');
    final second = _item('two');
    final a = controller.previewFocused(first);
    await _flush();
    final b = controller.previewFocused(second);
    await _flush();
    expect(repo.focusGates.keys, ['one', 'two']);
    repo.focusGates['two']!.complete(second);
    expect(await b, same(second));
    repo.focusGates['one']!.complete(first);
    await a;
  });

  test('focus keeps only the last selection and details beat a late tile', () async {
    controller.dispose();
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: true);
    controller = MediaTabController(kind: ContentKind.movie, repo: repo);
    final first = _item('first');
    final second = _item('second');
    controller.snapshot = _snapshot([first]);
    controller.browseWindow([first], 0, 1);
    final a = controller.previewFocused(first);
    final b = controller.previewFocused(second);
    final again = controller.previewFocused(first);
    repo.focusGates['first']!.complete(first);
    await _flush();
    expect(repo.focusGates.keys, ['first']);
    expect(await again, same(first));
    await Future.wait([a, b]);
    controller.replaceItems({'first': first.copyWith(description: 'Details')});
    repo.enrichGate('first').complete([first.copyWith(description: 'Tile')]);
    await _flush();
    expect(controller.snapshot!.items.single.description, 'Details');
  });

  test('provider rating reaches tile before external lookup finishes', () async {
    controller.dispose();
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: true);
    controller = MediaTabController(kind: ContentKind.movie, repo: repo);
    final item = _item('movie');
    controller.snapshot = _snapshot([item]);
    controller.browseWindow([item], 0, 1);
    repo.providerResult = item.copyWith(rating: 8.7, description: 'Provider');
    final focus = controller.previewFocused(item);
    await _flush();
    expect(controller.snapshot!.items.single.rating, 8.7);
    expect(controller.snapshot!.items.single.description, 'Provider');
    repo.focusGates[item.id]!.complete(repo.providerResult!.copyWith(year: '2024'));
    await focus;
    expect(controller.snapshot!.items.single.year, '2024');
  });

  test('auto off never sends a focused or visible item', () async {
    final movie = _item('m');
    controller.browseWindow([movie], 0, 1);
    expect(await controller.previewFocused(movie), same(movie));
    expect(repo._enrichGates, isEmpty);
  });

  test('a locked detail response stays out of the visible catalogue', () async {
    controller.dispose();
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: true);
    controller = MediaTabController(kind: ContentKind.movie, repo: repo);
    final item = _item('movie');
    controller.snapshot = _snapshot([item]);
    controller.browseWindow([item], 0, 1);
    repo.providerResult = item.copyWith(categoryId: 'locked', rating: 7);
    final preview = controller.previewFocused(
      item, allowed: (row) => row.categoryId != 'locked',
    );
    repo.focusGates[item.id]!.complete(repo.providerResult!);
    await preview;
    expect(controller.snapshot!.items.single, same(item));
  });

  test('old enrichment cannot mutate a newer category\'s result', () async {
    controller.dispose(); // swap in a repo with auto-enrichment enabled
    repo = _GatedRepo(source: DemoSource(), db: db, autoEnrichMetadata: true);
    controller = MediaTabController(kind: ContentKind.movie, repo: repo);

    unawaited(controller.setCategory('A'));
    await _flush();
    repo.loadGate('A').complete(_snapshot([_item('a1', categoryId: 'A')]));
    await _flush();
    controller.browseWindow(controller.snapshot!.items, 0, 1);

    unawaited(controller.setCategory('B'));
    await _flush();
    repo.loadGate('B').complete(_snapshot([_item('b1', categoryId: 'B')]));
    await _flush();

    // Late-arriving enrichment for the abandoned A load must not land.
    repo.enrichGate('a1').complete([
      _item('a1', categoryId: 'A', description: 'STALE-ENRICHMENT'),
    ]);
    await _flush();

    expect(controller.categoryId, 'B');
    expect(controller.snapshot!.items.single.id, 'b1');
    expect(controller.snapshot!.items.single.description, isNull);
  });

  test('a stale search cannot land in a different category', () async {
    unawaited(controller.search('x'));
    await _flush();

    unawaited(controller.setCategory('B'));
    await _flush();
    repo.loadGate('B').complete(_snapshot([_item('b1')], categoryId: 'B'));
    await _flush();

    // The search resolves after the category switch superseded it.
    repo.searchGate('x').complete([_item('s1')]);
    await _flush();

    expect(controller.categoryId, 'B');
    expect(controller.snapshot!.items.map((i) => i.id), ['b1']);
    expect(controller.searchQuery, isNull);
  });

  test('load superseded by a transient search still populates snapshot and '
      'clears loading', () async {
    unawaited(controller.load());
    await _flush();
    unawaited(controller.search('ab'));
    await _flush();

    // The in-flight load's terminal update must land even though a search
    // started after it — search no longer bumps the load generation.
    repo.loadGate('<all>').complete(_snapshot([_item('l1')]));
    await _flush();

    expect(controller.loading, isFalse);
    expect(controller.snapshot!.items.map((i) => i.id), ['l1']);

    repo.searchGate('ab').complete([_item('s1')]);
    await _flush();

    expect(controller.searchQuery, 'ab');
    expect(controller.searchResults.map((i) => i.id), ['s1']);
  });

  test('cold-load plus search plus clearSearch leaves snapshot populated, '
      'not empty', () async {
    expect(controller.snapshot, isNull);

    unawaited(controller.load());
    await _flush();
    unawaited(controller.search('ab'));
    await _flush();

    repo.loadGate('<all>').complete(_snapshot([_item('l1')]));
    await _flush();

    expect(controller.snapshot!.items.map((i) => i.id), ['l1']);
    expect(controller.loading, isFalse);

    controller.clearSearch();

    expect(controller.searchResults, isEmpty);
    expect(controller.snapshot!.items.map((i) => i.id), ['l1']);
  });
}
