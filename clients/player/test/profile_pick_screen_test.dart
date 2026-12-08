// Pure-logic + widget regression tests for the boot-time profile picker.
//
// The widget tests here pin the profile-deletion contract, which had zero
// coverage and a live P1 corruption bug: deleting the *active* profile left the
// deleted profile's device state live in the store while some other profile got
// silently promoted to "active", so the next switch parked the wrong state into
// the promoted profile's snapshot slot. The fix drops to a neutral empty
// baseline and marks *no* profile active on delete-of-active, so the parking
// write (`_snapshotCurrent`) stays a no-op until the user explicitly picks a
// profile. The invariant asserted: no profile's stored snapshot is ever
// overwritten with state that isn't its own.
//
// Harness notes:
//  * flutter_secure_storage runs on its in-memory mock, so LocalProfileStore /
//    SourceStore back onto the same keychain the widget uses.
//  * Local-profile cases inject an unpaired CloudSync even in cloud-enabled
//    builds, so they never depend on the global SDK or issue account requests.
//    `onDone` replaces HomeShell navigation so nothing off-screen is built.
//  * We never pumpAndSettle: a successful switch leaves the busy spinner
//    animating forever. `_pumpFor` pumps a bounded number of frames instead,
//    which also flushes the secure-storage channel futures.

