import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/cloud_config.dart';
import 'package:iptvs/data/cloud_sync.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/distribution_channel.dart';
import 'package:iptvs/data/local_profile_store.dart';
import 'package:iptvs/data/metadata_config.dart';
import 'package:iptvs/data/source_identity_migration.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/l10n/app_language.dart';
import 'package:iptvs/screens/channel_list_screen.dart';
import 'package:iptvs/screens/home_shell.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/sources/source_config.dart';
import 'package:iptvs/theme.dart';
import 'package:iptvs/widgets/pairing_qr.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late AppDatabase db;
  late SupabaseClient client;

  setUpAll(() async {
    final font = FontLoader('Inter');
    for (final name in [
      'inter_regular.ttf',
      'inter_semibold.ttf',
      'inter_bold.ttf',
    ]) {
      font.addFont(rootBundle.load('android/app/src/main/res/font/$name'));
    }
    await font.load();
  });

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('tvbro_premium_pairing');
    db = await AppDatabase.openAt('${folder.path}/library.db');
    client = SupabaseClient('https://example.invalid', 'test');
  });

  tearDown(() async {
    await client.dispose();
    await db.close();
    await folder.delete(recursive: true);
  });

  testWidgets(
    'TV Premium pairing offers checkout to a free account without reloading',
    (tester) async {
      debugIsTelevision = true;
      addTearDown(() => debugIsTelevision = false);
      final language = AppLanguageController.instance;
      language.preview(AppLanguage.polish);
      addTearDown(() => language.preview(AppLanguage.english));
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const launcher = MethodChannel('plugins.flutter.io/url_launcher');
      Uri? opened;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(launcher, (call) async {
        if (call.method == 'launch') {
          opened = Uri.parse((call.arguments as Map)['url'] as String);
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));

      final sync = _PairingSync(client);
      final store = _LibraryStore();
      const source = SourceConfig(
        id: 'demo',
        kind: SourceKind.demo,
        label: 'Demo',
        fields: {},
      );
      await store.save(source);
      await store.setActive('demo');
      await const LocalProfileStore().setOwnerless(true);
      await tester.runAsync(() async {
        await migrateSourceIdentity(db, source);
        await db.replaceLibrary('demo', 'Demo', const [], const [
          Channel(id: 'channel', name: 'Fixture channel'),
        ], completeCatalog: true);
        for (final kind in [ContentKind.movie, ContentKind.series]) {
          await db.replaceMediaLibrary(
            'demo',
            kind,
            const [],
            const [],
            completeCatalog: true,
          );
        }
        await db.replaceEpg('demo', const []);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            home: HomeShell(db: db, store: store, sync: sync),
          ),
        );
        await store.libraryLoaded.future.timeout(const Duration(seconds: 5));
      });
      Future<void> draw([
        Duration duration = const Duration(milliseconds: 400),
      ]) async {
        await tester.pump(duration);
      }

      await draw();
      await draw();

      final library = find.byType(ChannelListScreen);
      final repo = tester.widget<ChannelListScreen>(library).repo;
      await tester.tap(find.text('Wypróbuj TVBro Premium'));
      await draw();
      await draw();
      expect(find.byType(PairingQrView), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      sync.firstCode.complete(
        PairingCode('ABCD2345', DateTime.now().add(const Duration(minutes: 5))),
      );
      await draw();

      final qr = tester.widget<PairingQrView>(find.byType(PairingQrView));
      final pairingLink = Uri.parse(qr.link);
      expect(pairingLink.queryParameters, {
        'code': 'ABCD2345',
        'lang': 'pl',
        'premium': '1',
      });
      expect(find.text('ABCD2345'), findsOneWidget);
      expect(
        find.text(
          'Aby wypróbować TVBro Premium, najpierw połącz adres e-mail.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Zeskanuj kod telefonem i potwierdź link do logowania w wiadomości e-mail.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Na telefonie sprawdzisz, czy przysługuje Ci 7 dni za darmo.',
        ),
        findsOneWidget,
      );
      expect(find.text('Sprawdź połączenie'), findsNothing);
      expect(find.text('Czekam na połączenie urządzenia.'), findsNothing);
      expect(find.text('7 dni za darmo'), findsNothing);
      expect(find.text('Nowy kod').hitTestable(), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      final visiblePanelLink = find.textContaining('?lang=pl&premium=1');
      expect(visiblePanelLink.hitTestable(), findsOneWidget);
      await tester.tap(visiblePanelLink);
      await draw();
      expect(opened, pairingLink);
      await tester.tap(find.text('Nowy kod'));
      await draw();
      expect(find.text('BCDE3456'), findsOneWidget);
      expect(
        Uri.parse(tester.widget<PairingQrView>(find.byType(PairingQrView)).link)
            .queryParameters,
        {'code': 'BCDE3456', 'lang': 'pl', 'premium': '1'},
      );

      sync.claimed = true;
      await draw(const Duration(seconds: 3));
      await draw();
      await draw();
      await draw();
      final checkout = tester.widget<PairingQrView>(find.byType(PairingQrView));
      expect(Uri.parse(checkout.link).queryParameters, {
        'trial': '1',
        'lang': 'pl',
      });
      await tester.binding.handlePopRoute();
      await draw();
      await draw();
      expect(find.byType(PairingQrView), findsNothing);
      expect(find.byType(Dialog), findsNothing);
      expect(tester.widget<ChannelListScreen>(library).repo, same(repo));
      expect(await store.activeId(), 'demo');
      expect(sync.lookupsAfterPairing, 2);
      // Let the home history query finish before disposing the library.
      await tester.runAsync(() => db.readRecentPositions('demo'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip:
        !CloudConfig.isConfigured ||
        !DistributionConfig.channel.allowsExternalPurchases,
  );
}

class _LibraryStore extends SourceStore {
  final libraryLoaded = Completer<void>.sync();

  @override
  Future<MetadataConfig> metadataConfig() async {
    final config = await super.metadataConfig();
    if (!libraryLoaded.isCompleted) libraryLoaded.complete();
    return config;
  }
}

class _PairingSync extends CloudSync {
  _PairingSync(SupabaseClient client) : super(client: client);

  final firstCode = Completer<PairingCode>();
  bool claimed = false;
  int _requested = 0;
  int lookupsAfterPairing = 0;
  bool _paired = false;

  @override
  bool get hasSession => true;

  @override
  String get deviceId => 'test-device';

  @override
  Future<bool> isPaired() async => _paired;

  @override
  Future<PairingCode> requestPairingCode({String? label}) async =>
      _requested++ == 0
      ? firstCode.future
      : PairingCode('BCDE3456', DateTime.now().add(const Duration(minutes: 5)));

  @override
  Future<bool> pairingStatus(String code) async =>
      _paired = code == 'BCDE3456' && claimed;

  @override
  Future<SupporterStatus> supporterStatus() async {
    if (_paired) lookupsAfterPairing++;
    return SupporterStatus.free;
  }
}
