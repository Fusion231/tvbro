import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/local_profile_store.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/screens/channel_list_screen.dart';
import 'package:iptvs/screens/home_shell.dart';
import 'package:iptvs/screens/live_tab_view.dart';
import 'package:iptvs/sources/source_config.dart';
import 'package:iptvs/widgets/local_setup_panel.dart';
import 'package:iptvs/widgets/tv_text_field.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late AppDatabase db;
  late SourceStore sourceStore;
  const profileStore = LocalProfileStore();

  setUp(() async {
    debugDisableNetworkChannelLogos = true;
    FlutterSecureStorage.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('iptvs_home_profile_setup');
    db = await AppDatabase.openAt('${tempDir.path}/iptv.db');
    sourceStore = SourceStore();
  });

  tearDown(() async {
    debugDisableNetworkChannelLogos = false;
    await db.epgIngest.cancelAndWait();
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<(LocalProfile, LocalProfile)> seedCanceledSetup() async {
    const existingSource = SourceConfig(
      id: 'existing-source',
      kind: SourceKind.demo,
      label: 'Existing Demo',
      fields: {},
    );
    final existing = await profileStore.createProfile(
      'Existing',
      0,
      snapshot: ProfileSnapshot(
        sourcesJson: [existingSource.toJson()],
        activeSourceId: existingSource.id,
      ),
    );
    await profileStore.setActive(existing.id);
    await sourceStore.setAll([existingSource]);

    // This is the persisted state left by backing out of a new profile's
    // source/Demo choice: that profile is active, its own snapshot is still
    // empty, and the previous profile's live source list has been cleared.
    final pending = await profileStore.createProfile(
      'Kids',
      1,
      snapshot: const ProfileSnapshot(),
    );
    await sourceStore.setAll(const []);
    await profileStore.setActive(pending.id);
    return (existing, pending);
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int maxFrames = 100,
  }) async {
    for (var i = 0; i < maxFrames; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(finder, findsOneWidget);
  }

  Future<void> showHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(home: HomeShell(db: db, store: sourceStore)),
    );
    await pumpUntil(tester, find.text('Set up Kids'));
  }

  final welcomeSizes = ValueVariant<Size>({
    const Size(640, 360),
    const Size(960, 540),
  });
  testWidgets('TV welcome shows demo before autostart permission', (
    tester,
  ) async {
    const device = MethodChannel('iptvs/device');
    debugIsTelevision = true;
    final size = welcomeSizes.currentValue!;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(device, (call) async {
      if (call.method != 'getBootAutostart') throw MissingPluginException();
      return {'enabled': true, 'permissionRequired': true};
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(device, null);
      debugIsTelevision = false;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: HomeShell(db: db, store: sourceStore),
      ),
    );
    await pumpUntil(tester, find.text('Allow autostart'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Settings').hitTestable(), findsOneWidget);
    expect(find.text('Welcome to tvbro').hitTestable(), findsOneWidget);
    expect(find.text('Add a source').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.text('Use demo streams').hitTestable(), findsOneWidget);
    expect(
      find.widgetWithText(OutlinedButton, 'Use demo streams'),
      findsOneWidget,
    );

    final permission = find.text('Allow autostart');
    for (
      var press = 0;
      press < 8 && !Focus.of(tester.element(permission)).hasFocus;
      press++
    ) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(Focus.of(tester.element(permission)).hasFocus, isTrue);
    expect(permission.hitTestable(), findsOneWidget);
    expect(tester.getBottomRight(permission).dy, lessThan(size.height));

    final gear = find.descendant(
      of: find.byTooltip('Settings'),
      matching: find.byIcon(Icons.settings_outlined),
    );
    for (
      var press = 0;
      press < 10 && !Focus.of(tester.element(gear)).hasFocus;
      press++
    ) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
    }
    expect(Focus.of(tester.element(gear)).hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('app-settings-panel')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await pumpUntil(tester, gear.hitTestable());
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(gear)).hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  }, variant: welcomeSizes);

  testWidgets(
    'Android canceled setup resumes with QR and keeps Demo in that profile',
    (tester) async {
      final (existing, pending) = await seedCanceledSetup();
      await showHome(tester);

      expect(find.text('Add an IPTV source'), findsOneWidget);
      expect(find.text('Try Demo streams'), findsOneWidget);

      // Canceling the first-source editor must leave the profile incomplete so
      // Home can offer the choice again.
      await tester.tap(find.text('Add an IPTV source'));
      await tester.pumpAndSettle();
      expect(find.byType(LocalSetupPanel).hitTestable(), findsOneWidget);
      expect(find.text('QR code').hitTestable(), findsOneWidget);
      expect(find.byType(TvTextField), findsNothing);
      await tester.pageBack();
      await pumpUntil(tester, find.text('Set up Kids'));
      // The prompt becomes visible underneath the editor during its reverse
      // transition. Wait for the route to finish and the choice to receive hit
      // tests before activating it.
      await tester.pump();
      final demoChoice = find.text('Try Demo streams');
      await pumpUntil(tester, demoChoice.hitTestable());

      await tester.tap(demoChoice.hitTestable());
      await pumpUntil(tester, find.byType(ChannelListScreen));
      await tester.ensureVisible(find.byKey(const ValueKey('home-live')));
      await pumpUntil(
        tester,
        find.byKey(const ValueKey('home-live')).hitTestable(),
      );
      await tester.tap(find.byKey(const ValueKey('home-live')).hitTestable());
      await pumpUntil(tester, find.text('Big Buck Bunny (H.264)'));

      final profiles = await profileStore.loadAll();
      final updatedPending = profiles.singleWhere((p) => p.id == pending.id);
      final unchangedExisting = profiles.singleWhere(
        (p) => p.id == existing.id,
      );
      expect(updatedPending.snapshot.sourcesJson, hasLength(1));
      expect(updatedPending.snapshot.sourcesJson.single['id'], 'demo');
      expect(updatedPending.snapshot.activeSourceId, 'demo');
      expect(
        unchangedExisting.snapshot.sourcesJson.single['id'],
        'existing-source',
      );
      expect((await sourceStore.list()).map((source) => source.id), ['demo']);
      expect(await sourceStore.activeId(), 'demo');

      await tester.pumpWidget(const SizedBox());
      var epgStopped = false;
      final stopEpg = db.epgIngest.cancelAndWait().whenComplete(
        () => epgStopped = true,
      );
      for (var frame = 0; !epgStopped && frame < 100; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(epgStopped, isTrue);
      await stopEpg;
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Windows resumed local setup offers QR and saves its first M3U',
    (tester) async {
      final (existing, pending) = await seedCanceledSetup();
      final server = await tester.runAsync(() async {
        final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        server.listen((request) async {
          request.response
            ..headers.contentType = ContentType.text
            ..write(
              '#EXTM3U\n'
              '#EXTINF:-1 tvg-id="fixture",Fixture channel\n'
              'http://stream.invalid/fixture.ts\n',
            );
          await request.response.close();
        });
        return server;
      });
      if (server == null) throw StateError('Could not start M3U fixture');
      var serverClosed = false;
      Future<void> closeServer() async {
        if (serverClosed) return;
        serverClosed = true;
        await tester.runAsync(() => server.close(force: true));
      }
      addTearDown(closeServer);

      await showHome(tester);
      await tester.tap(find.text('Add an IPTV source'));
      await tester.pumpAndSettle();
      expect(find.text('QR code'), findsOneWidget);

      await tester.tap(find.text('Add manually'));
      await tester.pump();

      await HttpOverrides.runWithHttpOverrides(() async {
        final playlistUrl = 'http://127.0.0.1:${server.port}/list.m3u';
        final playlistField = find.byWidgetPredicate(
          (widget) => widget is TvTextField && widget.label == 'Playlist address',
        );
        tester.widget<TvTextField>(playlistField).controller.text =
            playlistUrl;
        await tester.pump();
        await tester.tap(find.text('Add playlist'));

        await pumpUntil(tester, find.byKey(const ValueKey('home-live')));
        await tester.ensureVisible(find.byKey(const ValueKey('home-live')));
        await pumpUntil(
          tester,
          find.byKey(const ValueKey('home-live')).hitTestable(),
        );
        await tester.tap(find.byKey(const ValueKey('home-live')).hitTestable());
        await pumpUntil(tester, find.text('Fixture channel'));

        final savedSources = await sourceStore.list();
        expect(savedSources, hasLength(1));
        final saved = savedSources.single;
        expect(saved.kind, SourceKind.m3u);
        expect(saved.fields['playlistUrl'], playlistUrl);
        expect(await sourceStore.activeId(), saved.id);

        final profiles = await profileStore.loadAll();
        final updatedPending = profiles.singleWhere((p) => p.id == pending.id);
        final unchangedExisting = profiles.singleWhere(
          (p) => p.id == existing.id,
        );
        expect(updatedPending.snapshot.sourcesJson, hasLength(1));
        expect(updatedPending.snapshot.sourcesJson.single['id'], saved.id);
        expect(
          updatedPending.snapshot.sourcesJson.single['fields']['playlistUrl'],
          playlistUrl,
        );
        expect(
          unchangedExisting.snapshot.sourcesJson.single['id'],
          'existing-source',
        );

        await tester.pumpWidget(const SizedBox());
        var epgStopped = false;
        final stopEpg = db.epgIngest.cancelAndWait().whenComplete(
          () => epgStopped = true,
        );
        for (var frame = 0; !epgStopped && frame < 100; frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(epgStopped, isTrue);
        await stopEpg;
        await closeServer();
      }, _RealHttpOverrides());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}

/// Uses real HTTP for the local M3U fixture instead of Flutter test's default
/// client, which deliberately returns status 400 for every request.
class _RealHttpOverrides extends HttpOverrides {}
