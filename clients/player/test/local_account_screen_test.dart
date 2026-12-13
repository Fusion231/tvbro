import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/cloud_sync.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/screens/account_screen.dart';
import 'package:iptvs/screens/cloud_sync_screen.dart';
import 'package:iptvs/sources/source_config.dart';
import 'package:iptvs/widgets/pairing_qr.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const source = SourceConfig(
  id: 'my-source',
  kind: SourceKind.m3u,
  label: 'My playlist',
  fields: {'playlistUrl': 'https://example.test/playlist.m3u'},
);

class _AccountSync extends CloudSync {
  _AccountSync()
    : super(
        client: SupabaseClient(
          'https://example.test',
          'key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
      );

  bool paired = false;
  int requested = 0;

  @override
  Future<bool> isPaired() async => paired;

  @override
  Future<void> ensureAnonSession() async =>
      fail('Pairing requests own the session');

  @override
  Future<List<CloudProfile>> listProfiles() async =>
      fail('Email setup read profiles');

  @override
  Future<PairingCode> requestPairingCode({String? label}) async {
    requested++;
    return PairingCode(
      'ABCD2345',
      DateTime.now().add(const Duration(minutes: 5)),
    );
  }

  @override
  Future<bool> pairingStatus(String code) async => paired;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets(
    'a local account keeps both actions and moves focus with the remote',
    (tester) async {
      final sync = _AccountSync();
      final store = SourceStore();
      await store.save(source);
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: AccountScreen(
            store: store,
            sync: sync,
            onCloudSettings: () async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('This profile is local'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Edit playlist in browser')).dy,
        tester.getTopLeft(find.text('Connect email account')).dy,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('ABCD2345'), findsOneWidget);
      expect(sync.requested, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'email setup returns a confirmed link before touching cloud profiles',
    (tester) async {
      final sync = _AccountSync();
      bool? linked;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => linked = await Navigator.of(context)
                  .push<bool>(
                    MaterialPageRoute(
                      builder: (_) => CloudSyncScreen.connectEmail(sync: sync),
                    ),
                  ),
              child: const Text('Connect email'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Connect email'));
      await tester.pumpAndSettle();
      expect(linked, isNull);
      expect(find.text('Check connection'), findsOneWidget);
      final qr = tester.widget<PairingQrView>(find.byType(PairingQrView));
      expect(
        Uri.parse(qr.link).queryParameters.containsKey('premium'),
        isFalse,
      );
      sync.paired = true;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(linked, isTrue);
      expect(sync.requested, 1);
    },
  );

  test(
    'a stale browser edit preserves the newer local source and selection',
    () async {
      final store = SourceStore();
      await store.save(source);
      await store.setActive(source.id);
      const updated = SourceConfig(
        id: 'my-source',
        kind: SourceKind.m3u,
        label: 'New browser label',
        fields: {'playlistUrl': 'https://example.test/browser.m3u'},
      );
      const newer = SourceConfig(
        id: 'my-source',
        kind: SourceKind.m3u,
        label: 'Newer TV label',
        fields: {'playlistUrl': 'https://example.test/tv.m3u'},
      );

      expect(await store.saveIfUnchanged(source, updated), isTrue);
      await store.save(newer);
      expect(await store.saveIfUnchanged(source, updated), isFalse);
      expect((await store.list()).single.toJson(), newer.toJson());
      expect(await store.activeId(), source.id);
    },
  );
}
