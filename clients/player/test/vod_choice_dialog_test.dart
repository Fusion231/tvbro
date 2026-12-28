import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/downloads/vod_options.dart';
import 'package:iptvs/l10n/app_localizations.dart';
import 'package:iptvs/screens/vod_choice_dialog.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/theme.dart';
import 'package:iptvs/widgets/focusable_card.dart';

const _movie = MediaItem(id: 'a', title: 'Movie', kind: ContentKind.movie);
const _other = MediaItem(
  id: 'b',
  title: 'Movie',
  kind: ContentKind.movie,
  extra: {'providerTitle': 'Movie HD'},
);
const _mb = 1024 * 1024;
const _large = VodOption(
  items: [_movie],
  quality: '1080p',
  bytes: 1024 * _mb,
  knownCount: 1,
);
const _small = VodOption(
  items: [_other],
  quality: '720p',
  bytes: 512 * _mb,
  knownCount: 1,
);

void main() {
  late Future<VodOption?> result;

  Future<void> open(
    WidgetTester tester,
    Stream<List<VodOption>> options, {
    bool season = false,
    int? freeBytes,
  }) async {
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.dark, home: const Scaffold()),
    );
    result = showDialog<VodOption>(
      context: tester.element(find.byType(Scaffold)),
      builder: (_) => VodChoiceDialog(
        title: season ? 'Season 1' : _movie.title,
        season: season,
        options: options,
        freeBytes: freeBytes,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('multiple versions require a choice even after sizes arrive', (
    tester,
  ) async {
    final focus = FocusManager.instance;
    final strategy = focus.highlightStrategy;
    focus.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
    addTearDown(() => focus.highlightStrategy = strategy);
    final stream = StreamController<List<VodOption>>();
    stream.add(const [
      _large,
      VodOption(items: [_other]),
    ]);
    await open(tester, stream.stream, freeBytes: 2048 * _mb);
    expect(find.textContaining('Free space: 2 GB'), findsOneWidget);
    expect(find.text('1 GB'), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_checked), findsNothing);
    expect(
      find.byWidgetPredicate((w) => w is FocusableCard && w.autofocus),
      findsNothing,
    );
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.textContaining('Checking…'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).enabled,
      false,
    );
    stream.add(const [_large, _small]);
    await stream.close();
    await tester.pumpAndSettle();
    expect(find.text('512 MB'), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_checked), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).enabled,
      false,
    );
    await tester.tap(find.text('720p'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(await result, same(_small));
  });

  testWidgets(
    'remote selection survives incoming metadata',
    (tester) async {
      debugIsTelevision = true;
      addTearDown(() => debugIsTelevision = false);
      final stream = StreamController<List<VodOption>>();
      stream.add([
        const VodOption(items: [_other]),
        VodOption(
          items: [
            _movie.copyWith(
              extra: {'providerTitle': 'https://host/movie/secret/file'},
            ),
          ],
        ),
      ]);
      await open(tester, stream.stream);
      expect(find.textContaining('Movie HD'), findsOneWidget);
      expect(find.textContaining('Version 2'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      stream.add(const [_small, _large]);
      await stream.close();
      await tester.pumpAndSettle();
      for (final key in [
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.enter,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
      expect(find.byType(VodChoiceDialog), findsNothing);
      expect(await result, same(_large));
    },
  );

  testWidgets(
    'blocks a file that would consume the reserve and allows cancel',
    (tester) async {
      await open(tester, Stream.value([_small]), freeBytes: 575 * _mb);
      expect(find.textContaining('Not enough space'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).enabled,
        false,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await result, isNull);
    },
  );

  testWidgets('one unknown source remains downloadable without a fake choice', (
    tester,
  ) async {
    const option = VodOption(items: [_movie]);
    await open(tester, Stream.value([option]));
    expect(find.byIcon(Icons.radio_button_checked), findsNothing);
    expect(find.text('Size unknown'), findsOneWidget);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(await result, same(option));
  });

  testWidgets('small screen shows a partial season total in Polish', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final language = AppLanguageController.instance;
    language.preview(AppLanguage.polish);
    addTearDown(() => language.preview(AppLanguage.english));
    const season = VodOption(
      items: [
        MediaItem(id: 'a', title: 'A', kind: ContentKind.episode),
        MediaItem(id: 'b', title: 'B', kind: ContentKind.episode),
      ],
      bytes: 300 * _mb,
      knownCount: 1,
    );
    await open(tester, Stream.value([season]), season: true);
    expect(find.text('Odcinki: 2 · Co najmniej 300 MB (1/2)'), findsOneWidget);
    await tester.tap(find.text('Pobierz').hitTestable());
    await tester.pumpAndSettle();
    expect(await result, same(season));
  });
}
