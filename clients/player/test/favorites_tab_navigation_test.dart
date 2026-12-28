import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/metadata_provider.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/data/supporter_access.dart';
import 'package:iptvs/screens/channel_list_screen.dart';
import 'package:iptvs/screens/favorites_tab_view.dart';
import 'package:iptvs/screens/global_search_view.dart';
import 'package:iptvs/screens/live_tab_view.dart';
import 'package:iptvs/screens/media_tab_view.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/sources/source_config.dart';
import 'package:iptvs/theme.dart';
import 'package:iptvs/widgets/routed_focus_node.dart';
import 'package:iptvs/widgets/tv_text_field.dart';

class _FavoritesAccess extends SupporterAccess {
  _FavoritesAccess({this.active = true}) : super(configured: true);

  bool active;

  @override
  Future<bool> allows(SupporterFeature feature) async => active;

  @override
  Future<bool> refresh(SupporterFeature feature) async => active;
}

const _active = SourceConfig(
  id: 'active',
  kind: SourceKind.demo,
  label: 'Local provider',
  fields: {},
);
const _foreign = SourceConfig(
  id: 'foreign',
  kind: SourceKind.demo,
  label: 'Other provider',
  fields: {},
);
const _localMovie = MediaItem(
  id: 'shared',
  title: 'Local saved movie',
  kind: ContentKind.movie,
);
const _foreignMovie = MediaItem(
  id: 'shared',
  title: 'Other saved movie',
  kind: ContentKind.movie,
);
const _unsavedMovie = MediaItem(
  id: 'unsaved',
  title: 'Other saved-looking movie',
  kind: ContentKind.movie,
);
const _series = MediaItem(
  id: 'series',
  title: 'Saved series catalogue',
  kind: ContentKind.series,
);

class _NavigationSource extends Source {
  int detailsOpened = 0;
  Completer<void>? providerDetails;

  @override
  String get id => _active.id;

  @override
  String get name => _active.label;

  @override
  Future<void> connect() async {}

  @override
  Future<List<Category>> categories() async => const [];

  @override
  Future<List<Channel>> channels({String? categoryId}) async => const [
    Channel(id: 'channel', name: 'Local saved channel'),
  ];

  @override
  Future<StreamInfo> resolve(Channel channel) async =>
      throw UnsupportedError('Playback is outside this navigation fixture');

  @override
  Future<List<MediaItem>> mediaItems(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    int? maxPages,
  }) async => switch (kind) {
    ContentKind.movie => const [_localMovie],
    ContentKind.series => const [_series],
    _ => const [],
  };

  @override
  Future<MediaItem> mediaDetails(MediaItem item) async {
    detailsOpened++;
    await providerDetails?.future;
    return item.copyWith(
      description: 'Provider synopsis',
      extra: {...item.extra, 'details': <String, dynamic>{}},
    );
  }
}

class _SlowDetailsMetadata extends MetadataProvider {
  final result = Completer<ExternalMetadata?>();
  int searches = 0;

  @override
  String get provider => 'tmdb';

  @override
  String get authMode => 'test';

  @override
  Future<ExternalMetadata?> search(MediaItem item) {
    if (item.extra['details'] is! Map) return Future.value();
    searches++;
    return result.future;
  }

  @override
  void close() {}
}

class _OfflineForeignSource extends _NavigationSource {
  int connections = 0;

  @override
  String get id => _foreign.id;

  @override
  String get name => _foreign.label;

  @override
  Future<void> connect() async {
    connections++;
    throw StateError('The provider is offline');
  }
}

class _ForeignConfig extends SourceConfig {
  final Source source;

  _ForeignConfig(this.source)
    : super(
        id: _foreign.id,
        kind: SourceKind.demo,
        label: _foreign.label,
        fields: const {},
      );

  @override
  Source build() => source;
}

class _ForeignStore extends SourceStore {
  final SourceConfig foreign;

  _ForeignStore(this.foreign);

  @override
  Future<List<SourceConfig>> list() async => [_active, foreign];
}

