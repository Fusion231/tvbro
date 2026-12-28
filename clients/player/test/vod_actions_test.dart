import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/downloads/vod_downloads.dart';
import 'package:iptvs/screens/media_tab_view.dart';
import 'package:iptvs/sources/demo_source.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/theme.dart';

import 'support/download_access.dart';

const _movie = MediaItem(id: 'm', title: 'Movie', kind: ContentKind.movie);
const _show = MediaItem(id: 's', title: 'Series', kind: ContentKind.series);
const _season = MediaItem(
  id: 'one',
  title: 'Season 1',
  kind: ContentKind.season,
  parentId: 's',
  seasonNumber: 1,
);

MediaItem _episode(int number) => MediaItem(
  id: 'e$number',
  title: 'Episode $number',
  kind: ContentKind.episode,
  parentId: 'one',
  seasonNumber: 1,
  episodeNumber: number,
);

class _History extends Fake implements AppDatabase {
  @override
  Stream<void> get playbackPositionsChanged => const Stream.empty();
  @override
  Stream<void> get playbackPositionsReplaced => const Stream.empty();
  @override
  Future<List<MediaItem>> readCachedSeriesEpisodes(
    String sourceId,
    String seriesId, {
    bool onlyIfStarted = false,
  }) async => [];
  @override
  Future<Map<String, PlaybackPosition>> readEpisodePlaybackPositions(
    String sourceId,
    List<String> itemIds,
  ) async => {};
}

class _Catalog extends LibraryRepository {
  _Catalog({this.stalled = false})
    : super(source: DemoSource(), db: _History());
  final bool stalled;

  MediaLibrarySnapshot _page(ContentKind kind, MediaItem? parent, int page) =>
      MediaLibrarySnapshot(
        kind: kind,
        parentId: parent?.id,
        items: kind == ContentKind.season
            ? [_season]
            : [
                _episode(2),
                _episode(1),
                if (page >= 2) _episode(4),
                if (page == 3) ...[_episode(3), _episode(2)],
              ],
        categories: const [],
        fromCache: true,
        syncedAt: null,
        loadedPages: page,
        totalPages: kind == ContentKind.season ? 1 : 3,
      );

  @override
  Future<MediaLibrarySnapshot> loadMedia(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    bool forceRefresh = false,
    bool enrichChildren = true,
    void Function(MediaLibrarySnapshot)? onCachedPreview,
  }) async => _page(kind, parent, 1);

  @override
  Future<MediaLibrarySnapshot> loadMoreMediaFromSnapshot(
    MediaLibrarySnapshot snapshot, {
    MediaItem? parent,
  }) async => stalled
      ? snapshot
      : _page(snapshot.kind, parent, snapshot.loadedPages + 1);
}