import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/cloud_sync.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/local_profile_store.dart';
import 'package:iptvs/data/profile_pin.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/screens/cloud_sync_screen.dart';
import 'package:iptvs/screens/home_shell.dart';
import 'package:iptvs/screens/profile_pick_screen.dart';
import 'package:iptvs/screens/sources_screen.dart';
import 'package:iptvs/sources/source_config.dart';
import 'package:iptvs/widgets/local_setup_panel.dart';
import 'package:iptvs/widgets/tv_text_field.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('profile hint follows the platform navigation mode', () {
    expect(
      profileSelectionHint(NavigationMode.directional),
      'Use D-pad to choose a profile',
    );
    expect(
      profileSelectionHint(NavigationMode.traditional),
      'Choose a profile to continue',
    );
  });

  group('profile deletion', () {
    late Directory tempDir;
    late AppDatabase db;

    setUpAll(() async {
      FlutterSecureStorage.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('iptvs_picker_test');
      db = await AppDatabase.openAt('${tempDir.path}/iptv.db');
    });

    tearDownAll(() async {
      await db.close();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    // Fresh keychain per test so profiles/sources never bleed across cases.
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    const localStore = LocalProfileStore();

    SourceConfig cfg(String id) => SourceConfig(
      id: id,
      kind: SourceKind.demo,
      label: id,
      fields: const {},
    );

    ProfileSnapshot snap(String srcId) => ProfileSnapshot(
      sourcesJson: [cfg(srcId).toJson()],
      activeSourceId: srcId,
    );

    Future<void> pumpFor(WidgetTester tester, {int frames = 40}) async {
      await tester.runAsync(() async => debugPinWorkerZone = Zone.current);
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.runAsync(debugWaitForPinWork);
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Future<bool> pumpPicker(
      WidgetTester tester, {
      required SourceStore store,
      bool bootMode = false,
      CloudSync? sync,
    }) async {
      var done = false;
      await tester.pumpWidget(
        MaterialApp(
          home: ProfilePickScreen(
            db: db,
            store: store,
            bootMode: bootMode,
            sync: sync ?? _UnpairedCloudSync(),
            onDone: () => done = true,
          ),
        ),
      );
      await pumpFor(tester);
      // Returned via a getter closure so callers can read it after the flow.
      _doneFlags[tester] = () => done;
      return done;
    }

    testWidgets('boot opens the last selected profile with several profiles', (
      tester,
    ) async {
      final store = SourceStore();
      await localStore.createProfile('First', 0, snapshot: snap('first'));
      final last = await localStore.createProfile(
        'Last',
        1,
        snapshot: snap('last'),
      );
      await localStore.setActive(last.id);
      await store.setAll([cfg('last')]);
      await store.setActive('last');

      expect(await pumpPicker(tester, store: store, bootMode: true), isTrue);
      expect(await localStore.activeId(), last.id);
      expect(await store.activeId(), 'last');
    });

    testWidgets('picker shows the focused profile in touch highlight mode', (
      tester,
    ) async {
      final focusManager = FocusManager.instance;
      final previous = focusManager.highlightStrategy;
      focusManager.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
      addTearDown(() => focusManager.highlightStrategy = previous);
      await localStore.createProfile('First', 0);
      await localStore.createProfile('Second', 1);
      await pumpPicker(tester, store: SourceStore());

      Color ring(String name) {
        final tile = find
            .ancestor(
              of: find.text(name),
              matching: find.byType(FocusableActionDetector),
            )
            .first;
        final avatar = find
            .descendant(of: tile, matching: find.byType(AnimatedContainer))
            .first;
        final decoration =
            tester.widget<AnimatedContainer>(avatar).decoration!
                as BoxDecoration;
        return (decoration.border! as Border).top.color;
      }

      expect(ring('First'), Colors.white);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(ring('Second'), Colors.white);
      expect(ring('First'), isNot(Colors.white));
    });

    testWidgets('cloud download opens onboarding and finishes directly', (
      tester,
    ) async {
      final sync = _UnpairedCloudSync();
      var done = false;
      await tester.pumpWidget(
        MaterialApp(
          home: ProfilePickScreen(
            db: db,
            store: SourceStore(),
            sync: sync,
            onDone: () => done = true,
          ),
        ),
      );
      await pumpFor(tester);
      final download = find.widgetWithText(FilledButton, 'Download from cloud');
      expect(download, findsOneWidget);
      await tester.tap(download);
      await pumpFor(tester);

      final screen = tester.widget<CloudSyncScreen>(
        find.byType(CloudSyncScreen),
      );
      expect(screen.onboarding, isTrue);
      expect(screen.sync, same(sync));
      Navigator.of(tester.element(find.byType(CloudSyncScreen))).pop(true);
      await pumpFor(tester);
      expect(done, isTrue);
      expect(find.text('Choose how to get started'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('first-run TV can start cloud setup directly with the remote', (
      tester,
    ) async {
      debugIsTelevision = true;
      addTearDown(() => debugIsTelevision = false);
      tester.view.physicalSize = const Size(640, 360);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sync = _UnpairedCloudSync();
      await pumpPicker(
        tester,
        store: SourceStore(),
        bootMode: true,
        sync: sync,
      );

      final local = find.text('On this TV');
      final cloud = find.text('From a cloud account');
      expect(
        tester.getTopLeft(cloud).dx,
        greaterThan(tester.getTopLeft(local).dx),
      );
      expect(Focus.of(tester.element(local)).hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpFor(tester);

      expect(
        tester.widget<CloudSyncScreen>(find.byType(CloudSyncScreen)).onboarding,
        isTrue,
      );
      expect(await localStore.loadAll(), isEmpty);
      expect(find.text('ABCD2345'), findsOneWidget);

      final pairingLookup = Completer<bool>();
      sync.pendingPairing = pairingLookup.future;
      await tester.pageBack();
      await pumpFor(tester);
      expect(cloud.hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpFor(tester);
      final localSetupOpened = tester.any(find.byType(EditSourceScreen));
      pairingLookup.complete(false);
      await pumpFor(tester);
      expect(localSetupOpened, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpFor(tester);
      expect(find.text('STALKER').hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpFor(tester);
      expect(find.text('XTREAM'), findsOneWidget);
      expect(
        tester
            .widgetList<TvTextField>(find.byType(TvTextField))
            .map((field) => field.label),
        ['Host', 'Username', 'Password'],
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'first-run local setup creates a default profile only after source save',
      (tester) async {
        tester.view.physicalSize = const Size(390, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = SourceStore();
        await pumpPicker(tester, store: store, bootMode: true);
        final local = find.text('On this device');
        expect(
          tester.getTopLeft(find.text('From a cloud account')).dy,
          greaterThan(tester.getTopLeft(local).dy),
        );
        await tester.tap(local);
        await pumpFor(tester);
        expect(find.byType(EditSourceScreen), findsOneWidget);
        expect(find.text('New profile'), findsNothing);
        expect(find.text('Label (optional)'), findsNothing);
        expect(find.text('QR code'), findsOneWidget);
        expect(find.text('Options'), findsNothing);
        await tester.tap(find.text('Add manually'));
        await pumpFor(tester);
        expect(find.text('Options'), findsOneWidget);
        expect(find.text('EPG / XMLTV URL (optional)'), findsNothing);
        expect(find.text('User-Agent (optional)'), findsNothing);
        await tester.tap(find.text('Options'));
        await pumpFor(tester);
        expect(find.text('EPG / XMLTV URL (optional)'), findsOneWidget);
        expect(find.text('User-Agent (optional)'), findsOneWidget);

        await tester.pageBack();
        await pumpFor(tester);
        expect(local, findsOneWidget);
        expect(await localStore.loadAll(), isEmpty);
        expect(await store.list(), isEmpty);

        await tester.tap(local);
        await pumpFor(tester);
        await tester.tap(find.text('Add manually'));
        await pumpFor(tester);
        await tester.tap(find.text('Add playlist'));
        await pumpFor(tester);
        expect(find.text('Playlist URL is required'), findsOneWidget);
        expect(await localStore.loadAll(), isEmpty);

        final playlistField = find.byWidgetPredicate(
          (widget) => widget is TvTextField && widget.label == 'Playlist address',
        );
        final server = (await tester.runAsync(() async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((request) async {
            request.response.write('#EXTM3U\n#EXTINF:-1,Fixture TV\n'
              'http://127.0.0.1:${server.port}/test.ts\n');
            await request.response.close();
          });
          return server;
        }))!;
        addTearDown(() => tester.runAsync(() => server.close(force: true)));
        final url = 'http://127.0.0.1:${server.port}/list.m3u';
        await HttpOverrides.runWithHttpOverrides(() async {
          tester.widget<TvTextField>(playlistField).controller.text = url;
          await tester.pump();
          await tester.tap(find.text('Add playlist'));
          for (var frame = 0; frame < 300 && !_doneFlags[tester]!(); frame++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
            await tester.pump(const Duration(milliseconds: 16));
          }
        }, _RealHttpOverrides());

        expect(_doneFlags[tester]!(), isTrue);
        final profile = (await localStore.loadAll()).single;
        final source = (await store.list()).single;
        expect(profile.name, 'Default profile');
        expect(source.kind, SourceKind.m3u);
        expect(source.fields, {'playlistUrl': url});
        expect(profile.snapshot.sourcesJson, [source.toJson()]);
        expect(profile.snapshot.activeSourceId, source.id);
        expect(await localStore.activeId(), profile.id);
        expect(await store.activeId(), source.id);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('first-run Demo opens without asking for a profile name', (
      tester,
    ) async {
      final store = SourceStore();
      await pumpPicker(tester, store: store, bootMode: true);
      await tester.tap(find.text('Try Demo streams'));
      await pumpFor(tester);

      expect(find.text('New profile'), findsNothing);
      expect(_doneFlags[tester]!(), isTrue);
      final profile = (await localStore.loadAll()).single;
      expect(profile.snapshot.activeSourceId, 'demo');
      expect(await localStore.activeId(), profile.id);
      expect(await store.activeId(), 'demo');
      await tester.pumpWidget(const SizedBox());
    });

    for (final size in const [Size(320, 568), Size(640, 360)]) {
      testWidgets('cloud entry fits or scrolls at $size', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: ProfilePickScreen(
              db: db,
              store: SourceStore(),
              sync: _UnpairedCloudSync(),
              onDone: () {},
            ),
          ),
        );
        await pumpFor(tester);
        final download = find.text('Download from cloud');
        await tester.ensureVisible(download);
        expect(download.hitTestable(), findsOneWidget);
        expect(find.text('Add profile'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets(
      'deleting a non-active profile leaves the active one untouched',
      (tester) async {
        final store = SourceStore();
        await localStore.createProfile('Bravo', 0, snapshot: snap('src-b'));
        final a = await localStore.createProfile(
          'Alice',
          1,
          snapshot: snap('src-a'),
        );
        await localStore.setActive(a.id);
        await store.setAll([cfg('src-a')]);
        await store.setActive('src-a');

        await pumpPicker(tester, store: store);

        // Delete Bravo (not the active profile).
        await tester.tap(find.text('Manage profiles'));
        await pumpFor(tester);
        await tester.tap(find.text('Bravo'));
        await pumpFor(tester);
        // Manage mode opens a menu now (PIN actions live there too), so delete
        // is two steps: the menu entry, then the confirmation.
        await tester.tap(find.text('Delete profile'));
        await pumpFor(tester);
        await tester.tap(find.text('Delete'));
        await pumpFor(tester);

        // Active profile + its live state are completely untouched.
        expect(await localStore.activeId(), a.id);
        final live = await store.list();
        expect(live.map((c) => c.id), ['src-a']);
        final remaining = await localStore.loadAll();
        expect(remaining.map((p) => p.id), [a.id]);
        final storedA = remaining.single;
        expect(storedA.snapshot.sourcesJson.single['id'], 'src-a');

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'deleting the last (active) profile drops to an empty baseline, no active',
      (tester) async {
        final store = SourceStore();
        final a = await localStore.createProfile(
          'Alice',
          0,
          snapshot: snap('src-a'),
        );
        await localStore.setActive(a.id);
        await store.setAll([cfg('src-a')]);
        await store.setActive('src-a');

        await pumpPicker(tester, store: store);

        await tester.tap(find.text('Manage profiles'));
        await pumpFor(tester);
        await tester.tap(find.text('Alice'));
        await pumpFor(tester);
        await tester.tap(find.text('Delete profile'));
        await pumpFor(tester);
        await tester.tap(find.text('Delete'));
        await pumpFor(tester);

        // No profiles, no active marker, and the live store is reset to empty
        // so a Skip into HomeShell can't show the deleted profile's sources.
        expect(await localStore.loadAll(), isEmpty);
        expect(await localStore.activeId(), isNull);
        expect(await store.list(), isEmpty);
        expect(await store.activeId(), isNull);
        // The manage-mode toggle is gone (nothing to manage); the add circle
        // remains so the user can create a new profile.
        expect(find.text('Add profile'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'deleting the active profile does not corrupt another profile on the next switch',
      (tester) async {
        // Three local profiles, in creation (list) order Charlie, Bravo, Alice.
        // Alice is active and loaded into the live store.
        final store = SourceStore();
        final c = await localStore.createProfile(
          'Charlie',
          0,
          snapshot: snap('src-c'),
        );
        final b = await localStore.createProfile(
          'Bravo',
          1,
          snapshot: snap('src-b'),
        );
        final a = await localStore.createProfile(
          'Alice',
          2,
          snapshot: snap('src-a'),
        );
        await localStore.setActive(a.id);
        await store.setAll([cfg('src-a')]);
        await store.setActive('src-a');

        await pumpPicker(tester, store: store);

        // Delete the active profile (Alice).
        await tester.tap(find.text('Manage profiles'));
        await pumpFor(tester);
        await tester.tap(find.text('Alice'));
        await pumpFor(tester);
        await tester.tap(find.text('Delete profile'));
        await pumpFor(tester);
        await tester.tap(find.text('Delete'));
        await pumpFor(tester);

        // Now switch to Bravo — NOT the profile that would have been auto-promoted
        // (Charlie, the new first entry). Before the fix, Charlie was silently
        // marked active while the store still held Alice's leftovers, so this
        // switch parked Alice's state into Charlie's snapshot slot.
        await tester.tap(find.text('Done')); // leave manage mode
        await pumpFor(tester);
        await tester.tap(find.text('Bravo'));
        await pumpFor(tester);
        await tester.tap(find.text('Switch profile'));
        await pumpFor(tester);

        expect(_doneFlags[tester]!(), isTrue, reason: 'switch should complete');

        // Charlie's stored snapshot is untouched — never overwritten with
        // Alice's leftovers or the empty baseline.
        final profiles = await localStore.loadAll();
        final storedC = profiles.firstWhere((p) => p.id == c.id);
        expect(storedC.snapshot.sourcesJson.single['id'], 'src-c');

        // Bravo really was restored into the live store.
        final live = await store.list();
        expect(live.map((s) => s.id), ['src-b']);
        expect(await store.activeId(), 'src-b');
        // Bravo is now the persisted active profile.
        expect(await localStore.activeId(), b.id);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'profile switch preview describes source IDs and active setup changes',
      (tester) async {
        const sourceId = 'shared-source';
        const currentSource = SourceConfig(
          id: sourceId,
          kind: SourceKind.demo,
          label: 'Current setup',
          fields: {'setup': 'current'},
        );
        const targetSource = SourceConfig(
          id: sourceId,
          kind: SourceKind.demo,
          label: 'Selected setup',
          fields: {'setup': 'selected'},
        );
        final current = await localStore.createProfile(
          'Current',
          0,
          snapshot: ProfileSnapshot(
            sourcesJson: [currentSource.toJson()],
            activeSourceId: sourceId,
          ),
        );
        await localStore.createProfile(
          'Target',
          1,
          snapshot: ProfileSnapshot(
            sourcesJson: [targetSource.toJson()],
            activeSourceId: sourceId,
          ),
        );
        await localStore.setActive(current.id);
        final store = SourceStore();
        await store.setAll([currentSource]);
        await store.setActive(sourceId);

        await pumpPicker(tester, store: store);
        await tester.tap(find.text('Target'));
        await pumpFor(tester);
        final preview =
            tester.widget<AlertDialog>(find.byType(AlertDialog)).content
                as Text;
        expect(
          preview.data,
          contains(
            'Sources: 0 only in the selected profile, 0 only in the current profile, 1 in both.',
          ),
        );
        expect(
          preview.data,
          contains(
            'Switching activates the selected setup. Your current profile stays saved on this device.',
          ),
        );

        await tester.tap(find.text('Cancel'));
        await pumpFor(tester);
        expect(await localStore.activeId(), current.id);
        expect((await store.list()).single.fields, currentSource.fields);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('deleting the active profile adopts the sole survivor', (
      tester,
    ) async {
      // The reported dead end: with one profile left, `auto` never opens the
      // picker again, so the survivor — the only thing that can restore a
      // snapshot — was never reached and the library stayed empty across
      // restarts. Deleting the active profile must hand the device to it.
      final store = SourceStore();
      final b = await localStore.createProfile(
        'Bravo',
        0,
        snapshot: snap('src-b'),
      );
      final a = await localStore.createProfile(
        'Alice',
        1,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);
      await store.setAll([cfg('src-a')]);
      await store.setActive('src-a');

      await pumpPicker(tester, store: store);
      await tester.tap(find.text('Manage profiles'));
      await pumpFor(tester);
      await tester.tap(find.text('Alice'));
      await pumpFor(tester);
      await tester.tap(find.text('Delete profile'));
      await pumpFor(tester);
      await tester.tap(find.text('Delete'));
      await pumpFor(tester);

      expect(await localStore.activeId(), b.id);
      final live = await store.list();
      expect(live.map((c) => c.id), ['src-b']);
      expect(await store.activeId(), 'src-b');
      // Bravo's own snapshot is what was restored — never Alice's leftovers.
      expect(
        (await localStore.loadAll()).single.snapshot.sourcesJson.single['id'],
        'src-b',
      );

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a locked sole survivor is not adopted, and holds the boot', (
      tester,
    ) async {
      // Adopting it would put its sources one Skip away with no PIN asked. It
      // stays ownerless instead — and the ownerless boot check keeps the
      // picker open so it can still be entered with the PIN.
      final store = SourceStore();
      final b = await localStore.createProfile(
        'Bravo',
        0,
        snapshot: snap('src-b'),
      );
      await localStore.setPin(b.id, hashProfilePin('4821'));
      final a = await localStore.createProfile(
        'Alice',
        1,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);
      await store.setAll([cfg('src-a')]);
      await store.setActive('src-a');

      await pumpPicker(tester, store: store);
      await tester.tap(find.text('Manage profiles'));
      await pumpFor(tester);
      await tester.tap(find.text('Alice'));
      await pumpFor(tester);
      await tester.tap(find.text('Delete profile'));
      await pumpFor(tester);
      await tester.tap(find.text('Delete'));
      await pumpFor(tester);

      expect(await localStore.activeId(), isNull);
      expect(await store.list(), isEmpty);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an ownerless device opens the picker at boot', (tester) async {
      // One profile and nothing active: `auto` would normally short-circuit on
      // the count alone, booting into a library no profile owns and that no
      // restart can repair. This is also the shape an install left in by the
      // *older* build carries — no mark was ever written for it, so the boot
      // check has to infer ownerless-ness from an unpaired device with no
      // active id at all.
      final store = SourceStore();
      await localStore.createProfile('Alice', 0, snapshot: snap('src-a'));
      await localStore.setActive(null);

      await pumpPicker(tester, store: store, bootMode: true);

      expect(_doneFlags[tester]!(), isFalse, reason: 'the picker must show');
      expect(find.text('Alice'), findsOneWidget);

      // And picking it hands the device over.
      await tester.tap(find.text('Alice'));
      await pumpFor(tester);
      await tester.tap(find.text('Switch profile'));
      await pumpFor(tester);

      expect(_doneFlags[tester]!(), isTrue);
      expect((await store.list()).map((c) => c.id), ['src-a']);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a stale cloud active id cannot claim the empty baseline', (
      tester,
    ) async {
      // Switching to a local profile never clears the cloud
      // `active_profile_id`, and there is no RPC that can. So after deleting
      // the active *local* profile the stale cloud pointer was left as the one
      // "active" profile — the boot short-circuited into it and a tap on it
      // took the identity shortcut, both landing in the empty baseline. The
      // ownerless mark is what stops it claiming anything.
      final store = SourceStore();
      final b = await localStore.createProfile(
        'Bravo',
        0,
        snapshot: snap('src-b'),
      );
      final a = await localStore.createProfile(
        'Alice',
        1,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);
      await store.setAll([cfg('src-a')]);
      await store.setActive('src-a');

      await pumpPicker(tester, store: store);
      await tester.tap(find.text('Manage profiles'));
      await pumpFor(tester);
      await tester.tap(find.text('Alice'));
      await pumpFor(tester);
      await tester.tap(find.text('Delete profile'));
      await pumpFor(tester);
      await tester.tap(find.text('Delete'));
      await pumpFor(tester);

      // Bravo is the sole survivor, so it is adopted — and adoption is exactly
      // what clears the mark again.
      expect(await localStore.ownerless(), isFalse);
      expect(await localStore.activeId(), b.id);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the ownerless mark survives a relaunch and clears on select', (
      tester,
    ) async {
      // Two survivors, so nothing is adopted: the device stays ownerless and
      // the mark has to still be there on the next launch, or the boot check
      // has nothing to read.
      final store = SourceStore();
      await localStore.createProfile('Charlie', 0, snapshot: snap('src-c'));
      final b = await localStore.createProfile(
        'Bravo',
        1,
        snapshot: snap('src-b'),
      );
      final a = await localStore.createProfile(
        'Alice',
        2,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);
      await store.setAll([cfg('src-a')]);
      await store.setActive('src-a');

      await pumpPicker(tester, store: store);
      await tester.tap(find.text('Manage profiles'));
      await pumpFor(tester);
      await tester.tap(find.text('Alice'));
      await pumpFor(tester);
      await tester.tap(find.text('Delete profile'));
      await pumpFor(tester);
      await tester.tap(find.text('Delete'));
      await pumpFor(tester);
      await tester.pumpWidget(const SizedBox());

      expect(await localStore.ownerless(), isTrue);

      // Relaunch: `auto` with two profiles would open the picker anyway, so
      // assert the mark's own effect — nothing is drawn as active, and picking
      // a profile clears it.
      await pumpPicker(tester, store: store, bootMode: true);
      expect(_doneFlags[tester]!(), isFalse);

      await tester.tap(find.text('Bravo'));
      await pumpFor(tester);
      await tester.tap(find.text('Switch profile'));
      await pumpFor(tester);

      expect(_doneFlags[tester]!(), isTrue);
      expect(await localStore.ownerless(), isFalse);
      expect(await localStore.activeId(), b.id);
      expect((await store.list()).map((c) => c.id), ['src-b']);

      await tester.pumpWidget(const SizedBox());
    });

    // -- PIN gate --------------------------------------------------------

    /// Tap [pin] on the dialog's keypad. `flutter_test` reports Android, so the
    /// pad is the surface under test — the desktop key-entry path is covered in
    /// `pin_entry_test.dart`.
    Future<void> typePin(WidgetTester tester, String pin) async {
      for (var i = 0; i < pin.length; i++) {
        // The digit's own `Text`, which is the pad button's only label — the
        // enclosing `SizedBox` finder matches the dialog's content box too.
        await tester.tap(find.text(pin[i]));
        await pumpFor(tester, frames: 4);
      }
      await pumpFor(tester);
    }

    testWidgets('a locked profile is not entered without its PIN', (
      tester,
    ) async {
      final store = SourceStore();
      final b = await localStore.createProfile(
        'Bravo',
        0,
        snapshot: snap('src-b'),
      );
      await localStore.setPin(b.id, hashProfilePin('4821'));
      final a = await localStore.createProfile(
        'Alice',
        1,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);
      await store.setAll([cfg('src-a')]);
      await store.setActive('src-a');

      await pumpPicker(tester, store: store);
      await tester.tap(find.text('Bravo'));
      await pumpFor(tester);

      // The PIN is asked *before* anything about the switch is decided — the
      // snapshot-restore confirmation must not even have been offered yet.
      expect(find.text('Switch profile'), findsNothing);

      await typePin(tester, '1111');
      expect(find.text('Wrong PIN. Try again.'), findsOneWidget);
      expect(await localStore.activeId(), a.id, reason: 'still Alice');

      await typePin(tester, '4821');
      await tester.tap(find.text('Switch profile'));
      await pumpFor(tester);

      expect(_doneFlags[tester]!(), isTrue);
      expect(await localStore.activeId(), b.id);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('cancelling the PIN leaves the active profile alone', (
      tester,
    ) async {
      final store = SourceStore();
      final b = await localStore.createProfile(
        'Bravo',
        0,
        snapshot: snap('src-b'),
      );
      await localStore.setPin(b.id, hashProfilePin('4821'));
      final a = await localStore.createProfile(
        'Alice',
        1,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);

      await pumpPicker(tester, store: store);
      await tester.tap(find.text('Bravo'));
      await pumpFor(tester);
      await tester.tap(find.text('Cancel'));
      await pumpFor(tester);

      expect(_doneFlags[tester]!(), isFalse);
      expect(await localStore.activeId(), a.id);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('default startup asks for the active PIN immediately', (
      tester,
    ) async {
      final store = SourceStore();
      await localStore.createProfile('Other profile', 1);
      final a = await localStore.createProfile(
        'Alice',
        0,
        snapshot: snap('src-a'),
      );
      await localStore.setPin(a.id, hashProfilePin('4821'));
      await localStore.setActive(a.id);

      await store.setAll([cfg('src-a')]);
      await store.setActive('src-a');
      await pumpPicker(tester, store: store, bootMode: true);

      expect(_doneFlags[tester]!(), isFalse);
      expect(find.text('Skip'), findsNothing);
      expect(find.text('Cancel'), findsOneWidget);

      await typePin(tester, '1111');
      expect(find.text('Wrong PIN. Try again.'), findsOneWidget);
      expect(_doneFlags[tester]!(), isFalse);
      await typePin(tester, '4821');

      expect(_doneFlags[tester]!(), isTrue);
      expect(await localStore.activeId(), a.id);
      expect(await store.activeId(), 'src-a');

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a declined switch at a locked boot does not reopen Skip', (
      tester,
    ) async {
      // Verifying a PIN is not entering a profile. Unlock *Bravo*, then decline
      // the restore confirmation: the screen is back where it started, with
      // Alice's sources still the ones loaded — so Skip must still be gone, or
      // it would walk straight into the profile the boot was being held for.
      await localStore.setPickerStartup(ProfilePickerStartup.off);
      final store = SourceStore();
      final b = await localStore.createProfile(
        'Bravo',
        0,
        snapshot: snap('src-b'),
      );
      await localStore.setPin(b.id, hashProfilePin('1234'));
      final a = await localStore.createProfile(
        'Alice',
        1,
        snapshot: snap('src-a'),
      );
      await localStore.setPin(a.id, hashProfilePin('4821'));
      await localStore.setActive(a.id);
      await store.setAll([cfg('src-a')]);
      await store.setActive('src-a');

      await pumpPicker(tester, store: store, bootMode: true);
      await tester.tap(find.text('Cancel'));
      await pumpFor(tester);
      expect(find.text('Cancel'), findsNothing);
      expect(find.text('Skip'), findsNothing);

      await tester.tap(find.text('Bravo'));
      await pumpFor(tester);
      await typePin(tester, '1234');

      // The restore confirmation: decline it.
      expect(find.text('Switch profile'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await pumpFor(tester);

      expect(_doneFlags[tester]!(), isFalse);
      expect(find.text('Skip'), findsNothing, reason: 'the gate still holds');
      expect(await localStore.activeId(), a.id);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an open profile still boots straight through', (tester) async {
      await localStore.setPickerStartup(ProfilePickerStartup.off);
      final store = SourceStore();
      final a = await localStore.createProfile(
        'Alice',
        0,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);

      await pumpPicker(tester, store: store, bootMode: true);
      expect(_doneFlags[tester]!(), isTrue);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('manage mode sets and clears a local profile PIN', (
      tester,
    ) async {
      final store = SourceStore();
      final a = await localStore.createProfile(
        'Alice',
        0,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);

      await pumpPicker(tester, store: store);
      await tester.tap(find.text('Manage profiles'));
      await pumpFor(tester);
      await tester.tap(find.text('Alice'));
      await pumpFor(tester);
      await tester.tap(find.text('Set a PIN'));
      await pumpFor(tester);
      await typePin(tester, '4821');
      await typePin(tester, '4821'); // confirmation
      await pumpFor(tester);

      final stored = (await localStore.loadAll()).single;
      expect(stored.pin, isNotNull);
      expect(verifyProfilePin('4821', stored.pin!), isTrue);
      expect(
        stored.pin,
        isNot(contains('4821')),
        reason: 'the verifier is stored, never the PIN',
      );

      // Removing it asks for the current PIN first.
      await tester.tap(find.text('Alice'));
      await pumpFor(tester);
      await tester.tap(find.text('Remove PIN'));
      await pumpFor(tester);
      await typePin(tester, '4821');
      await pumpFor(tester);

      expect((await localStore.loadAll()).single.pin, isNull);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the manage menu is operable with OK alone', (tester) async {
      // The manage flow is new focus surface on a screen whose primary input is
      // a remote: the menu's first row has to take focus when it opens, or the
      // first OK press is spent giving it focus and the dialog looks dead.
      final store = SourceStore();
      final a = await localStore.createProfile(
        'Alice',
        0,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);

      await pumpPicker(tester, store: store);
      await tester.tap(find.text('Manage profiles'));
      await pumpFor(tester);
      await tester.tap(find.text('Alice'));
      await pumpFor(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpFor(tester);
      // "Delete profile" is the menu's alone — the PIN dialog that replaced it
      // is titled "Set a PIN", the same words as the row that opened it.
      expect(find.text('Delete profile'), findsNothing, reason: 'menu closed');
      expect(find.textContaining('4-digit PIN'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await pumpFor(tester);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a mismatched confirmation does not set a PIN', (tester) async {
      final store = SourceStore();
      final a = await localStore.createProfile(
        'Alice',
        0,
        snapshot: snap('src-a'),
      );
      await localStore.setActive(a.id);

      await pumpPicker(tester, store: store);
      await tester.tap(find.text('Manage profiles'));
      await pumpFor(tester);
      await tester.tap(find.text('Alice'));
      await pumpFor(tester);
      await tester.tap(find.text('Set a PIN'));
      await pumpFor(tester);
      await typePin(tester, '4821');
      await typePin(tester, '4822');
      await pumpFor(tester);

      expect(find.textContaining('did not match'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await pumpFor(tester);

      expect((await localStore.loadAll()).single.pin, isNull);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'a select failure renders friendlyCloudError, not the raw error',
      (tester) async {
        // Seed the live store via a plain store, then hand the picker a store
        // whose setAll throws a PostgrestException with credential-bearing
        // details — the shape a cloud pull/setProfile can throw. The catch must
        // route through friendlyCloudError so those details never reach the UI.
        final seed = SourceStore();
        await seed.setAll([cfg('src-a')]);
        await seed.setActive('src-a');
        await localStore.createProfile('Bravo', 0, snapshot: snap('src-b'));
        final a = await localStore.createProfile(
          'Alice',
          1,
          snapshot: snap('src-a'),
        );
        await localStore.setActive(a.id);

        final store = _ThrowOnSetAllStore();
        await pumpPicker(tester, store: store);

        await tester.tap(find.text('Bravo'));
        await pumpFor(tester);
        await tester.tap(find.text('Switch profile'));
        await pumpFor(tester);

        // The safe, prefix-stripped message shows; the raw details never do.
        expect(find.text('could not switch profile'), findsOneWidget);
        expect(find.textContaining('Failing row'), findsNothing);
        expect(find.textContaining('sekret'), findsNothing);

        await tester.pumpWidget(const SizedBox());
      },
    );

    Future<void> createProfileFromPicker(
      WidgetTester tester,
      String name,
    ) async {
      await tester.tap(find.text('Add profile'));
      await pumpFor(tester);
      expect(find.text('New profile'), findsOneWidget);
      // The name cell is autofocus and supports D-pad activation; keyboard
      // input then exercises the same controller used by touch text entry.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpFor(tester, frames: 3);
      await tester.enterText(find.byType(TextField).last, name);
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await pumpFor(tester);
    }

    testWidgets('blank profile name keeps the dialog open for correction', (
      tester,
    ) async {
      await localStore.createProfile('Existing', 0, snapshot: snap('source'));
      await pumpPicker(tester, store: SourceStore());
      await createProfileFromPicker(tester, '   ');
      expect(find.text('New profile'), findsOneWidget);
      expect(find.text('Profile name is required'), findsOneWidget);
      expect(await localStore.loadAll(), hasLength(1));
      await tester.enterText(find.byType(TextField).last, '  News  ');
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await pumpFor(tester);
      expect(find.text('How do you want to set up TVBro?'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('new profile cloud setup does not inherit sources', (
      tester,
    ) async {
      final store = SourceStore();
      final existing = await localStore.createProfile(
        'Existing',
        0,
        snapshot: snap('existing-source'),
      );
      await localStore.setActive(existing.id);
      await store.setAll([cfg('existing-source')]);
      await store.setActive('existing-source');

      await pumpPicker(tester, store: store);
      await createProfileFromPicker(tester, 'Kids');
      expect(find.text('How do you want to set up TVBro?'), findsOneWidget);
      expect(find.text('Try Demo streams'), findsNothing);

      await tester.tap(find.text('From a cloud account'));
      await pumpFor(tester);
      expect(find.byType(CloudSyncScreen), findsOneWidget);
      expect(_doneFlags[tester]!(), isFalse);

      final profiles = await localStore.loadAll();
      final kids = profiles.singleWhere((p) => p.name == 'Kids');
      final original = profiles.singleWhere((p) => p.id == existing.id);
      expect(kids.snapshot.sourcesJson, isEmpty);
      expect(original.snapshot.sourcesJson.single['id'], 'existing-source');
      expect(await store.list(), isEmpty);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Windows new local profile offers QR and saves its own M3U', (
      tester,
    ) async {
      final store = SourceStore();
      final existing = await localStore.createProfile(
        'Existing',
        0,
        snapshot: snap('existing-source'),
      );
      await localStore.setActive(existing.id);
      await store.setAll([cfg('existing-source')]);
      await store.setActive('existing-source');

      await pumpPicker(tester, store: store);
      await createProfileFromPicker(tester, 'News');
      await tester.tap(find.text('On this device'));
      await pumpFor(tester);
      expect(find.byType(EditSourceScreen), findsOneWidget);
      expect(find.text('QR code'), findsOneWidget);
      expect(find.text('Add playlist'), findsNothing);
      expect(await store.list(), isEmpty);

      await tester.tap(find.text('Add manually'));
      await pumpFor(tester);

      final playlistField = find.byWidgetPredicate(
        (widget) => widget is TvTextField && widget.label == 'Playlist address',
      );
      const url = 'https://example.invalid/list.m3u';
      tester.widget<TvTextField>(playlistField).controller.text = url;
      await tester.pump();
      await tester.tap(find.text('Add playlist'));
      await tester.pump();
      final check = find.byType(HomeShell, skipOffstage: false);
      expect(check, findsOneWidget);
      expect(tester.widget<HomeShell>(check).setupSource?.fields, {
        'playlistUrl': url,
      });
      Navigator.of(tester.element(check)).pop<({String? warning})>((
        warning: null,
      ));
      await pumpFor(tester);

      expect(_doneFlags[tester]!(), isTrue);
      final profiles = await localStore.loadAll();
      final news = profiles.singleWhere((p) => p.name == 'News');
      final original = profiles.singleWhere((p) => p.id == existing.id);
      expect(news.snapshot.sourcesJson, hasLength(1));
      expect(news.snapshot.sourcesJson.single['kind'], 'm3u');
      expect(
        news.snapshot.sourcesJson.single['fields']['playlistUrl'],
        url,
      );
      expect(original.snapshot.sourcesJson.single['id'], 'existing-source');
      expect((await store.list()).map((source) => source.id), [
        news.snapshot.sourcesJson.single['id'],
      ]);

      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('Android new local profile opens with QR and can be canceled', (
      tester,
    ) async {
      debugIsTelevision = false;
      tester.view.physicalSize = const Size(390, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = SourceStore();
      final existing = await localStore.createProfile(
        'Existing',
        0,
        snapshot: snap('existing-source'),
      );
      await localStore.setActive(existing.id);
      await store.setAll([cfg('existing-source')]);
      await store.setActive('existing-source');

      await pumpPicker(tester, store: store);
      await createProfileFromPicker(tester, 'Later');
      expect(find.text('How do you want to set up TVBro?'), findsOneWidget);
      await tester.tap(find.text('On this device'));
      await pumpFor(tester);
      expect(find.byType(EditSourceScreen), findsOneWidget);
      expect(find.byType(LocalSetupPanel).hitTestable(), findsOneWidget);
      expect(find.text('QR code').hitTestable(), findsOneWidget);
      expect(find.byType(TvTextField), findsNothing);
      await tester.pageBack();
      await pumpFor(tester);
      expect(find.text('How do you want to set up TVBro?'), findsOneWidget);

      // Back from the setup choice cancels the flow; it never records an
      // empty profile as completed.
      await tester.pageBack();
      await pumpFor(tester);

      expect(_doneFlags[tester]!(), isFalse);
      final profiles = await localStore.loadAll();
      final later = profiles.singleWhere((p) => p.name == 'Later');
      expect(later.snapshot.sourcesJson, isEmpty);
      expect(later.snapshot.activeSourceId, isNull);
      expect(
        profiles.singleWhere((p) => p.id == existing.id).snapshot.sourcesJson,
        hasLength(1),
      );
      expect((await store.list()).map((source) => source.id), isEmpty);
      expect(await store.activeId(), isNull);

      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });
}

/// Per-tester accessor for the `onDone` flag captured inside `pumpPicker`.
final Map<WidgetTester, bool Function()> _doneFlags = {};

/// A [SourceStore] whose `setAll` fails the way a cloud write does — a
/// [PostgrestException] carrying credential-bearing `details`. Everything else
/// (list/activeId/metadataConfig) reads the real mock keychain.
class _ThrowOnSetAllStore extends SourceStore {
  _ThrowOnSetAllStore() : super();

  @override
  Future<void> setAll(List<SourceConfig> ordered) => throw PostgrestException(
    message: 'iptvs: could not switch profile',
    code: '23514',
    details: 'Failing row contains (http://user:sekret@host/live/1.ts).',
  );
}

class _UnpairedCloudSync extends CloudSync {
  _UnpairedCloudSync()
    : super(
        client: SupabaseClient(
          'https://example.invalid',
          'test',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
      );

  Future<bool>? pendingPairing;

  @override
  bool get hasSession => pendingPairing != null;

  @override
  Future<void> ensureAnonSession() async {}

  @override
  Future<bool> isPaired() async => await pendingPairing ?? false;

  @override
  Future<PairingCode> requestPairingCode({String? label}) async =>
      PairingCode('ABCD2345', DateTime.now().add(const Duration(minutes: 10)));
}
