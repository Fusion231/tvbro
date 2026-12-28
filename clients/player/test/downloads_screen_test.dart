import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/downloads/vod_downloads.dart';
import 'package:iptvs/l10n/app_localizations.dart';
import 'package:iptvs/screens/downloads_screen.dart';
import 'package:iptvs/screens/media_tab_view.dart' show MediaThumbnail;
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/theme.dart';

import 'support/download_access.dart';

void main() {
  testWidgets(
    'only the latest completion is shown and none follows the user into playback',
    (tester) async {
      final events = StreamController<VodDownload>.broadcast();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(events.close);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: Scaffold(
            body: Stack(children: [DownloadCompleteNotice(events.stream)]),
          ),
        ),
      );
      events.add(_episode(VodStatus.ready));
      await tester.pumpAndSettle();
      expect(find.text('Download complete'), findsOneWidget);
      final movie = VodDownload(
        id: 'a',
        sourceId: 's',
        item: const MediaItem(id: 'a', title: 'Reef', kind: ContentKind.movie),
        status: VodStatus.ready,
        bytes: 536870912,
      );
      events.add(movie);
      await tester.pumpAndSettle();
      expect(find.textContaining('Reef'), findsOneWidget);
      expect(find.textContaining('Dolphins'), findsNothing);
      unawaited(
        navigator.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('Player')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      events.add(_episode(VodStatus.ready));
      await tester.pumpAndSettle();
      expect(find.text('Download complete'), findsNothing);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text('Download complete'), findsNothing);
      events.add(movie);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('Download complete'), findsNothing);
    },
  );

  for (final (status, label) in [
    (VodStatus.paused, 'Resume'),
    (VodStatus.failed, 'Retry'),
  ]) {
    testWidgets('$label requires Premium for partial downloads', (tester) async {
      final job = _episode(status);
      await _open(tester, [job], premium: false);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(job.status, status);
      expect(find.text('Download with Premium'), findsOneWidget);
    });
  }

  testWidgets('empty library refreshes free space and toggles Wi-Fi only', (
    tester,
  ) async {
    await _open(tester, []);
    expect(find.text('No downloads yet'), findsOneWidget);
    expect(find.textContaining('Select a movie or episode'), findsOneWidget);
    expect(find.textContaining('2 GB'), findsOneWidget);
    await tester.tap(find.text('Wi-Fi only'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
  });

  testWidgets(
    'remote pauses and resumes a partial episode without playing it',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await _open(tester, [_episode(VodStatus.downloading)]);
      expect(find.textContaining('Ocean'), findsOneWidget);
      expect(find.textContaining('S2E4'), findsOneWidget);
      expect(find.textContaining('Dolphins'), findsOneWidget);
      expect(find.textContaining('2 MB / 8 MB'), findsOneWidget);
      expect(find.textContaining('25%'), findsOneWidget);
      expect(find.byTooltip('Play'), findsNothing);
      expect(find.text('Pause').hitTestable(), findsOneWidget);
      expect(find.byType(MediaThumbnail), findsOneWidget);
      expect(find.byType(Switch), findsOneWidget);
      expect(
        tester.getCenter(find.text('Wi-Fi only')).dy,
        closeTo(tester.getCenter(find.text('Downloads')).dy, 4),
      );
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        .25,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('Paused'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Queued'), findsOneWidget);
    },
  );

  testWidgets('deleting a partial download requires explicit confirmation', (
    tester,
  ) async {
    await _open(tester, [_episode(VodStatus.waitingForWifi)]);
    expect(find.text('Waiting for Wi-Fi'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.textContaining('Delete “'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Waiting for Wi-Fi'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Paused'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete download'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('No downloads yet'), findsOneWidget);
  });

  testWidgets('generic failure is shown once when the total is unknown', (
    tester,
  ) async {
    final failed = _episode(VodStatus.failed)
      ..error = 'Download failed'
      ..total = null;
    await _open(tester, [failed]);
    expect(find.text('Download failed'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.text('2 MB'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
  });

  testWidgets(
    'after deleting with the remote OK targets the next file, not its trash',
    (tester) async {
      final next = _episode(VodStatus.downloading);
      await _open(tester, [_episode(VodStatus.queued), next]);
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.select);
      expect(find.byTooltip('Delete download'), findsOneWidget);
      await press(LogicalKeyboardKey.select);
      expect(next.status, VodStatus.paused);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets('phone shows controls below progress and supports unknown size', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final job = _episode(VodStatus.downloading)..total = null;
    await _open(tester, [job]);
    expect(find.textContaining('%'), findsNothing);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      isNull,
    );
    expect(
      tester.getTopLeft(find.text('Pause')).dy,
      greaterThan(
        tester.getBottomLeft(find.byType(LinearProgressIndicator)).dy,
      ),
    );
    await tester.tap(find.text('Pause'));
    await tester.pumpAndSettle();
    expect(find.text('Resume'), findsOneWidget);
  });

  testWidgets('Polish retry and failure details fit a small phone', (
    tester,
  ) async {
    final controller = AppLanguageController.instance;
    final original = controller.language;
    controller.preview(AppLanguage.polish);
    addTearDown(() => controller.preview(original));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _open(tester, [_episode(VodStatus.failed)]);
    expect(find.textContaining('S2O4'), findsOneWidget);
    expect(find.textContaining('Wolne miejsce'), findsOneWidget);
    expect(find.textContaining('Nie udało się zapisać'), findsOneWidget);
    await tester.tap(find.byTooltip('Ponów'));
    await tester.pumpAndSettle();
    expect(find.text('W kolejce'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ready episodes offer to resume at the saved time', (
    tester,
  ) async {
    final job = _episode(VodStatus.ready);
    await _open(tester, [job], premium: false);
    await tester.tap(find.text('Resume from 1:15'));
    await tester.pumpAndSettle();
    expect(find.text('Watch from beginning'), findsOneWidget);
    expect(find.text('Could not play this download.'), findsNothing);
  });

  testWidgets(
    'only ready downloads offer playback and errors hide file paths',
    (tester) async {
      await _open(tester, [
        _episode(VodStatus.paused),
        VodDownload(
          id: 'movie',
          sourceId: 'source',
          item: const MediaItem(
            id: '1',
            title: 'Reef',
            kind: ContentKind.movie,
          ),
          status: VodStatus.ready,
          bytes: 536870912,
        ),
      ]);
      expect(find.text('Reef'), findsOneWidget);
      expect(find.textContaining('512 MB'), findsOneWidget);
      await tester.tap(find.byTooltip('Play'));
      await tester.pumpAndSettle();
      expect(find.text('Could not play this download.'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
    },
  );
}

Future<void> _open(
  WidgetTester tester,
  List<VodDownload> items, {
  bool premium = true,
}) async {
  final service = _Library(items, DownloadAccess(active: premium));
  addTearDown(service.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.dark,
      home: DownloadsScreen(service: service),
    ),
  );
  if (items.any((d) => d.status == VodStatus.downloading && d.total == null)) {
    await tester.pump();
  } else {
    await tester.pumpAndSettle();
  }
}

VodDownload _episode(VodStatus status) => VodDownload(
  id: 'episode',
  sourceId: 'source',
  seriesTitle: 'Ocean',
  item: const MediaItem(
    id: '4',
    kind: ContentKind.episode,
    title: 'Dolphins',
    seasonNumber: 2,
    episodeNumber: 4,
  ),
  status: status,
  bytes: 2 * 1024 * 1024,
  total: 8 * 1024 * 1024,
  error: status == VodStatus.failed
      ? 'Could not save this download. Check free space.'
      : null,
);

class _Database extends Fake implements AppDatabase {}

class _Library extends Fake with ChangeNotifier implements VodDownloads {
  _Library(this.items, this.supporterAccess);

  @override
  final DownloadAccess supporterAccess;

  @override
  final List<VodDownload> items;

  @override
  bool wifiOnly = true;

  @override
  int? availableBytes;

  @override
  Future<MediaItem?> artworkFor(VodDownload job) async => job.item;

  @override
  Future<({AppDatabase db, String sourceId, PlaybackPosition? resume})>
  watchState(VodDownload job) async => (
    db: _Database(),
    sourceId: job.sourceId,
    resume: job.item.kind == ContentKind.episode
        ? PlaybackPosition(
            kind: job.item.kind,
            itemId: job.item.id,
            position: const Duration(seconds: 75),
            duration: const Duration(minutes: 10),
            updatedAt: DateTime(2026),
          )
        : null,
  );

  @override
  Future<void> refreshSpace() async {
    availableBytes = 2 * 1024 * 1024 * 1024;
    notifyListeners();
  }

  @override
  Future<void> setWifiOnly(bool value) async {
    wifiOnly = value;
    notifyListeners();
  }

  @override
  Future<void> pause(VodDownload item) async {
    item.status = VodStatus.paused;
    notifyListeners();
  }

  @override
  Future<void> resume(VodDownload item) async {
    item.status = VodStatus.queued;
    item.error = null;
    notifyListeners();
  }

  @override
  Future<void> delete(VodDownload item) async {
    items.remove(item);
    notifyListeners();
  }

  @override
  Future<Never> playback(VodDownload item) async {
    throw StateError('missing /private/media');
  }
}
