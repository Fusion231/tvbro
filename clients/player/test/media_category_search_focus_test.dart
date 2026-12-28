import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/screens/channel_list_chrome.dart';
import 'package:iptvs/screens/channel_list_screen.dart';
import 'package:iptvs/screens/global_search_view.dart';
import 'package:iptvs/screens/media_tab_view.dart';
import 'package:iptvs/sources/demo_source.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/sources/source_config.dart';
import 'package:iptvs/widgets/routed_focus_node.dart';

void main() {
  late Directory temp;
  late AppDatabase db;
  setUp(() async {
    temp = Directory.systemTemp.createTempSync('tvbro_category_focus_qa');
    db = await AppDatabase.openAt('${temp.path}/iptv.db');
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() async {
    await db.close();
    temp.deleteSync(recursive: true);
  });

  for (final kind in [ContentKind.movie, ContentKind.series]) {
    testWidgets('${kind.name} category focus after clearing search', (
      tester,
    ) async {
      final wasTelevision = isTelevision;
      debugIsTelevision = true;
      tester.view.physicalSize = const Size(873, 491);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        debugIsTelevision = wasTelevision;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final repo = LibraryRepository(
        source: _CategorySource(),
        db: db,
        metadataProviders: const [],
        autoEnrichMetadata: false,
      );
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: ChannelListScreen(
              repo: repo,
              config: const SourceConfig(
                id: 'demo',
                kind: SourceKind.demo,
                label: 'Demo',
                fields: {},
              ).withHiddenCategories(kind, {'hidden'}),
              store: SourceStore(),
            ),
          ),
        );
        await tester.tap(find.byKey(ValueKey('home-${kind.name}')));
        await _awaitCatalog(tester, filtered: false);

        await tester.pump();
        await tester.pump();
        final tab = tester.widget<MediaTabView>(find.byType(MediaTabView));
        expect(tab.visible, hasLength(64));
        expect(find.text('150 titles'), findsOneWidget);
        expect(_route, 'media.${kind.name}.first');
        expect(
          find.byKey(const ValueKey('media.category.handle')),
          findsOneWidget,
        );
        await _press(tester, LogicalKeyboardKey.arrowLeft);
        expect(_route, 'media.category.all');
        await _press(tester, LogicalKeyboardKey.arrowDown);
        expect(_route, 'media.category.action');
        await _press(tester, LogicalKeyboardKey.select);
        await _awaitCatalog(tester, filtered: true, waitForContentFocus: true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('100 titles'), findsOneWidget);
        final tiles = tester.widgetList<MediaGridTile>(
          find.byType(MediaGridTile),
        );
        expect(tiles.first.total, 100);
        expect(find.byType(MediaCategoryBar), findsNothing);
        expect(_route, 'media.${kind.name}.first');
        await _press(tester, LogicalKeyboardKey.arrowLeft);
        expect(_route, 'media.category.action');
        await _press(tester, LogicalKeyboardKey.arrowRight);
        await _press(tester, LogicalKeyboardKey.arrowUp);
        expect(_route, 'library.home');
        await _press(tester, LogicalKeyboardKey.arrowRight);
        expect(_route, 'live.search.cell');
        await _press(tester, LogicalKeyboardKey.select);
        await tester.enterText(find.byType(TextField), 'no-match');
        await tester.pump();
        expect(find.byType(GlobalSearchView), findsOneWidget);

        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.binding.handlePopRoute();
        await _awaitCatalog(tester, filtered: true);
        expect(_route, 'library.home');
        await _press(tester, LogicalKeyboardKey.arrowDown);
        expect(_route, 'media.${kind.name}.first');
        await _press(tester, LogicalKeyboardKey.arrowLeft);
        expect(_route, 'media.category.action');
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() => db.epgIngest.cancelAndWait());
        await tester.pump(const Duration(seconds: 11));
      }
    });
  }

  testWidgets(
    'TV remote reaches manual metadata refresh after the categories',
    (tester) async {
      final previous = isTelevision;
      debugIsTelevision = true;
      addTearDown(() => debugIsTelevision = previous);
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaCategoryBar(
              categories: const [],
              value: null,
              onChanged: (_) {},
              onRefreshMetadata: () => calls++,
            ),
          ),
        ),
      );
      tester
          .widget<FocusableActionDetector>(
            find.descendant(
              of: find.byKey(const ValueKey('media.category.all')),
              matching: find.byType(FocusableActionDetector),
            ),
          )
          .focusNode!
          .requestFocus();
      await tester.pump();
      await _press(tester, LogicalKeyboardKey.arrowDown);
      await _press(tester, LogicalKeyboardKey.select);
      expect(calls, 1);
      await _press(tester, LogicalKeyboardKey.arrowUp);
      expect(_route, 'media.category.all');
    },
  );
}

String get _route => focusRouteKey(FocusManager.instance.primaryFocus);

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump(const Duration(milliseconds: 150));
}

Future<void> _awaitCatalog(
  WidgetTester tester, {
  required bool filtered,
  bool waitForContentFocus = false,
}) async {
  final ready = find.byWidgetPredicate(
    (widget) =>
        widget is MediaTabView &&
        !widget.loading &&
        widget.categoryFilterActive == filtered &&
        widget.visible.isNotEmpty,
  );
  for (var frame = 0; frame < 40; frame++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (ready.evaluate().isNotEmpty &&
        (!waitForContentFocus || _route.endsWith('.first'))) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  fail('Catalog did not become ready (filtered=$filtered).');
}

class _CategorySource extends DemoSource {
  @override
  Future<List<MediaCategory>> mediaCategories(ContentKind kind) async => [
    MediaCategory(id: 'action', title: 'Action', kind: kind),
    MediaCategory(id: 'comedy', title: 'Comedy', kind: kind),
    MediaCategory(id: 'hidden', title: 'Hidden', kind: kind),
  ];

  @override
  Future<List<MediaItem>> mediaItems(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    int? maxPages,
  }) async => [
    for (final entry in const {
      'action': 100,
      'comedy': 50,
      'hidden': 10,
    }.entries)
      if (categoryId == null || categoryId == entry.key)
        for (var i = 0; i < entry.value; i++)
          MediaItem(
            id: '${kind.name}-${entry.key}-$i',
            title: '${entry.key} $i',
            kind: kind,
            categoryId: entry.key,
          ),
  ];
}
