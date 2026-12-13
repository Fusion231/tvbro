import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/player/multiview_controller.dart';
import 'package:iptvs/screens/live_controller.dart';
import 'package:iptvs/screens/live_tab_view.dart';
import 'package:iptvs/screens/multiview_channel_picker.dart';
import 'package:iptvs/screens/multiview_screen.dart';
import 'package:iptvs/sources/source.dart';

class _GuideRepo extends Fake implements LibraryRepository {
  final requests = <String>[];

  @override
  Future<({Map<String, Programme> now, Map<String, Programme> next})>
  nowNext({List<String>? channelIds}) async {
    requests.addAll(channelIds!);
    final start = DateTime.now();
    return (
      now: {
        for (final id in channelIds)
          id: Programme(
            channelId: id,
            title: 'Programme $id',
            start: start,
            stop: start.add(const Duration(hours: 1)),
          ),
      },
      next: <String, Programme>{},
    );
  }
}

void main() {
  testWidgets('MultiView reads the guide only for built rows', (tester) async {
    final repo = _GuideRepo();
    final guide = LiveController(repo: repo);
    addTearDown(guide.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewChannelPicker(
          title: 'Choose channel',
          channels: [
            for (var i = 0; i < 5000; i++) Channel(id: '$i', name: 'TV $i'),
          ],
          guide: guide,
          categories: const [],
          favoriteIds: const {},
          now: const {},
          next: const {},
          categoryChannelIds: const {},
          playingChannelIds: const {},
          bottomSheet: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(repo.requests, contains('0'));
    expect(repo.requests.length, lessThan(64));
    expect(find.textContaining('Programme 0'), findsWidgets);
    final search = find.byKey(const ValueKey('multiview-channel-search'));
    await tester.tap(search);
    await tester.pump();
    await tester.enterText(search, 'TV 4999');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(repo.requests, contains('4999'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Programme 4999'), findsWidgets);
    expect(repo.requests.length, lessThan(64));
  });

  testWidgets('Escape collapses categories before dismissing the TV picker', (
    tester,
  ) async {
    var dismissals = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewChannelPicker(
          title: 'Choose channel',
          channels: const [Channel(id: '1', name: 'Channel one')],
          categories: const [Category(id: 'news', title: 'News')],
          favoriteIds: const {},
          now: const {},
          next: const {},
          categoryChannelIds: const {},
          playingChannelIds: const {},
          bottomSheet: false,
          onDismiss: () => dismissals++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('multiview-category-toggle'));
    final favorites = find.byKey(
      const ValueKey('multiview-category-favorites'),
    );
    expect(
      tester.getRect(toggle).left,
      greaterThan(tester.getRect(favorites).right),
    );
    expect(tester.getCenter(toggle).dy, tester.getCenter(favorites).dy);
    final search = find.byKey(const ValueKey('multiview-channel-search'));
    expect(tester.getRect(toggle).right, closeTo(tester.getRect(search).right, 1));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('multiview-category-news')),
      findsOneWidget,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(dismissals, 0);
    expect(find.byKey(const ValueKey('multiview-category-news')), findsNothing);
    expect(toggle, findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Android Back collapses categories before dismissing TV picker', (
    tester,
  ) async {
    var dismissals = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewChannelPicker(
          title: 'Choose channel',
          channels: const [Channel(id: '1', name: 'Channel one')],
          categories: const [Category(id: 'news', title: 'News')],
          favoriteIds: const {},
          now: const {},
          next: const {},
          categoryChannelIds: const {},
          playingChannelIds: const {},
          bottomSheet: false,
          onDismiss: () => dismissals++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('multiview-category-toggle')));
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(dismissals, 0);
    expect(find.byKey(const ValueKey('multiview-category-news')), findsNothing);
    expect(
      find.byKey(const ValueKey('multiview-category-toggle')),
      findsOneWidget,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'TV starts in the first category and can replace it from the right list',
    (tester) async {
      final selected = Channel(
        id: '1',
        name: 'Selected channel',
        categoryId: 'news',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewChannelPicker(
            title: 'Choose channel',
            channels: [
              selected,
              Channel(id: '2', name: 'Other channel', categoryId: 'sport'),
            ],
            categories: const [
              Category(id: 'news', title: 'News group'),
              Category(id: 'sport', title: 'Sport group'),
            ],
            favoriteIds: const {},
            now: const {},
            next: const {},
            categoryChannelIds: const {},
            playingChannelIds: const {},
            bottomSheet: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final categoryToggle = find.byKey(
        const ValueKey('multiview-category-toggle'),
      );
      final newsCategory = find.byKey(
        const ValueKey('multiview-category-news'),
      );
      expect(categoryToggle, findsOneWidget);
      expect(
        find.byKey(const ValueKey('multiview-category-all')),
        findsNothing,
      );
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'News group'))
            .selected,
        isTrue,
      );
      expect(find.byKey(const ValueKey('multiview-channel-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('multiview-channel-2')), findsNothing);

      await tester.tap(categoryToggle);
      await tester.pumpAndSettle();
      expect(newsCategory.hitTestable(), findsOneWidget);
      expect(
        find.byKey(const ValueKey('multiview-category-list')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('multiview-channel-1')), findsNothing);
      expect(find.byKey(const ValueKey('multiview-channel-2')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('multiview-category-sport')));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Sport group'))
            .selected,
        isTrue,
      );
      expect(find.byKey(const ValueKey('multiview-channel-1')), findsNothing);
      expect(find.byKey(const ValueKey('multiview-channel-2')), findsOneWidget);
      expect(newsCategory, findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('a burst of remote keys reveals and chooses the newest TV row', (
    tester,
  ) async {
    final channels = List.generate(
      600,
      (index) =>
          Channel(id: '$index', name: 'Channel $index', categoryId: 'news'),
    );
    final now = DateTime(2026, 12, 3, 10);
    Channel? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewChannelPicker(
          title: 'Choose channel',
          channels: channels,
          categories: const [Category(id: 'news', title: 'News group')],
          favoriteIds: const {},
          next: const {},
          categoryChannelIds: const {},
          now: {
            for (final channel in channels.where(
              (channel) => int.parse(channel.id).isEven,
            ))
              channel.id: Programme(
                channelId: channel.id,
                start: now,
                stop: now.add(const Duration(hours: 1)),
                title: 'News',
              ),
          },
          playingChannelIds: const {},
          bottomSheet: false,
          onChoose: (channel) => chosen = channel,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(
      LogicalKeyboardKey.arrowDown,
      platform: 'android',
    );
    for (var index = 1; index < 70; index++) {
      await tester.sendKeyRepeatEvent(
        LogicalKeyboardKey.arrowDown,
        platform: 'android',
      );
    }
    await tester.sendKeyUpEvent(
      LogicalKeyboardKey.arrowDown,
      platform: 'android',
    );
    await tester.pump();
    await tester.pump();
    final latest = find.byKey(const ValueKey('multiview-channel-70'));
    expect(latest.hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<LiveChannelRow>(
            find.descendant(of: latest, matching: find.byType(LiveChannelRow)),
          )
          .cursor,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    expect(chosen, same(channels[70]));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a burst in the category list applies the new visible category', (
    tester,
  ) async {
    final categories = List.generate(
      120,
      (index) => Category(id: '$index', title: 'Group $index'),
    );
    final channels = List.generate(
      120,
      (index) =>
          Channel(id: '$index', name: 'Channel $index', categoryId: '$index'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewChannelPicker(
          title: 'Choose channel',
          channels: channels,
          categories: categories,
          favoriteIds: const {},
          now: const {},
          next: const {},
          categoryChannelIds: const {},
          playingChannelIds: const {},
          bottomSheet: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('multiview-category-toggle')));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(
      LogicalKeyboardKey.arrowDown,
      platform: 'android',
    );
    for (var index = 1; index < 65; index++) {
      await tester.sendKeyRepeatEvent(
        LogicalKeyboardKey.arrowDown,
        platform: 'android',
      );
    }
    await tester.sendKeyUpEvent(
      LogicalKeyboardKey.arrowDown,
      platform: 'android',
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('multiview-category-65')).hitTestable(),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Group 65'))
          .selected,
      isTrue,
    );
    expect(find.byKey(const ValueKey('multiview-channel-65')), findsOneWidget);
    expect(find.byKey(const ValueKey('multiview-channel-0')), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('source tabs are even, selected and remote navigable', (
    tester,
  ) async {
    final selections = <ContentKind>[];
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewChannelPicker(
          title: 'Choose channel',
          channels: const [Channel(id: '1', name: 'Channel one')],
          categories: const [],
          favoriteIds: const {},
          now: const {},
          next: const {},
          categoryChannelIds: const {},
          playingChannelIds: const {},
          bottomSheet: false,
          onPickMedia: (kind) async {
            selections.add(kind);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tv = find.byKey(const ValueKey('multiview-picker-tv'));
    final movies = find.byKey(const ValueKey('multiview-picker-movies'));
    final series = find.byKey(const ValueKey('multiview-picker-series'));
    expect(tester.getSize(tv).width, closeTo(tester.getSize(movies).width, 1));
    expect(tester.getSize(tv).width, closeTo(tester.getSize(series).width, 1));
    final tvSemantics = tester.getSemantics(tv);
    final tvIsSelected = tvSemantics.hasFlag(SemanticsFlag.isSelected);
    final tvIsButton = tvSemantics.hasFlag(SemanticsFlag.isButton);
    semantics.dispose();
    expect(tvIsSelected, isTrue);
    expect(tvIsButton, isTrue);

    final tvButton = tester.widget<OutlinedButton>(tv);
    final moviesButton = tester.widget<OutlinedButton>(movies);
    tvButton.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(moviesButton.focusNode!.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selections, [ContentKind.movie]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('picker reveals the TV group and its playing channel', (
    tester,
  ) async {
    final otherCategoryChannel = Channel(id: 'sport', name: 'Sport');
    final news = [
      for (var index = 0; index < 36; index++)
        Channel(id: 'news-$index', name: 'News $index'),
    ];
    final playing = news[24];
    final selected = <Channel?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              selected.add(
                await Navigator.of(context).push(
                  MaterialPageRoute<Channel>(
                    builder: (_) => MultiViewChannelPicker(
                      title: 'Choose channel',
                      channels: [otherCategoryChannel, ...news],
                      categories: [
                        for (var index = 0; index < 8; index++)
                          Category(id: 'group-$index', title: 'Group $index'),
                        const Category(id: 'my-news', title: 'My news'),
                      ],
                      favoriteIds: const {},
                      now: const {},
                      next: const {},
                      categoryChannelIds: {
                        'my-news': news.map((channel) => channel.id).toSet(),
                      },
                      playingChannelIds: {playing.id},
                      initialCategoryId: 'my-news',
                      initialChannelId: playing.id,
                      bottomSheet: false,
                    ),
                  ),
                ),
              );
            },
            child: const Text('Open picker'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();

    Finder keyed(String id) => find.byKey(ValueKey(id));
    LiveChannelRow row(Channel channel) => tester.widget(
      find.descendant(
        of: keyed('multiview-channel-${channel.id}'),
        matching: find.byType(LiveChannelRow),
      ),
    );
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'windows');
      await tester.pumpAndSettle();
    }

    final category = keyed('multiview-category-my-news');
    final categoryToggle = keyed('multiview-category-toggle');
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'My news'))
          .selected,
      isTrue,
    );
    expect(category, findsNothing);
    expect(keyed('multiview-channel-${otherCategoryChannel.id}'), findsNothing);
    expect(
      keyed('multiview-channel-${playing.id}').hitTestable(),
      findsOneWidget,
    );
    expect(row(playing).cursor, isTrue);
    expect(row(playing).listFocused, isTrue);
    expect(row(playing).enabled, isFalse);
    await press(LogicalKeyboardKey.enter);
    expect(selected, isEmpty);

    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowRight);
    expect(
      tester.widget<OutlinedButton>(categoryToggle).focusNode?.hasPrimaryFocus,
      isTrue,
    );
    await press(LogicalKeyboardKey.enter);
    expect(
      tester
          .widget<MultiViewCategoryList>(keyed('multiview-category-list'))
          .focusNode
          .hasPrimaryFocus,
      isTrue,
    );
    expect(category.hitTestable(), findsOneWidget);
    for (var index = 0; index < 8; index++) {
      await press(LogicalKeyboardKey.arrowUp);
    }
    await press(LogicalKeyboardKey.arrowUp);
    expect(
      tester.widget<OutlinedButton>(categoryToggle).focusNode?.hasPrimaryFocus,
      isTrue,
    );
    await press(LogicalKeyboardKey.arrowDown);
    expect(
      tester
          .widget<MultiViewCategoryList>(keyed('multiview-category-list'))
          .focusNode
          .hasPrimaryFocus,
      isTrue,
    );
    await press(LogicalKeyboardKey.enter);
    expect(row(playing).cursor, isTrue);
    expect(row(playing).listFocused, isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(row(news[25]).cursor, isTrue);
    await press(LogicalKeyboardKey.enter);
    expect(selected, [news[25]]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('picker can start at a TV favorite', (tester) async {
    final favorite = Channel(id: '2', name: 'Favorite channel');
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewChannelPicker(
          title: 'Choose channel',
          channels: [
            Channel(id: '1', name: 'Other channel'),
            favorite,
          ],
          categories: const [],
          favoriteIds: {favorite.id},
          now: const {},
          next: const {},
          categoryChannelIds: const {},
          playingChannelIds: const {},
          initialFavoritesOnly: true,
          initialChannelId: favorite.id,
          bottomSheet: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Other channel'), findsNothing);
    expect(
      tester.widget<LiveChannelRow>(find.byType(LiveChannelRow)).cursor,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('multiview-category-favorites')),
          )
          .selected,
      isTrue,
    );
  });

  for (final (platform, keyPlatform, activate) in [
    (TargetPlatform.windows, 'windows', LogicalKeyboardKey.enter),
    (TargetPlatform.android, 'android', LogicalKeyboardKey.select),
  ]) {
    testWidgets('remote can leave rows, choose a filter and search', (
      tester,
    ) async {
      tester.view.physicalSize = platform == TargetPlatform.android
          ? const Size(432, 900)
          : const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final first = Channel(id: '1', name: 'Sport 1');
      final news = Channel(id: '2', name: 'News');
      final music = Channel(id: '3', name: 'Music');
      final controller = _Controller(first);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewScreen(
            controller: controller,
            channels: [first, news, music],
            favoriteIds: {news.id, music.id},
            categories: [
              for (var index = 0; index < 8; index++)
                Category(id: 'group-$index', title: 'Category $index'),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key, platform: keyPlatform);
        await tester.pumpAndSettle();
      }

      expect(find.byKey(const ValueKey('multiview-picker-close')), findsOne);
      await press(LogicalKeyboardKey.arrowLeft);
      final active = tester.widget<ChoiceChip>(
        find.byKey(const ValueKey('multiview-category-active')),
      );
      expect(active.focusNode?.hasPrimaryFocus, isTrue);
      await press(LogicalKeyboardKey.arrowRight);
      await press(activate);
      final favorites = tester.widget<ChoiceChip>(
        find.byKey(const ValueKey('multiview-category-favorites')),
      );
      expect(favorites.selected, isTrue);
      expect(find.byKey(const ValueKey('multiview-channel-1')), findsNothing);
      await press(LogicalKeyboardKey.arrowRight);
      final categories = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('multiview-category-toggle')),
      );
      expect(categories.focusNode?.hasPrimaryFocus, isTrue);
      await press(activate);
      for (var index = 0; index < 7; index++) {
        await press(LogicalKeyboardKey.arrowDown);
      }
      final last = find.byKey(const ValueKey('multiview-category-group-7'));
      expect(
        tester
            .widget<MultiViewCategoryList>(
              find.byKey(const ValueKey('multiview-category-list')),
            )
            .focusNode
            .hasPrimaryFocus,
        isTrue,
      );
      expect(last.hitTestable(), findsOne);
      for (var index = 0; index < 7; index++) {
        await press(LogicalKeyboardKey.arrowUp);
      }
      await press(LogicalKeyboardKey.arrowUp);
      await press(activate);
      await press(LogicalKeyboardKey.arrowUp);
      await press(activate);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      if (platform == TargetPlatform.android) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      } else {
        await press(LogicalKeyboardKey.escape);
      }
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(find.byKey(const ValueKey('multiview-picker-close')), findsOne);
      await press(activate);
      tester.testTextInput.enterText('Music');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('multiview-channel-2')), findsNothing);
      expect(controller.openCalls, isEmpty);
      await press(activate);
      expect(controller.openCalls, [(1, music)]);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets(
    'picker keeps playing Live rows and filters loaded metadata locally',
    (tester) async {
      final first = Channel(
        id: '1',
        name: 'Arena 1',
        number: 1,
        categoryId: 'provider-sport',
      );
      final second = Channel(
        id: '2',
        name: 'Arena 2',
        number: 2,
        categoryId: 'provider-sport',
      );
      final news = Channel(
        id: '3',
        name: 'News 24',
        number: 3,
        categoryId: 'news',
      );
      final tennis = Channel(
        id: '4',
        name: 'Tennis Live',
        number: 4,
        categoryId: 'provider-sport',
      );
      final now = Programme(
        channelId: first.id,
        start: DateTime(2026, 12, 2, 12),
        stop: DateTime(2026, 12, 2, 13),
        title: 'League match',
      );
      final next = Programme(
        channelId: first.id,
        start: DateTime(2026, 12, 2, 13),
        stop: DateTime(2026, 12, 2, 14),
        title: 'Evening news',
      );
      final controller = _Controller(first, secondary: second);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewScreen(
            controller: controller,
            channels: [first, second, news, tennis],
            categories: const [
              Category(id: 'sport', title: 'Sport'),
              Category(id: 'news', title: 'News'),
            ],
            favoriteIds: const {'3', '4'},
            now: {first.id: now},
            next: {first.id: next},
            categoryChannelIds: const {
              'sport': {'1', '2', '4'},
            },
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('multiview-pane-change-1')));
      await tester.pumpAndSettle();

      final firstRow = find.byKey(const ValueKey('multiview-channel-1'));
      expect(firstRow, findsOneWidget);
      expect(find.byKey(const ValueKey('multiview-channel-2')), findsOneWidget);
      expect(find.byTooltip('Currently playing'), findsNWidgets(2));
      expect(
        find.descendant(of: firstRow, matching: find.text('01')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: firstRow,
          matching: find.byType(LinearProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('League match'), findsOneWidget);
      expect(find.textContaining('Evening news'), findsOneWidget);
      await tester.tap(firstRow);
      await tester.pumpAndSettle();
      expect(controller.openCalls, isEmpty);

      await tester.tap(
        find.byKey(const ValueKey('multiview-category-favorites')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('multiview-channel-1')), findsNothing);
      expect(find.byKey(const ValueKey('multiview-channel-2')), findsNothing);
      expect(find.byKey(const ValueKey('multiview-channel-3')), findsOneWidget);
      expect(find.byKey(const ValueKey('multiview-channel-4')), findsOneWidget);

      final search = find.byKey(const ValueKey('multiview-channel-search'));
      await tester.tap(search);
      await tester.pump();
      await tester.enterText(search, 'tennis');
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('multiview-channel-3')), findsNothing);
      expect(find.byKey(const ValueKey('multiview-channel-4')), findsOneWidget);
      expect(controller.openCalls, isEmpty);
      expect(
        find.byKey(const ValueKey('multiview-picker-close')),
        findsOneWidget,
      );

      await tester.enterText(search, '');
      final categoryToggle = find.byKey(
        const ValueKey('multiview-category-toggle'),
      );
      await tester.ensureVisible(categoryToggle);
      await tester.pumpAndSettle();
      await tester.tap(categoryToggle);
      await tester.pumpAndSettle();
      final sportCategory = find.byKey(
        const ValueKey('multiview-category-sport'),
      );
      await tester.ensureVisible(sportCategory);
      await tester.pumpAndSettle();
      await tester.tap(sportCategory);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('multiview-channel-3')), findsNothing);
      expect(find.byKey(const ValueKey('multiview-channel-4')), findsOneWidget);
      expect(controller.openCalls, isEmpty);

      await tester.tap(find.byKey(const ValueKey('multiview-picker-close')));
      await tester.pumpAndSettle();
      expect(controller.openCalls, isEmpty);
      expect(controller.channelAt(0), same(first));
      expect(controller.channelAt(1), same(second));

      await tester.tap(find.byKey(const ValueKey('multiview-pane-change-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('multiview-channel-4')));
      await tester.pumpAndSettle();
      expect(controller.openCalls, hasLength(1));
      expect(controller.openCalls.single, (1, tennis));
      expect(controller.channelAt(0), same(first));
      expect(controller.channelAt(1), same(tennis));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('keyboard selects the next row after the playing channel', (
    tester,
  ) async {
    final first = Channel(id: '1', name: 'Sport 1');
    final second = Channel(id: '2', name: 'Tennis Live');
    final news = Channel(id: '3', name: 'News');
    final music = Channel(id: '4', name: 'Music');
    final controller = _Controller(first, secondary: second);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, second, news, music],
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('multiview-pane-change-1')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(controller.openCalls, hasLength(1));
    expect(controller.openCalls.single, (1, news));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets(
    'category and search reset the selected row to the visible list start',
    (tester) async {
      final first = Channel(id: '1', name: 'Current one');
      final second = Channel(id: '2', name: 'Current two');
      final channels = [
        first,
        second,
        for (var index = 3; index <= 40; index++)
          Channel(
            id: '$index',
            name: 'News channel $index',
            categoryId: 'news',
          ),
      ];
      final controller = _Controller(first, secondary: second);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewScreen(
            controller: controller,
            channels: channels,
            categories: const [Category(id: 'news', title: 'News')],
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('multiview-pane-change-1')));
      await tester.pumpAndSettle();

      final list = find.byType(ListView);
      final firstNewsRow = find.byKey(const ValueKey('multiview-channel-3'));
      await tester.drag(list, const Offset(0, -3000));
      await tester.pumpAndSettle();
      final categoryToggle = find.byKey(
        const ValueKey('multiview-category-toggle'),
      );
      await tester.ensureVisible(categoryToggle);
      await tester.pumpAndSettle();
      await tester.tap(categoryToggle);
      await tester.pumpAndSettle();
      final newsCategory = find.byKey(
        const ValueKey('multiview-category-news'),
      );
      await tester.ensureVisible(newsCategory);
      await tester.pumpAndSettle();
      await tester.tap(newsCategory);
      await tester.pumpAndSettle();

      expect(firstNewsRow, findsOneWidget);
      final listRect = tester.getRect(list);
      final firstNewsRect = tester.getRect(firstNewsRow);
      expect(firstNewsRect.top, greaterThanOrEqualTo(listRect.top));
      expect(firstNewsRect.bottom, lessThanOrEqualTo(listRect.bottom));

      await tester.drag(list, const Offset(0, -3000));
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('multiview-channel-search'));
      await tester.tap(search);
      await tester.pump();
      await tester.enterText(search, 'News channel');
      await tester.pumpAndSettle();
      final searchedListRect = tester.getRect(list);
      final searchedFirstNewsRect = tester.getRect(firstNewsRow);
      expect(
        searchedFirstNewsRect.top,
        greaterThanOrEqualTo(searchedListRect.top),
      );
      expect(
        searchedFirstNewsRect.bottom,
        lessThanOrEqualTo(searchedListRect.bottom),
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(controller.openCalls, [(1, channels[2])]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('Escape cancels the picker without changing either stream', (
    tester,
  ) async {
    final first = Channel(id: '1', name: 'Sport 1');
    final second = Channel(id: '2', name: 'Tennis Live');
    final available = Channel(id: '3', name: 'News');
    final controller = _Controller(first, secondary: second);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, second, available],
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('multiview-pane-change-0')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('multiview-picker-close')),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('multiview-picker-close')), findsNothing);
    expect(controller.openCalls, isEmpty);
    expect(controller.channelAt(0), same(first));
    expect(controller.channelAt(1), same(second));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Android picker rows remain scrollable with the keyboard inset', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(432, 900);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    final first = Channel(id: '1', name: 'Arena 1');
    final channels = [
      first,
      for (var index = 2; index <= 20; index++)
        Channel(id: '$index', name: 'Channel $index'),
    ];
    final controller = _Controller(first);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(controller: controller, channels: channels),
      ),
    );
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('multiview-channel-search'));
    expect(search, findsOneWidget);
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(
      FocusManager.instance.primaryFocus?.context?.widget,
      isNot(isA<EditableText>()),
    );
    expect(find.byType(ListView), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(search);
    await tester.pump();
    await tester.enterText(search, 'channel');
    await tester.pumpAndSettle();
    final list = find.byType(ListView);
    final lastRow = find.byKey(const ValueKey('multiview-channel-20'));
    final scrollable = find.descendant(
      of: list,
      matching: find.byType(Scrollable),
    );
    expect(lastRow, findsNothing);
    await tester.drag(list, const Offset(0, -280));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      greaterThan(0),
    );
    await tester.scrollUntilVisible(lastRow, 200, scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(lastRow, findsOneWidget);
    expect(controller.openCalls, isEmpty);
    expect(tester.takeException(), isNull);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('multiview-picker-close')),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('multiview-picker-close')), findsNothing);
    expect(controller.channelAt(0), same(first));
    expect(controller.openCalls, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'Android landscape sheet retains a scrollable list with the keyboard open',
    (tester) async {
      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 160);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      final first = Channel(id: '1', name: 'Arena 1');
      final channels = [
        first,
        for (var index = 2; index <= 20; index++)
          Channel(id: '$index', name: 'News $index'),
      ];
      final controller = _Controller(first);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewScreen(controller: controller, channels: channels),
        ),
      );
      await tester.pumpAndSettle();

      final list = find.byType(ListView);
      final scrollable = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      expect(
        find.byKey(const ValueKey('multiview-category-all')),
        findsNothing,
      );
      expect(tester.getSize(list).height, greaterThan(0));
      await tester.drag(list, const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(scrollable).position.pixels,
        greaterThan(0),
      );
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('multiview-picker-close')),
        findsNothing,
      );
      expect(controller.openCalls, isEmpty);
      expect(controller.channelAt(0), same(first));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}

class _Controller extends MultiViewController {
  _Controller(Channel primary, {Channel? secondary})
    : _channels = {0: primary, if (secondary != null) 1: secondary},
      super(
        resolve: (_) => throw StateError('The UI must not resolve channels.'),
        hasAccess: () async => true,
      );

  final Map<int, Channel> _channels;
  final List<(int, Channel)> openCalls = [];
  final List<int> closedSlots = [];
  final List<MultiViewOpenStatus?> _errors = [null, null];
  int? _audioSlot = 0;

  @override
  Channel? channelAt(int slot) => _channels[slot];

  @override
  Widget? videoAt(int slot, {BoxFit fit = BoxFit.contain}) =>
      const ColoredBox(color: Colors.black);

  @override
  MultiViewOpenStatus? errorAt(int slot) => _errors[slot];

  @override
  bool get opening => false;

  @override
  int? get audioSlot => _audioSlot;

  @override
  Future<MultiViewOpenResult> open(int slot, Channel channel) async {
    openCalls.add((slot, channel));
    _channels[slot] = channel;
    _errors[slot] = null;
    notifyListeners();
    return const MultiViewOpenResult(MultiViewOpenStatus.opened);
  }

  @override
  Future<void> selectAudio(int slot) async {
    _audioSlot = slot;
    notifyListeners();
  }

  @override
  Future<void> closeSlot(int slot) async {
    closedSlots.add(slot);
    _channels.remove(slot);
    notifyListeners();
  }

  @override
  Future<void> close() async {
    _channels.clear();
    notifyListeners();
  }
}
