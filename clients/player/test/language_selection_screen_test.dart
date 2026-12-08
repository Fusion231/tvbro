import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/l10n/app_localizations.dart';
import 'package:iptvs/main.dart';
import 'package:iptvs/screens/language_selection_screen.dart';
import 'package:iptvs/screens/profile_setup_screen.dart';
import 'package:iptvs/screens/sources_screen.dart';
import 'package:iptvs/theme.dart';

class _MemoryPkceStorage extends GotrueAsyncStorage {
  final _values = <String, String>{};

  @override
  Future<String?> getItem({required String key}) async => _values[key];
  @override
  Future<void> setItem({required String key, required String value}) async {
    _values[key] = value;
  }

  @override
  Future<void> removeItem({required String key}) async => _values.remove(key);
}

void main() {
  final controller = AppLanguageController.instance;
  const sessionChannel = MethodChannel('iptvs/app_session');

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await Supabase.initialize(
      url: 'https://example.invalid',
      publishableKey: 'test',
      authOptions: FlutterAuthClientOptions(
        pkceAsyncStorage: _MemoryPkceStorage(),
        persistSession: false,
        autoRefreshToken: false,
        detectSessionInUri: false,
      ),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(sessionChannel, (_) async => false);
    await controller.initialize(deviceLocales: const [Locale('en')]);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(sessionChannel, null);
    controller.preview(AppLanguage.english);
  });

  Widget languageApp() => ListenableBuilder(
    listenable: controller,
    builder: (context, child) => MaterialApp(
      locale: controller.locale,
      supportedLocales: AppLanguageController.supportedLocales,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const LanguageSelectionScreen(),
    ),
  );

  testWidgets('language can be selected and saved with a TV remote', (
    tester,
  ) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    await tester.pumpWidget(languageApp());
    await tester.pumpAndSettle();
    expect(find.text('Choose your language'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(controller.hasSelection, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.hasSelection, isTrue);
    final restored = AppLanguageController();
    addTearDown(restored.dispose);
    await restored.initialize();
    expect(restored.language, AppLanguage.polish);
    expect(tester.takeException(), isNull);
  });

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    for (final language in AppLanguage.values) {
      testWidgets('${kind.name} confirms ${language.name} in one tap', (
        tester,
      ) async {
        await tester.pumpWidget(languageApp());
        await tester.pumpAndSettle();
        final option = find.widgetWithText(OutlinedButton, language.name);

        await tester.ensureVisible(option);
        await tester.pumpAndSettle();
        await tester.tapAt(
          tester.getTopLeft(option) + const Offset(24, 30),
          kind: kind,
        );
        await tester.pumpAndSettle();

        expect(controller.hasSelection, isTrue);
        final restored = AppLanguageController();
        addTearDown(restored.dispose);
        await restored.initialize();
        expect(restored.language, language);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('app shows language before onboarding and remembers the choice', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('tvbro_language');
    final db = (await tester.runAsync(
      () => AppDatabase.openAt('${directory.path}/iptv.db'),
    ))!;
    addTearDown(() async {
      await db.close();
      directory.deleteSync(recursive: true);
    });
    await tester.pumpWidget(IptvApp(db: db, store: SourceStore()));
    await tester.pumpAndSettle();
    expect(find.byType(LanguageSelectionScreen), findsOneWidget);
    await tester.tap(find.text('Polski'));
    await tester.pumpAndSettle();
    expect(find.text('Dalej'), findsNothing);

    expect(find.byType(LanguageSelectionScreen), findsNothing);
    expect(find.text('Jak chcesz skonfigurować TVBro?'), findsOneWidget);
    await tester.tap(find.text('Pomiń'));
    await tester.pumpAndSettle();
    expect(find.text('Witaj w tvbro'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.initialize();
    await tester.pumpWidget(IptvApp(db: db, store: SourceStore()));
    await tester.pumpAndSettle();

    expect(find.byType(LanguageSelectionScreen), findsNothing);
    expect(find.text('Jak chcesz skonfigurować TVBro?'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('first TV remote OK after choosing English opens local setup', (
    tester,
  ) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    await controller.initialize(deviceLocales: const [Locale('pl')]);
    final directory = Directory.systemTemp.createTempSync('tvbro_language');
    final db = (await tester.runAsync(
      () => AppDatabase.openAt('${directory.path}/iptv.db'),
    ))!;
    addTearDown(() async {
      await db.close();
      directory.deleteSync(recursive: true);
    });
    await tester.pumpWidget(IptvApp(db: db, store: SourceStore()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    final localCard = find.widgetWithText(OutlinedButton, 'On this TV');
    expect(localCard, findsOneWidget);
    expect(find.text('From a cloud account'), findsOneWidget);
    final material = tester.widget<Material>(
      find.descendant(of: localCard, matching: find.byType(Material)),
    );
    expect((material.shape as OutlinedBorder).side.color, AppColors.accent);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(find.byType(EditSourceScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final language in AppLanguage.values) {
    testWidgets('${language.name} onboarding fits a small screen', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      controller.preview(language);
      await tester.pumpWidget(languageApp());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProfileSetupChoices(profileName: 'Salon', onChoose: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(translate('Set up {name}', language, {'name': 'Salon'})),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