void main() {
  Future<List<List<String>>> details(
    WidgetTester tester,
    MediaItem item, {
    bool stalled = false,
    Future<int>? result,
    VoidCallback? open,
    VodDownload? current,
    DownloadAccess? access,
  }) async {
    tester.view.physicalSize = isTelevision
        ? const Size(1280, 720)
        : const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final batches = <List<String>>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: MediaDetailsSheet(
          repo: _Catalog(stalled: stalled),
          supporterAccess: access ?? DownloadAccess(),
          item: item,
          favorite: false,
          onToggleFavorite: () async => false,
          onPlay: item == _movie ? () => fail('Unexpected playback') : null,
          onPlayEpisode: (_) => fail('Unexpected episode playback'),
          onOpenDownloads: open,
          currentDownload: () => current,
          onDownload: (items) async {
            batches.add([for (final item in items) item.id]);
            return result ?? items.length;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    return batches;
  }

  testWidgets('a free movie viewer sees Premium before download preparation', (
    tester,
  ) async {
    final batches = await details(
      tester,
      _movie,
      access: DownloadAccess(active: false),
    );
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(batches, isEmpty);
    expect(find.text('Download with Premium'), findsOneWidget);
    expect(find.text('Preparing download…'), findsNothing);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Play'), findsOneWidget);
  });

  testWidgets('a season waits for Premium and continues after refresh', (
    tester,
  ) async {
    final access = DownloadAccess(active: false);
    final batches = await details(tester, _show, access: access);
    final season = find.text('Download season');
    await tester.ensureVisible(season);
    await tester.tap(season);
    await tester.pumpAndSettle();
    expect(batches, isEmpty);
    expect(find.text('Download with Premium'), findsOneWidget);
    access.active = true;
    await tester.tap(find.text('Refresh access'));
    await tester.pumpAndSettle();
    expect(batches.single, ['e1', 'e2', 'e3', 'e4']);
  });

  testWidgets('a movie downloads without starting playback', (tester) async {
    var opened = false;
    final batches = await details(tester, _movie, open: () => opened = true);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(batches, [
      ['m'],
    ]);
    expect(find.text('Added to downloads: 1').hitTestable(), findsOneWidget);
    expect(find.text('Show downloads'), findsOneWidget);
    await tester.tap(find.text('Show downloads'));
    await tester.pumpAndSettle();
    expect(opened, isTrue);
  });

  testWidgets('pending work stays visible and ignores double presses', (
    tester,
  ) async {
    final pending = Completer<int>();
    final batches = await details(tester, _movie, result: pending.future);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text('Preparing download…'), findsOneWidget);
    await tester.tap(find.text('Download'));
    pending.complete(0);
    await tester.pumpAndSettle();
    expect(batches, hasLength(1));
    expect(find.text('Already in downloads'), findsOneWidget);
  });

  testWidgets(
    'TV indicates the current transfer and highlights just the focused action',
    (tester) async {
      debugIsTelevision = true;
      addTearDown(() => debugIsTelevision = false);
      final job = VodDownload(
        id: 'm',
        sourceId: 'source',
        item: _movie,
        bytes: 64,
        total: 100,
        status: VodStatus.downloading,
      );
      await details(tester, _movie, current: job);
      expect(find.text('Downloading 64%'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      final play = tester.widget<FilledButton>(
        find.byKey(const ValueKey('media.details.play')),
      );
      final download = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('media.details.download')),
      );
      expect(download.focusNode!.hasFocus, isTrue);
      expect(
        download.style!.backgroundColor!.resolve({WidgetState.focused}),
        AppColors.accent,
      );
      expect(play.style!.backgroundColor!.resolve({}), isNot(AppColors.accent));
    },
  );

  testWidgets('a tapped episode and all season pages queue separately', (
    tester,
  ) async {
    final batches = await details(tester, _show);
    final episode = find.byTooltip('Download S1E1');
    await tester.ensureVisible(episode);
    await tester.tap(episode);
    await tester.pumpAndSettle();
    expect(batches, [
      ['e1'],
    ]);
    final season = find.text('Download season');
    await tester.ensureVisible(season);
    await tester.tap(season);
    await tester.pumpAndSettle();
    expect(batches, [
      ['e1'],
      ['e1', 'e2', 'e3', 'e4'],
    ]);
    expect(find.text('Added to downloads: 4'), findsOneWidget);
  });

  testWidgets('a stalled page rejects the whole season', (tester) async {
    final batches = await details(tester, _show, stalled: true);
    final season = find.text('Download season');
    await tester.ensureVisible(season);
    await tester.tap(season);
    await tester.pumpAndSettle();
    expect(batches, isEmpty);
    expect(find.text('Could not add to downloads.'), findsOneWidget);
  });

  testWidgets('the remote can download the selected episode and season', (
    tester,
  ) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    final batches = await details(tester, _show);
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowDown);
    expect(find.text('Download episode').hitTestable(), findsOneWidget);
    await press(LogicalKeyboardKey.enter);
    expect(batches, [
      ['e1'],
    ]);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.enter);
    expect(batches.last, ['e1', 'e2', 'e3', 'e4']);
  });
}