void main() {
  late Directory temp;
  late AppDatabase db;
  late SourceStore store;
  late _NavigationSource source;
  var mediaKitAvailable = false;

  setUpAll(() {
    debugDisableNetworkChannelLogos = true;
    try {
      MediaKit.ensureInitialized();
      mediaKitAvailable = true;
    } catch (_) {}
  });

  tearDownAll(() => debugDisableNetworkChannelLogos = false);

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('favorites_navigation');
    db = await AppDatabase.openAt('${temp.path}/library.db');
    store = SourceStore();
    source = _NavigationSource();
    await store.setAll([_active, _foreign]);
    await db.replaceLibrary(_active.id, _active.label, const [], const [
      Channel(id: 'channel', name: 'Local saved channel'),
    ]);
    await db.replaceLibrary(_foreign.id, _foreign.label, const [], const [
      Channel(id: 'channel', name: 'Other saved channel'),
    ]);
    await db.replaceMediaLibrary(
      _active.id,
      ContentKind.movie,
      const [],
      const [_localMovie],
    );
    await db.replaceMediaLibrary(
      _foreign.id,
      ContentKind.movie,
      const [],
      const [_foreignMovie, _unsavedMovie],
    );
    await db.replaceMediaLibrary(
      _active.id,
      ContentKind.series,
      const [],
      const [_series],
    );
    for (final config in [_active, _foreign]) {
      await db.setFavorite(config.id, ContentKind.live, 'channel', true);
      await db.setFavorite(config.id, ContentKind.movie, 'shared', true);
    }
    await db.setFavorite(_active.id, ContentKind.series, _series.id, true);
  });

  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  Future<void> upgradeFrom(int version, {bool empty = false}) async {
    await db.close();
    final path = '${temp.path}/library.db';
    final old = await databaseFactoryFfi.openDatabase(path);
    await old.execute('DROP TABLE IF EXISTS legacy_favorites_access');
    if (empty) {
      await old.delete('favorites');
      await old.delete('favorites_outbox');
    }
    await old.setVersion(version);
    await old.close();
    db = await AppDatabase.openAt(path);
  }

  Future<void> drain(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var frame = 0; frame < 50; frame++) {
      await drain(tester);
      if (finder.evaluate().isNotEmpty) return;
    }
    expect(finder, findsWidgets);
  }

  Future<void> openSection(WidgetTester tester, String title) async {
    if (find.byTooltip('Home').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('Home'));
      await tester.pump();
    }
    await tester.tap(
      title == 'Favorites'
          ? find.byKey(const ValueKey('home-favorites'))
          : find.text(title),
    );
    await tester.pump();
  }

  Finder favoriteText(String title) => find.descendant(
    of: find.byType(FavoritesTabView),
    matching: find.text(title),
  );

  Future<void> pumpScreen(
    WidgetTester tester, {
    bool openLive = true,
    MetadataProvider? metadataProvider,
    SupporterAccess? supporterAccess,
  }) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: ChannelListScreen(
          repo: LibraryRepository(
            source: source,
            db: db,
            metadataProvider: metadataProvider,
          ),
          config: _active,
          store: store,
          supporterAccess: supporterAccess ?? _FavoritesAccess(),
        ),
      ),
    );
    if (openLive) {
      await openSection(tester, 'TV');
      await until(tester, find.text('Channel groups'));
    }
  }

  void navigationTest(
    String description,
    WidgetTesterCallback callback, {
    bool requiresMediaKit = true,
  }) {
    testWidgets(description, (tester) async {
      if (requiresMediaKit && !mediaKitAvailable) {
        markTestSkipped('libmpv is unavailable');
        return;
      }
      try {
        await callback(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() => db.epgIngest.cancelAndWait());
        await tester.pump(const Duration(seconds: 11));
      }
    });
  }

  navigationTest('reopening the library restores the last section', (
    tester,
  ) async {
    await pumpScreen(tester, openLive: false);
    await openSection(tester, 'Favorites');
    final movie = favoriteText(_localMovie.title);
    await until(tester, movie);
    await tester.pumpWidget(const SizedBox.shrink());

    await pumpScreen(tester, openLive: false);
    await until(tester, movie);
    expect(movie, findsOneWidget);
  }, requiresMediaKit: false);

  navigationTest('movie details open and update during optional enrichment', (
    tester,
  ) async {
    final metadata = _SlowDetailsMetadata();
    await pumpScreen(tester, openLive: false, metadataProvider: metadata);
    await openSection(tester, 'Favorites');
    final movie = favoriteText(_localMovie.title);
    final sheet = find.byType(MediaDetailsSheet);
    final enriched = find.descendant(
      of: sheet,
      matching: find.text('Enriched synopsis'),
    );
    await until(tester, movie);
    await tester.tap(movie);
    await until(tester, sheet);
    await until(tester, find.text('Provider synopsis'));
    expect(enriched, findsNothing);
    expect(find.widgetWithText(FilledButton, 'Play'), findsOneWidget);

    for (var frame = 0; frame < 50 && metadata.searches == 0; frame++) {
      await drain(tester);
    }
    expect(metadata.searches, 1);
    await tester.tap(find.byTooltip('Close details'));
    await until(tester, movie.hitTestable());
    await tester.tap(movie);
    await until(tester, sheet);
    await until(tester, find.text('Provider synopsis'));
    expect(source.detailsOpened, 1);

    metadata.result.complete(
      ExternalMetadata(
        provider: 'tmdb',
        providerKey: '42',
        overview: 'Enriched synopsis',
        payload: const {'credits': {'cast': []}},
        refreshedAt: DateTime.now(),
      ),
    );
    await until(tester, enriched);
    expect(source.detailsOpened, 1);
    expect(metadata.searches, 1);

    await tester.tap(find.byTooltip('Close details'));
    await until(tester, movie.hitTestable());
    await tester.tap(movie);
    await until(tester, sheet);
    await until(tester, enriched);
    await until(tester, find.textContaining('TMDB ·'));
    expect(source.detailsOpened, 1);
    expect(metadata.searches, 1);
  }, requiresMediaKit: false);

  navigationTest('closing the open dialog during provider loading skips enrichment', (
    tester,
  ) async {
    final metadata = _SlowDetailsMetadata();
    final providerDetails = source.providerDetails = Completer<void>();
    await pumpScreen(tester, openLive: false, metadataProvider: metadata);
    await openSection(tester, 'Favorites');
    final movie = favoriteText(_localMovie.title);
    await until(tester, movie);
    await tester.tap(movie);
    final sheet = find.byType(MediaDetailsSheet);
    await until(tester, sheet);
    final progress = find.text('Loading provider details…');
    expect(progress.hitTestable(), findsOneWidget);
    expect(find.text('Provider synopsis'), findsNothing);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Play')).onPressed, isNotNull);
    for (var frame = 0; frame < 50 && source.detailsOpened == 0; frame++) {
      await drain(tester);
    }
    expect(source.detailsOpened, 1);
    await tester.tap(find.byTooltip('Close details'));
    await until(tester, movie.hitTestable());
    providerDetails.complete();
    await drain(tester);
    expect(find.byType(MediaDetailsSheet), findsNothing);
    expect(metadata.searches, 0);
  }, requiresMediaKit: false);

  navigationTest('provider details fill the open dialog when ready', (
    tester,
  ) async {
    final providerDetails = source.providerDetails = Completer<void>();
    await pumpScreen(tester, openLive: false);
    await openSection(tester, 'Favorites');
    final movie = favoriteText(_localMovie.title);
    await until(tester, movie);
    await tester.tap(movie);
    final progress = find.text('Loading provider details…');
    await until(tester, progress);
    final sheet = find.byType(MediaDetailsSheet);
    final state = tester.state(sheet);
    providerDetails.complete();
    await until(tester, find.text('Provider synopsis'));
    expect(tester.state(sheet), same(state));
    expect(progress, findsNothing);
  }, requiresMediaKit: false);

  navigationTest('Favorites opens the Supporter offer and restores saved entries on activation', (
    tester,
  ) async {
    if (!Platform.isWindows && !Platform.isAndroid) {
      markTestSkipped('Favorites require Supporter on Windows and Android');
      return;
    }
    final access = _FavoritesAccess(active: false);
    await pumpScreen(tester, openLive: false, supporterAccess: access);
    await openSection(tester, 'Favorites');
    await until(tester, find.text('TVBro Premium'));
    expect(favoriteText(_localMovie.title), findsNothing);
    access.active = true;
    final existing = find.text('I already have Premium');
    if (existing.evaluate().isNotEmpty) {
      await tester.tap(existing);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Refresh access'));
    await until(tester, favoriteText(_localMovie.title));
  }, requiresMediaKit: false);

  for (final version in [19, 20, 21]) {
    navigationTest('offline v$version upgrade opens stored Favorites', (
      tester,
    ) async {
      if (!Platform.isWindows && !Platform.isAndroid) {
        markTestSkipped('Favorites require Supporter on Windows and Android');
        return;
      }
      await tester.runAsync(() => upgradeFrom(version));
      await pumpScreen(
        tester,
        openLive: false,
        supporterAccess: SupporterAccess(configured: false),
      );
      await openSection(tester, 'Favorites');
      await until(tester, favoriteText(_foreignMovie.title));
      expect(favoriteText(_localMovie.title), findsOneWidget);
      expect(find.text('TVBro Premium'), findsNothing);
    }, requiresMediaKit: false);
  }

  navigationTest('offline v19 upgrade opens empty Favorites', (
    tester,
  ) async {
    if (!Platform.isWindows && !Platform.isAndroid) {
      markTestSkipped('Favorites require Supporter on Windows and Android');
      return;
    }
    await tester.runAsync(() => upgradeFrom(19, empty: true));
    await pumpScreen(
      tester,
      openLive: false,
      supporterAccess: SupporterAccess(configured: false),
    );
    await openSection(tester, 'Favorites');
    await until(tester, favoriteText('No favorites yet'));
    expect(find.text('TVBro Premium'), findsNothing);
  }, requiresMediaKit: false);

  navigationTest('Favorites returns through Home to the Series catalogue', (
    tester,
  ) async {
    await pumpScreen(tester);
    await openSection(tester, 'Series');
    await until(tester, find.text(_series.title));
    await openSection(tester, 'Favorites');
    await until(tester, favoriteText(_foreignMovie.title));
    expect(favoriteText('Local saved channel'), findsOneWidget);
    expect(favoriteText('Other saved channel'), findsOneWidget);

    await tester.tap(find.byTooltip('Home'));
    await tester.pump();
    expect(
      focusRouteKey(FocusManager.instance.primaryFocus),
      'content.tab.favorites',
    );
    expect(find.byTooltip('Favorites'), findsNothing);
    await openSection(tester, 'Series');
    await tester.pump();
    expect(find.byType(FavoritesTabView), findsNothing);
    expect(find.text(_series.title), findsWidgets);
    expect(
      tester.widget<MediaTabView>(find.byType(MediaTabView)).kind,
      ContentKind.series,
    );
    expect(tester.takeException(), isNull);
  });

  navigationTest('Favorites Back returns to its Home tile and clears active search', (
    tester,
  ) async {
    await pumpScreen(tester);
    await openSection(tester, 'Favorites');
    await until(tester, favoriteText(_foreignMovie.title));
    FocusManager.instance.rootScope.descendants
        .firstWhere((node) => focusRouteKey(node) == 'library.home')
        .requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(
      focusRouteKey(FocusManager.instance.primaryFocus),
      startsWith('favorites.'),
    );
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(
      focusRouteKey(FocusManager.instance.primaryFocus),
      'content.tab.favorites',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await until(tester, favoriteText(_foreignMovie.title));
    FocusManager.instance.rootScope.descendants
        .firstWhere((node) => focusRouteKey(node) == 'library.home')
        .requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(
      focusRouteKey(FocusManager.instance.primaryFocus),
      'live.search.cell',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(focusRouteKey(FocusManager.instance.primaryFocus), 'library.home');

    await tester.tap(find.byType(TvTextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'unmatched');
    await tester.pump();
    expect(find.byType(FavoritesTabView), findsOneWidget);
    await until(tester, favoriteText('No favorites found'));
    expect(favoriteText('No favorites found'), findsOneWidget);
    expect(find.byType(GlobalSearchView), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(
      focusRouteKey(FocusManager.instance.primaryFocus),
      'TvTextField.field',
    );
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await until(tester, favoriteText(_foreignMovie.title));
    expect(find.byType(GlobalSearchView), findsNothing);
    expect(focusRouteKey(FocusManager.instance.primaryFocus), 'library.home');
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(const ValueKey('home-favorites')), findsOneWidget);
    expect(
      focusRouteKey(FocusManager.instance.primaryFocus),
      'content.tab.favorites',
    );
    expect(tester.takeException(), isNull);
  });

  navigationTest('Favorites search only matches saved items across sources', (
    tester,
  ) async {
    await pumpScreen(tester);
    await openSection(tester, 'Favorites');
    await until(tester, favoriteText(_foreignMovie.title));
    await tester.tap(find.byType(TvTextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '  oThEr SaVeD  ');
    await tester.pump();

    expect(find.byType(GlobalSearchView), findsNothing);
    expect(
      tester.widget<FavoritesTabView>(find.byType(FavoritesTabView)).query.trim(),
      'oThEr SaVeD',
    );
    await until(tester, favoriteText('Other saved channel'));
    expect(favoriteText('Other saved channel'), findsOneWidget);
    expect(favoriteText(_foreignMovie.title), findsOneWidget);
    expect(favoriteText('Local saved channel'), findsNothing);
    expect(favoriteText(_localMovie.title), findsNothing);
    expect(favoriteText(_unsavedMovie.title), findsNothing);
    expect(favoriteText(_series.title), findsNothing);

    await tester.enterText(find.byType(TextField), 'catalogue');
    await tester.pump();
    await until(tester, favoriteText(_series.title));
    expect(favoriteText(_series.title), findsOneWidget);
    expect(favoriteText(_foreignMovie.title), findsNothing);
    expect(favoriteText('Other saved channel'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  navigationTest('offline upgrade removes a foreign movie from its owner', (
    tester,
  ) async {
    await tester.runAsync(() => upgradeFrom(19));
    await pumpScreen(
      tester,
      openLive: false,
      supporterAccess: SupporterAccess(configured: false),
    );
    await openSection(tester, 'Favorites');
    await until(tester, favoriteText(_foreignMovie.title));
    await tester.tap(find.byType(TvTextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Other saved movie');
    await tester.pump();
    expect(favoriteText(_localMovie.title), findsNothing);
    await tester.ensureVisible(favoriteText(_foreignMovie.title));
    await tester.pump();
    await tester.tap(favoriteText(_foreignMovie.title));
    await until(tester, find.byType(MediaDetailsSheet));
    final details = tester.widget<MediaDetailsSheet>(
      find.byType(MediaDetailsSheet),
    );
    expect(details.repo.source.id, _foreign.id);
    expect(details.item.id, _localMovie.id);
    expect(source.detailsOpened, 0);

    final savedStar = find.descendant(
      of: find.byType(MediaDetailsSheet),
      matching: find.text('In favorites'),
    );
    await until(tester, savedStar);
    await tester.tap(savedStar);
    await drain(tester);
    final foreignFavorite = await tester.runAsync(
      () => db.isFavorite(_foreign.id, ContentKind.movie, _foreignMovie.id),
    );
    final localFavorite = await tester.runAsync(
      () => db.isFavorite(_active.id, ContentKind.movie, _localMovie.id),
    );
    expect(foreignFavorite, isFalse);
    expect(localFavorite, isTrue);
    expect(tester.takeException(), isNull);
  }, requiresMediaKit: false);

  navigationTest(
    'cached foreign favorite details open without contacting an offline provider',
    (tester) async {
      final foreign = _OfflineForeignSource();
      store = _ForeignStore(_ForeignConfig(foreign));
      await tester.runAsync(
        () => db.updateMediaDisplayFields(_foreign.id, [
          _foreignMovie.copyWith(
            extra: const {
              'details': {'plot': 'Saved provider details'},
            },
          ),
        ]),
      );
      await pumpScreen(tester, openLive: false);
      await openSection(tester, 'Favorites');
      await until(tester, favoriteText(_foreignMovie.title));
      await tester.tap(find.byType(TvTextField));
      await tester.pump();
      await tester.enterText(find.byType(TextField), _foreignMovie.title);
      await tester.pump();
      await tester.ensureVisible(favoriteText(_foreignMovie.title));
      await tester.pump();
      await tester.tap(favoriteText(_foreignMovie.title));
      await until(tester, find.byType(MediaDetailsSheet));

      final details = tester.widget<MediaDetailsSheet>(
        find.byType(MediaDetailsSheet),
      );
      expect(details.repo.source.id, _foreign.id);
      expect(details.item.extra['details'], {'plot': 'Saved provider details'});
      expect(foreign.connections, 0);
      expect(foreign.detailsOpened, 0);
      expect(source.detailsOpened, 0);
      expect(tester.takeException(), isNull);
    },
    requiresMediaKit: false,
  );

  navigationTest(
    'Movies favorites follow a replacement and return to All on last removal',
    (tester) async {
      await tester.runAsync(
        () => db.replaceMediaLibrary(
          _active.id,
          ContentKind.movie,
          const [],
          const [_localMovie, _unsavedMovie],
          completeCatalog: true,
        ),
      );
      await pumpScreen(tester, openLive: false);
      await openSection(tester, 'Movies');
      await until(tester, find.text('Favorites'));
      await tester.tap(find.text('Favorites'));
      Finder ready(int count, {required bool filtered}) =>
          find.byWidgetPredicate(
            (view) =>
                view is MediaTabView &&
                !view.loading &&
                view.categoryFilterActive == filtered &&
                view.visible.length == count,
          );
      await until(tester, ready(1, filtered: true));
      await tester.runAsync(() async {
        await db.clearFavorites(_active.id, ContentKind.movie);
        await db.setFavorite(
          _active.id,
          ContentKind.movie,
          _unsavedMovie.id,
          true,
        );
        db.notifyFavoritesReplaced();
      });
      await until(tester, find.text(_unsavedMovie.title));
      await tester.tap(find.text(_unsavedMovie.title));
      final star = find.byWidgetPredicate(
        (widget) =>
            widget is OutlinedButton &&
            widget.key == const ValueKey('media.details.favorite') &&
            widget.enabled,
      );
      await until(tester, star);
      expect(find.text('In favorites'), findsOneWidget);
      await tester.tap(star);
      await until(tester, ready(2, filtered: false));
      expect(tester.takeException(), isNull);
    },
    requiresMediaKit: false,
  );

  for (final kind in [ContentKind.movie, ContentKind.series]) {
    navigationTest('cloud replacement refreshes ${kind.name} favorite state', (
      tester,
    ) async {
      final item = kind == ContentKind.movie ? _localMovie : _series;
      await pumpScreen(tester);
      await openSection(tester, kind == ContentKind.movie ? 'Movies' : 'Series');
      await until(tester, find.text(item.title));
      MediaTabView currentView() => tester.widget<MediaTabView>(
        find.byWidgetPredicate(
          (widget) => widget is MediaTabView && widget.kind == kind,
        ),
      );
      expect(currentView().isFavorite(item.id), isTrue);

      await tester.runAsync(() async {
        await db.clearFavorites(_active.id, kind);
        db.notifyFavoritesReplaced();
      });
      await drain(tester);
      expect(currentView().isFavorite(item.id), isFalse);
      expect(tester.takeException(), isNull);
    });
  }
}
