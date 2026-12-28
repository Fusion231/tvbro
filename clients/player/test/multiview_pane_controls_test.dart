import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/l10n/app_localizations.dart';
import 'package:iptvs/player/multiview_pane_controls.dart';
import 'package:iptvs/theme.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  testWidgets('Down from play reaches direct seeking and Up returns', (
    tester,
  ) async {
    final operations = <String>[];
    final platform = _FakePlayer(operations)
      ..state = const PlayerState(
        position: Duration(seconds: 40),
        duration: Duration(minutes: 2),
      );
    final player = Player(platformPlayer: platform);
    final scope = FocusNode();
    final play = FocusNode();
    addTearDown(player.dispose);
    addTearDown(scope.dispose);
    addTearDown(play.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MultiViewPaneControls(
            player: player,
            isLive: false,
            entryFocus: play,
            scopeFocus: scope,
          ),
        ),
      ),
    );
    play.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 100));
    expect(operations, ['seek:30']);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(play.hasPrimaryFocus, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('pane focus starts at play and traverses horizontally', (
    tester,
  ) async {
    final operations = <String>[];
    final player = Player(platformPlayer: _FakePlayer(operations));
    final scopeFocus = FocusNode();
    final entryFocus = FocusNode();
    final bubbledKeys = <LogicalKeyboardKey>[];
    addTearDown(player.dispose);
    addTearDown(scopeFocus.dispose);
    addTearDown(entryFocus.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Focus(
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent &&
                  (event.logicalKey == LogicalKeyboardKey.arrowUp ||
                      event.logicalKey == LogicalKeyboardKey.arrowDown ||
                      event.logicalKey == LogicalKeyboardKey.escape)) {
                bubbledKeys.add(event.logicalKey);
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: MultiViewPaneControls(
              player: player,
              isLive: false,
              entryFocus: entryFocus,
              scopeFocus: scopeFocus,
            ),
          ),
        ),
      ),
    );
    entryFocus.requestFocus();
    await tester.pump();

    expect(entryFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(operations, ['play']);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(entryFocus.hasPrimaryFocus, isFalse);
    expect(
      Focus.of(tester.element(find.byTooltip(tr('Back 10 seconds')))).hasFocus,
      isTrue,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).border?.top.color ==
                AppColors.accent,
      ),
      findsOneWidget,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(bubbledKeys, [
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.escape,
    ]);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'settings menu stays inside the viewport above a bottom-right anchor',
    (tester) async {
      tester.view.physicalSize = const Size(320, 240);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(
        left: 12,
        top: 14,
        right: 20,
        bottom: 18,
      );
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => tester.view.padding = FakeViewPadding.zero);

      final player = Player(platformPlayer: _FakePlayer([]));
      final scopeFocus = FocusNode();
      final entryFocus = FocusNode();
      var aspectChanges = 0;
      addTearDown(player.dispose);
      addTearDown(scopeFocus.dispose);
      addTearDown(entryFocus.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: MultiViewPaneControls(
                    player: player,
                    isLive: true,
                    entryFocus: entryFocus,
                    scopeFocus: scopeFocus,
                    aspectLabel: 'Wide',
                    onCycleAspect: () => aspectChanges++,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final trigger = find.byTooltip(tr('Playback settings'));
      final triggerFocus = tester
          .widget<FocusableActionDetector>(
            find.ancestor(
              of: trigger,
              matching: find.byType(FocusableActionDetector),
            ),
          )
          .focusNode!;
      triggerFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      final menuItem = find.byType(MenuItemButton);
      expect(menuItem, findsOneWidget);
      final menuItemFocus = tester
          .widget<TextButton>(
            find.descendant(of: menuItem, matching: find.byType(TextButton)),
          )
          .focusNode!;
      expect(menuItemFocus.hasPrimaryFocus, isTrue);

      final menuRect = tester.getRect(menuItem);
      final triggerRect = tester.getRect(trigger);
      expect(menuRect.left, greaterThanOrEqualTo(12));
      expect(menuRect.top, greaterThanOrEqualTo(14));
      expect(menuRect.right, lessThanOrEqualTo(300));
      expect(menuRect.bottom, lessThanOrEqualTo(222));
      expect(menuRect.bottom, lessThanOrEqualTo(triggerRect.top));

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(aspectChanges, 1);
      expect(triggerFocus.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(triggerFocus.hasPrimaryFocus, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('track menu uses the root viewport from a compact pane overlay', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 240);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(
      left: 12,
      top: 14,
      right: 20,
      bottom: 18,
    );
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => tester.view.padding = FakeViewPadding.zero);

    final operations = <String>[];
    final platformPlayer = _FakePlayer(operations);
    platformPlayer.state = platformPlayer.state.copyWith(
      tracks: Tracks(
        audio: [
          for (var index = 0; index < 8; index++)
            AudioTrack('$index', 'Long audio track $index', 'eng'),
        ],
      ),
    );
    final player = Player(platformPlayer: platformPlayer);
    final scopeFocus = FocusNode();
    final entryFocus = FocusNode();
    addTearDown(player.dispose);
    addTearDown(scopeFocus.dispose);
    addTearDown(entryFocus.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              Positioned(
                right: 0,
                bottom: 0,
                width: 140,
                height: 120,
                child: Overlay(
                  initialEntries: [
                    OverlayEntry(
                      builder: (_) => Positioned(
                        right: 0,
                        bottom: 0,
                        child: MultiViewPaneControls(
                          player: player,
                          isLive: true,
                          entryFocus: entryFocus,
                          scopeFocus: scopeFocus,
                          aspectLabel: 'Wide',
                          onCycleAspect: () {},
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final trigger = find.byTooltip(tr('Audio track'));
    final triggerFocus = tester
        .widget<FocusableActionDetector>(
          find.ancestor(
            of: trigger,
            matching: find.byType(FocusableActionDetector),
          ),
        )
        .focusNode!;
    triggerFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final menuViewport = tester.getRect(find.byType(Scrollable).last);
    expect(menuViewport.height, greaterThan(120));
    expect(menuViewport.left, greaterThanOrEqualTo(12));
    expect(menuViewport.top, greaterThanOrEqualTo(14));
    expect(menuViewport.right, lessThanOrEqualTo(300));
    expect(menuViewport.bottom, lessThanOrEqualTo(222));
    final menuItems = find.byType(MenuItemButton);
    expect(menuItems, findsNWidgets(8));
    final firstItem = tester.getRect(menuItems.first);
    expect(firstItem.left, greaterThanOrEqualTo(12));
    expect(firstItem.right, lessThanOrEqualTo(300));
    expect(triggerFocus.hasPrimaryFocus, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final secondItemFocus = tester
        .widget<TextButton>(
          find.descendant(
            of: menuItems.at(1),
            matching: find.byType(TextButton),
          ),
        )
        .focusNode!;
    expect(secondItemFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(operations, ['audio:1']);
    expect(triggerFocus.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(triggerFocus.hasPrimaryFocus, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _FakePlayer extends PlatformPlayer {
  _FakePlayer(this.operations)
    : super(configuration: const PlayerConfiguration());

  final List<String> operations;

  @override
  Future<void> seek(Duration target) async =>
      operations.add('seek:${target.inSeconds}');

  @override
  Future<void> play() async {
    operations.add('play');
    state = state.copyWith(playing: true);
    playingController.add(true);
  }

  @override
  Future<void> pause() async {
    operations.add('pause');
    state = state.copyWith(playing: false);
    playingController.add(false);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    operations.add('audio:${track.id}');
  }

  @override
  Future<void> stop() async {}
}
