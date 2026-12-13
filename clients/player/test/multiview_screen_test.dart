import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/player/multiview_controller.dart';
import 'package:iptvs/player/multiview_session.dart';
import 'package:iptvs/screens/live_tab_view.dart';
import 'package:iptvs/screens/multiview_channel_picker.dart'
    show MultiViewCategoryList;
import 'package:iptvs/screens/multiview_screen.dart';
import 'package:iptvs/sources/source.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  testWidgets('restored MultiView reopens and saves both panes on Back', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    const channel = Channel(
      id: 'sport',
      name: 'Sport',
      extra: {'url': 'https://provider.test/private-channel'},
    );
    const movie = MediaItem(
      id: 'film',
      title: 'Movie',
      kind: ContentKind.movie,
      extra: {'url': 'https://provider.test/private-movie'},
    );
    const lastPosition = Duration(minutes: 8);
    const currentPosition = Duration(minutes: 9);
    final playback = _PlaybackPlayer(position: currentPosition);
    final controller = _Controller(null)
      ..players[1] = Player(platformPlayer: playback);
    addTearDown(playback.dispose);
    addTearDown(controller.dispose);
    final store = MultiViewSessionStore('viewer', 'source');
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const Scaffold()),
    );
    navigator.currentState!.push<int>(
      MaterialPageRoute(
        builder: (_) => MultiViewScreen(
          controller: controller,
          channels: const [channel],
          openFirstPicker: true,
          savedSession: const MultiViewSavedSession(
            panes: [
              (kind: ContentKind.live, id: 'sport', aspect: 1, resumeFrom: null),
              (
                kind: ContentKind.movie,
                id: 'film',
                aspect: 2,
                resumeFrom: lastPosition,
              ),
            ],
            equalLayout: false,
            audioSlot: 1,
          ),
          restoredItems: const {
            0: (item: MultiViewItem.channel(channel), episodes: []),
            1: (item: MultiViewItem.media(movie), episodes: []),
          },
          onSaveSession: (session) async {
            await store.write(session, autoRestore: true);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.itemAt(0)?.channel, channel);
    expect(controller.itemAt(1)?.media, movie);
    expect(controller.handoff, (lastPosition, null));
    expect(controller.audioSlot, 1);
    expect(find.byKey(const ValueKey('multiview-picker-close')), findsNothing);
    expect(
      tester.getSize(find.byKey(const ValueKey('multiview-panel-0'))).width,
      greaterThan(
        tester.getSize(find.byKey(const ValueKey('multiview-panel-1'))).width,
      ),
    );
    final moviePicture = find.descendant(
      of: find.byKey(const ValueKey('multiview-video-1')),
      matching: find.byType(FittedBox),
    );
    expect(tester.widget<FittedBox>(moviePicture).fit, BoxFit.fill);

    await tester.tap(find.byKey(const ValueKey('multiview-layout-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('multiview-back')));
    await tester.pumpAndSettle();
    expect(find.byType(MultiViewScreen), findsNothing);
    final saved = await store.read();
    expect(saved.autoRestore, isTrue);
    expect(saved.session?.equalLayout, isTrue);
    expect(saved.session?.audioSlot, 1);
    expect(saved.session?.panes, [
      (kind: ContentKind.live, id: 'sport', aspect: 1, resumeFrom: null),
      (
        kind: ContentKind.movie,
        id: 'film',
        aspect: 2,
        resumeFrom: currentPosition,
      ),
    ]);
    expect((await MultiViewSessionStore('other', 'source').read()).session, isNull);
    expect((await MultiViewSessionStore('viewer', 'other').read()).session, isNull);
    final stored = await const FlutterSecureStorage().readAll();
    expect(stored.values.single, isNot(contains('provider.test')));
  });

  testWidgets('Android Back leaves while a pane is still closing', (
    tester,
  ) async {
    final first = Channel(id: '1', name: 'Sport');
    final second = Channel(id: '2', name: 'News');
    final controller = _Controller(first, secondary: second);
    final closed = Completer<void>();
    controller.pendingClose = closed.future;
    addTearDown(controller.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('Library')),
      ),
    );
    final popped = navigator.currentState!.push<int>(
      MaterialPageRoute(
        builder: (_) =>
            MultiViewScreen(controller: controller, channels: [first, second]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(controller.closedSlots, [1]);
    expect(find.text('Library'), findsOneWidget);
    expect(await popped, 0);
    closed.complete();
    await tester.pump();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'opening from Home immediately picks content for the first pane',
    (tester) async {
      const channel = Channel(id: '1', name: 'Sport');
      final controller = _Controller(null);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewScreen(
            controller: controller,
            channels: [channel],
            startEmpty: true,
            openFirstPicker: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final channelRow = find.byKey(const ValueKey('multiview-channel-1'));
      expect(channelRow.hitTestable(), findsOneWidget);
      await tester.tap(channelRow);
      await tester.pumpAndSettle();
      expect(controller.openCalls, [(0, channel)]);
    },
  );

  testWidgets('a movie brought from the player keeps the picker closed', (
    tester,
  ) async {
    const movie = MediaItem(id: '1', title: 'Movie', kind: ContentKind.movie);
    final controller = _Controller(null);
    addTearDown(controller.dispose);
    await controller.openMedia(0, movie);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: const [],
          startEmpty: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('multiview-picker-close')), findsNothing);
    expect(controller.itemAt(0)?.media, same(movie));
    expect(controller.itemAt(1), isNull);
  });

  testWidgets('remote OK opens the selected pane controls, then pauses', (
    tester,
  ) async {
    const first = Channel(id: '1', name: 'Sport');
    const second = Channel(id: '2', name: 'News');
    final playback = _PlaybackPlayer();
    addTearDown(playback.dispose);
    final controller = _Controller(first, secondary: second)
      ..players[0] = Player(platformPlayer: playback);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, second],
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('multiview-channel-label-0')),
      findsNothing,
    );

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.select);
    expect(playback.toggles, 0);
    await press(LogicalKeyboardKey.select);
    expect(playback.toggles, 1);
    expect(playback.state.playing, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('multiview-panel-0')), findsOneWidget);
    expect(controller.closedSlots, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a small picture-in-picture keeps playback controls reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(432, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final playback = _PlaybackPlayer();
    addTearDown(playback.dispose);
    const first = Channel(id: '1', name: 'Sport');
    const second = Channel(id: '2', name: 'News');
    final controller = _Controller(first, secondary: second)
      ..players[1] = Player(platformPlayer: playback);
    addTearDown(controller.dispose);
    await controller.openMedia(
      1,
      const MediaItem(id: 'film', title: 'Film', kind: ContentKind.movie),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, second],
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('multiview-layout-toggle')));
    await tester.pumpAndSettle();
    final inset = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-1')),
    );
    final insetChange = tester.getRect(
      find.byKey(const ValueKey('multiview-pane-change-1')),
    );
    expect(insetChange.left, greaterThanOrEqualTo(inset.left));
    await tester.tap(find.byKey(const ValueKey('multiview-panel-0')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(
      LogicalKeyboardKey.arrowRight,
      platform: 'android',
    );
    await tester.pumpAndSettle();

    final pause = find.byTooltip('Pause');
    expect(pause.hitTestable(), findsOneWidget);
    await tester.tap(pause);
    await tester.pumpAndSettle();
    expect(playback.state.playing, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('TV remote goes down to the inset and operates its buttons', (
    tester,
  ) async {
    debugIsTelevision = true;
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(() => debugIsTelevision = false);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const first = Channel(id: '1', name: 'Sport');
    const second = Channel(id: '2', name: 'News');
    const other = Channel(id: '3', name: 'Music');
    final playback = _PlaybackPlayer();
    addTearDown(playback.dispose);
    final controller = _Controller(first, secondary: second)
      ..players[1] = Player(platformPlayer: playback);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, second, other],
        ),
      ),
    );

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }

    _navigationFocus(tester, 'multiview-layout-toggle').requestFocus();
    await tester.pumpAndSettle();
    await press(LogicalKeyboardKey.select);
    await press(LogicalKeyboardKey.arrowDown);
    expect(
      _navigationFocus(tester, 'multiview-pane-change-1').hasPrimaryFocus,
      isTrue,
    );
    await press(LogicalKeyboardKey.arrowRight);
    expect(
      _navigationFocus(tester, 'multiview-audio-1').hasPrimaryFocus,
      isTrue,
    );
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowDown);
    expect(find.byTooltip('Pause').hitTestable(), findsOneWidget);
    await press(LogicalKeyboardKey.select);
    expect(playback.state.playing, isFalse);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play').hitTestable(), findsNothing);
    await press(LogicalKeyboardKey.arrowDown);
    expect(find.byTooltip('Play').hitTestable(), findsOneWidget);
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.select);
    expect(find.byKey(const ValueKey('multiview-channel-3')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('multiview-channel-3')));
    await tester.pumpAndSettle();
    expect(controller.openCalls, [(1, other)]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'TV toolbars hide with a focused button and wake safely with the remote',
    (tester) async {
      debugIsTelevision = true;
      addTearDown(() => debugIsTelevision = false);
      const first = Channel(id: '1', name: 'Sport');
      const second = Channel(id: '2', name: 'News');
      const other = Channel(id: '3', name: 'Music');
      final controller = _Controller(first, secondary: second);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewScreen(
            controller: controller,
            channels: [first, second, other],
          ),
        ),
      );
      await tester.pumpAndSettle();
      const change = ValueKey('multiview-pane-change-0');
      const back = ValueKey('multiview-back');

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.byKey(change).hitTestable(), findsNothing);
      expect(find.byKey(back).hitTestable(), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
      await tester.pumpAndSettle();
      expect(find.byKey(change).hitTestable(), findsOneWidget);
      expect(
        find.byKey(const ValueKey('multiview-picker-close')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('multiview-change-channel')),
        findsNothing,
      );

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(
        LogicalKeyboardKey.arrowRight,
        platform: 'android',
      );
      await tester.pumpAndSettle();
      expect(
        _navigationFocus(tester, 'multiview-audio-0').hasPrimaryFocus,
        isTrue,
      );
      expect(find.byKey(back).hitTestable(), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'a pane can choose a movie or episode even with no free TV channel',
    (tester) async {
      final first = Channel(id: '1', name: 'Sport');
      final second = Channel(id: '2', name: 'News');
      const movie = MediaItem(
        id: '1',
        title: 'The Movie',
        kind: ContentKind.movie,
      );
      const episode = MediaItem(
        id: '2',
        title: 'The Episode',
        kind: ContentKind.episode,
      );
      final controller = _Controller(first, secondary: second);
      addTearDown(controller.dispose);
      final pickedKinds = <ContentKind>[];
      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewScreen(
            controller: controller,
            channels: [first, second],
            pickMedia: (_, kind, playing, _) async {
              pickedKinds.add(kind);
              if (kind == ContentKind.series) {
                expect(playing, {(ContentKind.movie, movie.id)});
                return episode;
              }
              return movie;
            },
          ),
        ),
      );
      await tester.pump();

      Finder keyed(String id) => find.byKey(ValueKey(id));
      await tester.tap(keyed('multiview-pane-change-1'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(
        LogicalKeyboardKey.arrowRight,
        platform: 'windows',
      );
      await tester.pump();
      expect(
        tester
            .widget<ButtonStyleButton>(keyed('multiview-picker-movies'))
            .focusNode!
            .hasPrimaryFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter, platform: 'windows');
      await tester.pumpAndSettle();
      expect(controller.mediaOpens, [(1, movie)]);
      expect(controller.channelAt(0), same(first));

      await tester.tap(keyed('multiview-pane-change-1'));
      await tester.pumpAndSettle();
      await tester.tap(keyed('multiview-picker-series'));
      await tester.pumpAndSettle();
      expect(controller.mediaOpens, [(1, movie), (1, episode)]);
      expect(pickedKinds, [ContentKind.movie, ContentKind.series]);
      expect(controller.openCalls, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Android Back returns from the movie browser to the same drawer',
    (tester) async {
      const channel = Channel(id: '1', name: 'Sport');
      const other = Channel(id: '2', name: 'News');
      final controller = _Controller(channel, secondary: other);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewScreen(
            controller: controller,
            channels: [channel, other],
            pickMedia: (context, _, _, _) => Navigator.of(context)
                .push<MediaItem>(
                  MaterialPageRoute(
                    builder: (_) => const Scaffold(body: Text('Movie browser')),
                  ),
                ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('multiview-pane-change-1')));
      await tester.pumpAndSettle();
      final close = find.byKey(const ValueKey('multiview-picker-close'));
      await tester.tap(find.byKey(const ValueKey('multiview-picker-movies')));
      await tester.pumpAndSettle();
      final viewportWidth =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      expect(
        tester.getTopLeft(find.text('Movie browser')).dx,
        viewportWidth / 2,
      );
      expect(
        tester
            .getSize(
              find
                  .ancestor(
                    of: find.text('Movie browser'),
                    matching: find.byType(Scaffold),
                  )
                  .first,
            )
            .width,
        viewportWidth / 2,
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(close, findsOneWidget);
      expect(find.text('Movie browser'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(close, findsNothing);
      expect(controller.openCalls, isEmpty);
      expect(controller.mediaOpens, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('a failed pane can be changed when the controls return', (
    tester,
  ) async {
    final first = Channel(id: '1', name: 'Sport');
    final second = Channel(id: '2', name: 'News');
    final other = Channel(id: '3', name: 'Music');
    final controller = _Controller(first, secondary: second);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, second, other],
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    controller.fail(1, MultiViewOpenStatus.providerRefused);
    await tester.pump();

    expect(find.byIcon(Icons.chevron_right), findsNothing);
    expect(find.byKey(const ValueKey('multiview-retry-1')), findsNothing);
    expect(find.byKey(const ValueKey('multiview-return-first')), findsNothing);
    final change = find.byKey(const ValueKey('multiview-pane-change-1'));
    expect(change.hitTestable(), findsNothing);
    await tester.sendKeyEvent(
      LogicalKeyboardKey.arrowRight,
      platform: 'windows',
    );
    await tester.pumpAndSettle();
    expect(change.hitTestable(), findsOneWidget);
    expect(
      find.descendant(of: change, matching: find.text('Change')),
      findsOneWidget,
    );
    await tester.tap(change);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('multiview-channel-3')), findsOneWidget);
    expect(controller.openCalls, isEmpty);
    expect(controller.channelAt(0), same(first));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  for (final (platform, television) in [
    (TargetPlatform.windows, false),
    (TargetPlatform.android, false),
    (TargetPlatform.android, true),
  ]) {
    testWidgets(
      'shows progress only in the affected pane, television=$television',
      (tester) async {
        debugIsTelevision = television;
        addTearDown(() => debugIsTelevision = false);
        final first = Channel(id: '1', name: 'Sport 1');
        final second = Channel(id: '2', name: 'Sport 2');
        final controller = _Controller(first, secondary: second);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: MultiViewScreen(
              controller: controller,
              channels: [first, second],
            ),
          ),
        );
        await tester.pump();

        Finder insidePane(int slot, String label) => find.descendant(
          of: find.byKey(ValueKey('multiview-panel-$slot')),
          matching: find.text(label),
        );

        controller.reportProgress(openingSlot: 1);
        await tester.pump();
        expect(insidePane(0, 'Loading stream…'), findsNothing);
        expect(insidePane(1, 'Loading stream…'), findsOneWidget);

        controller.reportProgress(bufferingSlot: 1);
        await tester.pump();
        expect(insidePane(1, 'Loading stream…'), findsNothing);
        expect(insidePane(0, 'Buffering…'), findsNothing);
        expect(insidePane(1, 'Buffering…'), findsOneWidget);
        expect(find.byKey(const ValueKey('multiview-video-1')), findsOneWidget);

        controller.reportProgress();
        await tester.pump();
        expect(insidePane(1, 'Buffering…'), findsNothing);

        controller.reportProgress(bufferingSlot: 1);
        controller.fail(1, MultiViewOpenStatus.providerRefused);
        await tester.pump();
        expect(insidePane(1, 'Buffering…'), findsNothing);
        expect(find.text('Unavailable'), findsOneWidget);
        expect(find.byKey(const ValueKey('multiview-retry-1')), findsNothing);
        expect(controller.openCalls, isEmpty);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  testWidgets('TV remote moves directly between buttons and reaches Back', (
    tester,
  ) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    final controller = _Controller(
      Channel(id: '1', name: 'Sport 1'),
      secondary: Channel(id: '2', name: 'Sport 2'),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(controller: controller, channels: []),
      ),
    );
    await tester.pumpAndSettle();

    void expectFocus(String id) {
      expect(_navigationFocus(tester, id).hasPrimaryFocus, isTrue, reason: id);
    }

    Future<void> move(LogicalKeyboardKey key, String id) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
      expectFocus(id);
    }

    const right = LogicalKeyboardKey.arrowRight;
    const left = LogicalKeyboardKey.arrowLeft;
    expectFocus('multiview-pane-change-0');
    await move(right, 'multiview-audio-0');
    await move(right, 'multiview-fullscreen-0');
    await move(right, 'multiview-aspect-0');
    await move(right, 'multiview-pane-change-1');
    await move(left, 'multiview-aspect-0');
    await move(LogicalKeyboardKey.arrowUp, 'multiview-back');
    await move(right, 'multiview-layout-toggle');
    await move(left, 'multiview-back');

    await move(right, 'multiview-layout-toggle');
    await move(right, 'multiview-pane-change-0');
    controller.reportProgress(openingSlot: 0);
    await tester.pump();
    expectFocus('multiview-pane-change-0');
    await tester.sendKeyEvent(right, platform: 'android');
    await tester.pump();
    expectFocus('multiview-audio-0');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp, platform: 'android');
    await tester.pump();
    expectFocus('multiview-back');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android TV opens the TV category and playing row', (
    tester,
  ) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    final first = Channel(id: '1', name: 'Sport 1', categoryId: 'sport');
    final second = Channel(id: '2', name: 'Sport 2', categoryId: 'sport');
    final news = Channel(id: '3', name: 'News Live', categoryId: 'news');
    final controller = _Controller(first);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [news, first, second],
          categories: const [
            Category(id: 'sport', title: 'Sport'),
            Category(id: 'news', title: 'News'),
          ],
          initialCategoryId: 'sport',
          initialChannelId: first.id,
        ),
      ),
    );
    await tester.pumpAndSettle();

    Finder keyed(String id) => find.byKey(ValueKey(id));
    LiveChannelRow row(String id) => tester.widget(
      find.descendant(
        of: keyed('multiview-channel-$id'),
        matching: find.byType(LiveChannelRow),
      ),
    );
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }

    final category = keyed('multiview-category-sport');
    final toggle = keyed('multiview-category-toggle');
    expect(find.widgetWithText(ChoiceChip, 'Sport'), findsOneWidget);
    expect(category, findsNothing);
    expect(keyed('multiview-channel-3'), findsNothing);
    expect(row('1').cursor && row('1').listFocused, isTrue);
    expect(row('1').enabled, isFalse);
    expect(keyed('multiview-window-fullscreen'), findsNothing);
    await press(LogicalKeyboardKey.select);
    expect(controller.openCalls, isEmpty);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowRight);
    expect(
      tester.widget<ButtonStyleButton>(toggle).focusNode!.hasPrimaryFocus,
      isTrue,
    );
    await press(LogicalKeyboardKey.select);
    expect(
      tester
          .widget<MultiViewCategoryList>(keyed('multiview-category-list'))
          .focusNode
          .hasPrimaryFocus,
      isTrue,
    );
    expect(keyed('multiview-channel-1'), findsNothing);
    await press(LogicalKeyboardKey.select);
    expect(row('1').listFocused, isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(row('2').cursor, isTrue);
    await press(LogicalKeyboardKey.select);
    expect(controller.openCalls, [(1, second)]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final (platform, keyPlatform, size, moveToSecond, activate) in [
    (
      TargetPlatform.windows,
      'windows',
      const Size(1280, 720),
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.enter,
    ),
    (
      TargetPlatform.android,
      'android',
      const Size(432, 900),
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.select,
    ),
    (
      TargetPlatform.android,
      'android',
      const Size(900, 432),
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.select,
    ),
  ]) {
    testWidgets(
      'remote reaches playback controls in ${size.width} x ${size.height}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final first = Channel(id: '1', name: 'Sport 1');
        final second = Channel(id: '2', name: 'Tennis Live');
        final news = Channel(id: '3', name: 'News');
        final controller = _Controller(first, secondary: second);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: MultiViewScreen(
              controller: controller,
              channels: [first, second, news],
            ),
          ),
        );
        await tester.pumpAndSettle();

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: keyPlatform);
          await tester.pumpAndSettle();
        }

        Future<void> goBack() async {
          if (platform == TargetPlatform.android) {
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
          } else {
            await press(LogicalKeyboardKey.escape);
          }
        }

        await press(moveToSecond);
        final pane = tester.widget<Focus>(
          find
              .descendant(
                of: find.byKey(const ValueKey('multiview-panel-1')),
                matching: find.byType(Focus),
              )
              .first,
        );
        expect(pane.focusNode?.hasPrimaryFocus, isTrue);
        expect(controller.audioSlot, 0);
        await press(activate);
        expect(controller.audioSlot, 1);
        expect(pane.focusNode?.hasPrimaryFocus, isTrue);
        await press(LogicalKeyboardKey.arrowRight);
        expect(
          _navigationFocus(tester, 'multiview-pane-change-1').hasPrimaryFocus,
          isTrue,
        );
        await press(LogicalKeyboardKey.arrowRight);
        expect(
          _navigationFocus(tester, 'multiview-audio-1').hasPrimaryFocus,
          isTrue,
        );
        expect(find.byIcon(Icons.chevron_right), findsNothing);
        await press(LogicalKeyboardKey.arrowRight);
        await press(activate);
        expect(
          find.byKey(const ValueKey('multiview-layout-toggle')),
          findsNothing,
        );
        expect(controller.closedSlots, isEmpty);

        await goBack();
        expect(pane.focusNode?.hasPrimaryFocus, isTrue);
        if (size.height > size.width) await press(LogicalKeyboardKey.arrowUp);
        await press(LogicalKeyboardKey.arrowUp);
        await press(LogicalKeyboardKey.arrowRight);
        expect(
          _navigationFocus(tester, 'multiview-layout-toggle').hasPrimaryFocus,
          isTrue,
        );
        await press(activate);
        await press(LogicalKeyboardKey.arrowDown);
        expect(pane.focusNode?.hasPrimaryFocus, isTrue);
        await press(LogicalKeyboardKey.arrowRight);
        expect(
          _navigationFocus(tester, 'multiview-pane-change-1').hasPrimaryFocus,
          isTrue,
        );
        await press(activate);
        expect(find.byKey(const ValueKey('multiview-picker-close')), findsOne);
        expect(controller.openCalls, isEmpty);
        expect(controller.closedSlots, isEmpty);

        await goBack();
        expect(
          find.byKey(const ValueKey('multiview-picker-close')),
          findsNothing,
        );
        expect(
          _navigationFocus(tester, 'multiview-pane-change-1').hasPrimaryFocus,
          isTrue,
        );
        await press(LogicalKeyboardKey.arrowDown);
        expect(pane.focusNode?.hasPrimaryFocus, isTrue);
        expect(controller.openCalls, isEmpty);
        await press(LogicalKeyboardKey.arrowUp);
        await press(LogicalKeyboardKey.arrowUp);
        expect(
          _navigationFocus(tester, 'multiview-back').hasPrimaryFocus,
          isTrue,
        );
        await press(activate);
        expect(controller.closedSlots, [1]);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  testWidgets('opens the handed-off film from the mounted primary pane', (
    tester,
  ) async {
    const film = MediaItem(id: 'film', title: 'Film', kind: ContentKind.movie);
    const stream = StreamInfo(
      url: 'https://test.invalid/movie.mp4',
      isLive: false,
    );
    const position = Duration(minutes: 2);
    final controller = _Controller(null);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: const [],
          startEmpty: true,
          initialPlayback: (
            item: const MultiViewItem.media(film),
            resumeFrom: position,
            stream: stream,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.mediaOpens, [(0, film)]);
    expect(controller.handoff, (position, stream));
    expect(find.byKey(const ValueKey('multiview-video-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('multiview-video-1')), findsNothing);
  });

  testWidgets('both pane controls share the top row at TCL logical size', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const first = Channel(id: '1', name: 'Sport 1');
    const second = Channel(id: '2', name: 'Tennis Live');
    final controller = _Controller(first, secondary: second);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, second],
        ),
      ),
    );
    final left = tester.getRect(
      find.byKey(const ValueKey('multiview-aspect-0')),
    );
    final right = tester.getRect(
      find.byKey(const ValueKey('multiview-aspect-1')),
    );
    expect(left.top, right.top);
    expect(
      left.left,
      greaterThan(
        tester.getRect(find.byKey(const ValueKey('multiview-top-bar'))).right,
      ),
    );
  });

  testWidgets(
    'top actions sit beside Back and transport sits at the bottom edge',
    (tester) async {
      final first = Channel(id: '1', name: 'Sport 1');
      final second = Channel(id: '2', name: 'Tennis Live');
      final playback = _PlaybackPlayer();
      addTearDown(playback.dispose);
      final controller = _Controller(first, secondary: second)
        ..players[0] = Player(platformPlayer: playback);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MultiViewScreen(
            controller: controller,
            channels: [first, second],
          ),
        ),
      );
      await tester.pumpAndSettle();

      double opacity(String key) =>
          tester.widget<AnimatedOpacity>(find.byKey(ValueKey(key))).opacity;
      final backRect = tester.getRect(
        find.byKey(const ValueKey('multiview-back')),
      );
      final actions = find.byKey(const ValueKey('multiview-layout-toggle'));
      final actionRect = tester.getRect(actions);
      expect(actionRect.left, greaterThanOrEqualTo(backRect.right));
      expect(actionRect.center.dy, closeTo(backRect.center.dy, 2));
      final transport = tester.getRect(
        find.byKey(const ValueKey('multiview-transport-0')),
      );
      final panel = tester.getRect(
        find.byKey(const ValueKey('multiview-panel-0')),
      );
      expect(transport.bottom, panel.bottom);
      expect(opacity('multiview-top-actions'), 1);
      expect(opacity('multiview-transport-0'), 1);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(opacity('multiview-top-actions'), 0);
      expect(opacity('multiview-transport-0'), 0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(250, 250));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(const Offset(265, 260));
      await tester.pumpAndSettle();
      expect(opacity('multiview-top-actions'), 1);
      expect(opacity('multiview-transport-0'), 1);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(
        LogicalKeyboardKey.arrowUp,
        platform: 'windows',
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(
        LogicalKeyboardKey.arrowRight,
        platform: 'windows',
      );
      await tester.pumpAndSettle();
      expect(opacity('multiview-top-actions'), 1);
      expect(
        _navigationFocus(tester, 'multiview-layout-toggle').hasPrimaryFocus,
        isTrue,
      );

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(opacity('multiview-top-actions'), 0);
      expect(controller.openCalls, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('remote opens the picker directly from an empty pane', (
    tester,
  ) async {
    final first = Channel(id: '1', name: 'Sport 1');
    final second = Channel(id: '2', name: 'Sport 2');
    final controller = _Controller(first);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, second],
          startEmpty: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final pane = tester.widget<Focus>(
      find
          .descendant(
            of: find.byKey(const ValueKey('multiview-panel-1')),
            matching: find.byType(Focus),
          )
          .first,
    );
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'windows');
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.arrowRight);
    expect(pane.focusNode?.hasPrimaryFocus, isTrue);
    await press(LogicalKeyboardKey.enter);
    expect(find.byKey(const ValueKey('multiview-channel-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('multiview-retry-1')), findsNothing);
    expect(controller.openCalls, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('searching locally opens only the selected second channel', (
    tester,
  ) async {
    final first = Channel(id: '1', name: 'Sport 1');
    final tennis = Channel(id: '2', name: 'Tennis Live');
    final news = Channel(id: '3', name: 'News');
    final controller = _Controller(first)..failedOpens = 1;

    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, tennis, news],
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(controller.openCalls, isEmpty);
    final search = find.byKey(const ValueKey('multiview-channel-search'));
    await tester.tap(search);
    await tester.pump();
    await tester.enterText(search, 'tennis');
    await tester.pump();

    expect(find.text('Tennis Live'), findsOneWidget);
    expect(find.text('News'), findsNothing);
    expect(controller.openCalls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('multiview-channel-2')));
    await tester.pump();

    expect(controller.openCalls, hasLength(1));
    expect(controller.openCalls.single.$1, 1);
    expect(controller.openCalls.single.$2, same(tennis));
    expect(find.byKey(const ValueKey('multiview-retry-1')), findsNothing);
    expect(find.text('Reconnecting…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(controller.openCalls, [(1, tennis), (1, tennis)]);
    expect(controller.channelAt(1), same(tennis));
    expect(find.text('Reconnecting…'), findsNothing);
  });

  testWidgets('a fullscreen interruption reloads only the failed channel', (
    tester,
  ) async {
    final first = Channel(id: '1', name: 'Sport 1');
    final second = Channel(id: '2', name: 'Tennis Live');
    final controller = _Controller(first, secondary: second);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          controller: controller,
          channels: [first, second],
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('multiview-panel-1')));
    await tester.pump();
    expect(controller.audioSlot, 1);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('multiview-panel-1')),
        matching: find.byWidgetPredicate(
          (widget) => switch (widget) {
            AnimatedContainer(
              decoration: BoxDecoration(border: final Border _),
            ) =>
              true,
            DecoratedBox(decoration: BoxDecoration(border: final Border _)) =>
              true,
            _ => false,
          },
        ),
      ),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('multiview-fullscreen-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.closedSlots, isEmpty);
    expect(controller.channelAt(0), same(first));
    expect(controller.channelAt(1), same(second));

    controller.fail(1);
    await tester.pump();

    expect(find.text('Reconnecting…'), findsOneWidget);
    expect(find.byKey(const ValueKey('multiview-retry-1')), findsNothing);
    await tester.pump(const Duration(seconds: 59));
    expect(controller.openCalls, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(controller.openCalls, [(1, second)]);
    expect(controller.channelAt(0), same(first));
    expect(controller.channelAt(1), same(second));
  });
}

FocusNode _navigationFocus(WidgetTester tester, String id) =>
    switch (tester.widget(find.byKey(ValueKey(id)))) {
      final IconButton button => button.focusNode!,
      final TextButton button => button.focusNode!,
      _ => throw StateError('Expected a navigation button.'),
    };

class _Controller extends MultiViewController {
  _Controller(Channel? primary, {Channel? secondary})
    : _channels = {if (primary != null) 0: primary},
      super(
        resolve: (_) => throw StateError('The UI must not resolve channels.'),
        hasAccess: () async => true,
      ) {
    if (secondary != null) _channels[1] = secondary;
  }

  final Map<int, Channel> _channels;
  final Map<int, MediaItem> _media = {};
  final players = <int, Player>{};
  final List<(int, Channel)> openCalls = [];
  final List<(int, MediaItem)> mediaOpens = [];
  (Duration?, StreamInfo?)? handoff;
  final List<int> closedSlots = [];
  Future<void>? pendingClose;
  final List<MultiViewOpenStatus?> _errors = [null, null];
  int? _audioSlot = 0;
  int? _openingSlot;
  int? _bufferingSlot;
  int failedOpens = 0;

  @override
  Channel? channelAt(int slot) => _channels[slot];

  @override
  Player? playerAt(int slot) => players[slot];

  @override
  MultiViewItem? itemAt(int slot) {
    if (_media[slot] case final item?) return MultiViewItem.media(item);
    return super.itemAt(slot);
  }

  @override
  Widget? videoAt(int slot, {BoxFit fit = BoxFit.contain}) => FittedBox(
    fit: fit,
    child: const ColoredBox(color: Colors.black),
  );

  @override
  MultiViewOpenStatus? errorAt(int slot) => _errors[slot];

  @override
  bool get opening => _openingSlot != null;

  @override
  bool openingAt(int slot) => _openingSlot == slot;

  @override
  bool bufferingAt(int slot) => _bufferingSlot == slot;

  void reportProgress({int? openingSlot, int? bufferingSlot}) {
    _openingSlot = openingSlot;
    _bufferingSlot = bufferingSlot;
    notifyListeners();
  }

  @override
  int? get audioSlot => _audioSlot;

  @override
  Future<MultiViewOpenResult> open(int slot, Channel channel) async {
    openCalls.add((slot, channel));
    if (failedOpens > 0) {
      failedOpens--;
      return const MultiViewOpenResult(MultiViewOpenStatus.failed);
    }
    _errors[slot] = null;
    if (_channels.isEmpty && _media.isEmpty) _audioSlot = slot;
    _channels[slot] = channel;
    notifyListeners();
    return const MultiViewOpenResult(MultiViewOpenStatus.opened);
  }

  @override
  Future<MultiViewOpenResult> openMedia(
    int slot,
    MediaItem item, {
    Duration? resumeFrom,
    StreamInfo? stream,
  }) async {
    mediaOpens.add((slot, item));
    handoff = (resumeFrom, stream);
    if (_channels.isEmpty && _media.isEmpty) _audioSlot = slot;
    _channels.remove(slot);
    _media[slot] = item;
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
    if (pendingClose case final pending?) await pending;
    _channels.remove(slot);
    _media.remove(slot);
    notifyListeners();
  }

  void fail(
    int slot, [
    MultiViewOpenStatus status = MultiViewOpenStatus.failed,
  ]) {
    _channels.remove(slot);
    _errors[slot] = status;
    notifyListeners();
  }

  @override
  Future<void> close() async {
    _channels.clear();
    _media.clear();
    notifyListeners();
  }
}

class _PlaybackPlayer extends PlatformPlayer {
  _PlaybackPlayer({Duration position = Duration.zero})
    : super(configuration: const PlayerConfiguration()) {
    state = state.copyWith(playing: true, position: position);
  }

  int toggles = 0;

  @override
  Future<void> playOrPause() => state.playing ? pause() : play();

  @override
  Future<void> pause() async {
    toggles++;
    state = state.copyWith(playing: false);
    playingController.add(state.playing);
  }

  @override
  Future<void> play() async {
    toggles++;
    state = state.copyWith(playing: true);
    playingController.add(state.playing);
  }
}
