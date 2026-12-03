// Set TVBRO_DVR_FIXTURE to a directory containing a live.m3u8 HLS playlist
// without ENDLIST and its MPEG-TS segments. Run with flutter test -d windows.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:iptvs/dvr/dvr_scheduler.dart';
import 'package:iptvs/dvr/dvr_service.dart';
import 'package:iptvs/player/playback_backend.dart';
import 'package:iptvs/player/player_screen.dart';
import 'package:iptvs/screens/recording_schedule_dialog.dart';
import 'package:iptvs/screens/recordings_screen.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/theme.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const fixturePath = String.fromEnvironment('TVBRO_DVR_FIXTURE');

  testWidgets(
    'scheduled recording starts and stops on time and plays from disk',
    (tester) async {
      MediaKit.ensureInitialized();
      final directory = await Directory.systemTemp.createTemp('tvbro-dvr-qa-');
      final fixture = Directory(fixturePath);
      final files = <String, File>{
        await for (final entity in fixture.list())
          if (entity is File) entity.uri.pathSegments.last: entity,
      };
      expect(files, contains('live.m3u8'));
      final source = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      source.listen((request) async {
        final file = files[request.uri.pathSegments.last];
        final response = request.response;
        if (file == null) {
          response.statusCode = HttpStatus.notFound;
        } else {
          response.headers.contentType = ContentType.parse(
            file.path.endsWith('.m3u8')
                ? 'application/vnd.apple.mpegurl'
                : 'video/mp2t',
          );
          response.contentLength = await file.length();
          await response.addStream(file.openRead());
        }
        await response.close();
      });
      final requestedAt = Completer<DateTime>();
      var service = DvrService(directory: directory);
      var scheduler = DvrScheduler(
        service: service,
        directory: directory,
        resolveStream: (job) async {
          expect(job.channelId, 'ocean');
          if (!requestedAt.isCompleted) requestedAt.complete(DateTime.now());
          return StreamInfo(
            url: 'http://127.0.0.1:${source.port}/live.m3u8',
            isLive: true,
          );
        },
      );
      addTearDown(() async {
        await scheduler.close();
        await service.close();
        await source.close(force: true);
        await directory.delete(recursive: true);
      });
      final saved = Completer<DvrSchedule?>();
      final recording = Completer<DvrSchedule>();
      final finished = Completer<DvrSchedule>();
      scheduler.addListener(() {
        final job = scheduler.schedules.singleOrNull;
        if (job == null) return;
        if (job.status == DvrScheduleStatus.recording &&
            !recording.isCompleted) {
          recording.complete(job);
        }
        if (!job.isPending && !job.isActive && !finished.isCompleted) {
          finished.complete(job);
        }
      });
      final playerCreated = Completer<Player>();
      PlaybackBackend.register(
        initialize: MediaKit.ensureInitialized,
        createPlayer: (configuration) {
          final player = Player(configuration: configuration);
          playerCreated.complete(player);
          return player;
        },
        ownsPlayer: (_) => false,
        buildVideo: (_, _, _) => const SizedBox.shrink(),
      );
      final start = DateTime.now().add(const Duration(seconds: 7));
      final end = start.add(const Duration(seconds: 8));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () async => saved.complete(
                      await showRecordingScheduleDialog(
                        context,
                        sourceId: 'local-hls',
                        channel: const Channel(id: 'ocean', name: 'Ocean TV'),
                        programme: Programme(
                          channelId: 'ocean',
                          start: start,
                          stop: end,
                          title: 'Ocean test recording',
                        ),
                        scheduler: scheduler,
                      ),
                    ),
                    child: const Text('Open scheduling'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => RecordingsScreen(
                          service: service,
                          scheduler: scheduler,
                        ),
                      ),
                    ),
                    child: const Text('Open library'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open scheduling'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Schedule'));
      await tester.pump();
      final pending = await saved.future.timeout(const Duration(seconds: 5));
      expect(pending?.status, DvrScheduleStatus.scheduled);
      expect(requestedAt.isCompleted, isFalse);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open library'));
      await tester.pumpAndSettle();
      expect(find.text('Scheduled recordings').hitTestable(), findsOneWidget);
      expect(find.text('Ocean test recording').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Cancel schedule').hitTestable(), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      final running = await recording.future.timeout(
        const Duration(seconds: 15),
      );
      final startedAt = await requestedAt.future;
      expect(
        startedAt.difference(start).inMilliseconds,
        inInclusiveRange(0, 3000),
      );
      final done = await finished.future.timeout(const Duration(seconds: 15));
      expect(done.status, DvrScheduleStatus.completed, reason: done.error);
      expect(DateTime.now().isBefore(end), isFalse);
      expect(done.recordingId, running.recordingId);

      await source.close(force: true);
      await scheduler.close();
      await service.close();
      service = DvrService(directory: directory);
      scheduler = DvrScheduler(service: service, directory: directory);
      await scheduler.ensureInitialized();
      expect(scheduler.schedules.single.status, DvrScheduleStatus.completed);
      expect(service.recordings.single.status, DvrRecordingStatus.completed);
      expect(service.recordings.single.hasMedia, isTrue);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open library'));
      await tester.pumpAndSettle();
      expect(find.text('Saved recordings').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Play recording'));
      await tester.pump();
      final player = await playerCreated.future.timeout(
        const Duration(seconds: 10),
      );
      await player.stream.position
          .firstWhere(
            (position) => position >= const Duration(milliseconds: 500),
          )
          .timeout(const Duration(seconds: 10));
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(player.state.width, greaterThan(0));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    skip: !Platform.isWindows || fixturePath.isEmpty,
  );
}
