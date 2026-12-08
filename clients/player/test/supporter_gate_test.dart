import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/cloud_config.dart';
import 'package:iptvs/data/cloud_sync.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/distribution_channel.dart';
import 'package:iptvs/data/supporter_access.dart';
import 'package:iptvs/l10n/app_language.dart';
import 'package:iptvs/theme.dart';
import 'package:iptvs/widgets/pairing_qr.dart';
import 'package:iptvs/widgets/supporter_gate.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  final consumptionOnly = DistributionConfig.channel.isConsumptionOnly;
  const storePrompt =
      'This feature requires existing Premium access. Pair your account and assign an existing place to this device, then refresh access.';

  setUpAll(() async {
    final loader = FontLoader('Inter');
    for (final name in [
      'inter_regular.ttf',
      'inter_semibold.ttf',
      'inter_bold.ttf',
    ]) {
      final bytes = await File('android/app/src/main/res/font/$name')
          .readAsBytes();
      loader.addFont(Future.value(bytes.buffer.asByteData()));
    }
    await loader.load();
  });

  Future<void> open(
    WidgetTester tester,
    _GateAccess access,
    ValueChanged<SupporterGateResult> result, {
    String? freeActionLabel = 'Watch from beginning',
    String? resumeTitle,
    Duration? resumePosition,
    Duration? resumeDuration,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async => result(
                await requireSupporterFeature(
                  context,
                  freeActionLabel == null
                      ? SupporterFeature.recurringRecordings
                      : SupporterFeature.vodResume,
                  access: access,
                  freeActionLabel: freeActionLabel,
                  resumeTitle: resumeTitle,
                  resumePosition: resumePosition,
                  resumeDuration: resumeDuration,
                ),
              ),
              child: const Text('Resume'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Resume'));
    await tester.pumpAndSettle();
  }

  testWidgets('paid access proceeds without a paywall', (tester) async {
    SupporterGateResult? result;
    await open(tester, _GateAccess(true), (value) => result = value);
    expect(result, SupporterGateResult.allowed);
    expect(find.text('TVBro Premium'), findsNothing);
  });

  testWidgets('resume gate shows the saved title and playback progress', (
    tester,
  ) async {
    await open(
      tester,
      _GateAccess(false, configured: true),
      (_) {},
      resumeTitle: 'The northern lights',
      resumePosition: const Duration(minutes: 42, seconds: 18),
      resumeDuration: const Duration(hours: 1, minutes: 36),
    );

    expect(find.text('Resume from 42:18'), findsOneWidget);
    expect(find.text('TVBro Premium'), findsOneWidget);
    expect(find.text('7-day free trial'), findsNothing);
    expect(
      find.text('Continue watching “The northern lights”.'),
      findsOneWidget,
    );
    expect(find.text('1:36:00'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  if (DistributionConfig.channel == DistributionChannel.googlePlay) {
    testWidgets(
      'Android Play offers the native purchase and access refresh',
      (tester) async {
        await open(
          tester,
          _GateAccess(false, configured: true),
          (_) {},
          freeActionLabel: null,
        );
        expect(find.text('Buy with Google Play'), findsOneWidget);
        expect(find.text('Refresh access'), findsOneWidget);
        expect(find.text('Buy'), findsNothing);
        expect(find.byType(PairingQrView), findsNothing);
      },
      variant: const TargetPlatformVariant(<TargetPlatform>{
        TargetPlatform.android,
      }),
    );
  } else if (consumptionOnly) {
    testWidgets(
      'store builds keep existing access and free playback without web sales',
      (tester) async {
        SupporterGateResult? result;
        await open(
          tester,
          _GateAccess(false, configured: true),
          (value) => result = value,
        );
        expect(find.text('5 devices · PLN 24.99/year'), findsNothing);
        expect(find.text('Plus applicable tax'), findsNothing);
        expect(find.text('Open panel'), findsNothing);
        expect(find.text(storePrompt), findsOneWidget);
        expect(find.text('Buy with Google Play'), findsNothing);
        expect(find.text('Refresh access'), findsOneWidget);
        expect(find.text('Manage existing access'), findsOneWidget);
        await tester.tap(find.text('Watch from beginning'));
        await tester.pumpAndSettle();
        expect(result, SupporterGateResult.free);
      },
    );
  } else {
    testWidgets('TV resume gate focuses purchase and can still go free', (
      tester,
    ) async {
      debugIsTelevision = true;
      addTearDown(() => debugIsTelevision = false);
      SupporterGateResult? result;
      await open(
        tester,
        _GateAccess(false, configured: true),
        (value) => result = value,
        resumeTitle: 'The northern lights',
        resumePosition: const Duration(minutes: 42, seconds: 18),
      );
      final purchase = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Try TVBro Premium'),
      );
      expect(FocusManager.instance.primaryFocus, purchase.focusNode);
      expect(find.text('Not now'), findsOneWidget);
      expect(find.text('7-day free trial'), findsNothing);
      expect(find.text('7-day free trial for new subscribers'), findsOneWidget);
      expect(find.byType(PairingQrView), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(result, SupporterGateResult.free);
    });

    testWidgets('web purchase keeps the same plan URL in the QR and browser', (
      tester,
    ) async {
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      Uri? launched;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'launch') {
          launched = Uri.parse((call.arguments as Map)['url'] as String);
        }
        return false;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final access = _GateAccess(false, configured: true);
      SupporterGateResult? result;
      await open(
        tester,
        access,
        (value) => result = value,
        freeActionLabel: null,
      );
      expect(find.text('TVBro Premium'), findsOneWidget);
      expect(find.text('Resume movies and series'), findsOneWidget);
      expect(
        find.text('Set the schedule once. TVBro records the program on the days you choose.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Buy'));
      await tester.pumpAndSettle();
      expect(find.text('TVBro Premium').hitTestable(), findsOneWidget);
      expect(find.text('Complete in Stripe'), findsOneWidget);
      expect(find.text('7-day free trial'), findsNothing);
      final link = Uri.parse(
        tester.widget<PairingQrView>(find.byType(PairingQrView)).link,
      );
      expect(link.origin, Uri.parse(CloudConfig.panelUrl).origin);
      expect(link.queryParameters['billing'], 'plans');
      await tester.tap(find.text('Open in browser'));
      await tester.pumpAndSettle();
      expect(launched, link);
      expect(find.byType(PairingQrView), findsOneWidget);
      expect(
        find.textContaining('Could not open the browser.'),
        findsOneWidget,
      );
      access.active = true;
      await tester.tap(find.text('Refresh access').hitTestable());
      await tester.pumpAndSettle();
      expect(result, SupporterGateResult.allowed);
    });

    testWidgets('web purchase returns to the offer after email verification', (
      tester,
    ) async {
      final access = _GateAccess(false, configured: true)
        ..account.paired = false;
      await open(tester, access, (_) {}, freeActionLabel: null);
      await tester.tap(find.text('Buy'));
      await tester.pumpAndSettle();
      expect(find.text('Connect email account'), findsOneWidget);
      expect(find.text('Complete in Stripe'), findsNothing);
      access.account.paired = true;
      await tester.tap(find.text('Check connection'));
      await tester.pumpAndSettle();
      expect(find.text('Try TVBro Premium'), findsOneWidget);
      expect(find.text('Complete in Stripe'), findsNothing);
      expect(access.account.codes, 1);
    });

    testWidgets('a subscribed account offers device assignment before buying', (
      tester,
    ) async {
      final access = _GateAccess(false, configured: true)
        ..account.supporter = const SupporterStatus(deviceLimit: 5);
      await open(tester, access, (_) {}, freeActionLabel: null);
      await tester.tap(find.text('Buy'));
      await tester.pumpAndSettle();
      expect(find.text('Manage existing access'), findsOneWidget);
      expect(find.text('Complete in Stripe'), findsNothing);
      expect(find.text('Connect email account'), findsNothing);
      expect(access.account.codes, 0);
    });
  }

  testWidgets('free action and cancellation remain distinct', (tester) async {
    SupporterGateResult? result;
    await open(tester, _GateAccess(false), (value) => result = value);
    expect(find.text('Open panel'), findsNothing);
    expect(find.text('Schedule recurring recordings'), findsOneWidget);
    expect(find.text('Cloud sync'), findsOneWidget);
    await tester.tap(find.text('Watch from beginning'));
    await tester.pumpAndSettle();
    expect(result, SupporterGateResult.free);
    await tester.tap(find.text('Resume'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(result, SupporterGateResult.cancelled);
  });

  testWidgets('existing access can open the account panel without buying', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    Uri? opened;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'launch') {
        opened = Uri.parse((call.arguments as Map)['url'] as String);
      }
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final access = _GateAccess(false, configured: true);
    await open(tester, access, (_) {});
    await tester.tap(find.text('Refresh access'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manage existing access'));
    await tester.pumpAndSettle();
    final link = Uri.parse(
      tester.widget<PairingQrView>(find.byType(PairingQrView)).link,
    );
    expect(link, Uri.parse(CloudConfig.accountPanelUrl('en')));
    expect(link.queryParameters['billing'], isNull);
    await tester.tap(find.text('Open in browser'));
    await tester.pumpAndSettle();
    expect(opened, link);
  });

  testWidgets(
    'refresh returns to the selected feature when access becomes active',
    (tester) async {
      final access = _GateAccess(false);
      SupporterGateResult? result;
      await open(tester, access, (value) => result = value);
      access.active = true;
      await tester.tap(find.text('Refresh access'));
      await tester.pumpAndSettle();
      expect(result, SupporterGateResult.allowed);
    },
  );

  testWidgets('refresh distinguishes a server failure from unassigned access', (
    tester,
  ) async {
    final access = _GateAccess(false);
    await open(tester, access, (_) {});
    access.error = const SocketException('offline');
    await tester.tap(find.text('Refresh access'));
    await tester.pumpAndSettle();
    expect(
      find.text('Could not check access. Check your connection and try again.'),
      findsOneWidget,
    );
    expect(
      find.text(
        consumptionOnly
            ? 'Assign an existing Premium place to this device in the panel, then refresh access.'
            : 'Enable Premium for this device in the panel under Devices.',
      ),
      findsNothing,
    );
    access.error = null;
    await tester.tap(find.text('Refresh access'));
    await tester.pumpAndSettle();
    expect(
      find.text('Could not check access. Check your connection and try again.'),
      findsNothing,
    );
    expect(
      find.text(
        consumptionOnly
            ? 'Assign an existing Premium place to this device in the panel, then refresh access.'
            : 'Enable Premium for this device in the panel under Devices.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('resume gate selects free playback on the first remote OK', (
    tester,
  ) async {
    final access = _GateAccess(false, configured: true);
    SupporterGateResult? result;
    await open(
      tester,
      access,
      (value) => result = value,
      resumeTitle: 'The northern lights',
      resumePosition: const Duration(minutes: 42, seconds: 18),
      resumeDuration: const Duration(hours: 1, minutes: 36),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(result, SupporterGateResult.free);
    expect(access.refreshes, 0);
  });

  testWidgets('other gates start on refresh and allow retry after failure', (
    tester,
  ) async {
    final access = _GateAccess(false);
    SupporterGateResult? result;
    await open(
      tester,
      access,
      (value) => result = value,
      freeActionLabel: null,
    );
    access.pending = Completer<bool>();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    access.pending!.completeError(const SocketException('offline'));
    await tester.pumpAndSettle();
    expect(access.refreshes, 1);
    access.pending = null;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(access.refreshes, 2);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(result, SupporterGateResult.cancelled);
  });

  testWidgets('refresh stays single-flight and can finish after closing', (
    tester,
  ) async {
    final access = _GateAccess(false)..pending = Completer<bool>();
    SupporterGateResult? result;
    await open(
      tester,
      access,
      (value) => result = value,
      freeActionLabel: null,
    );
    await tester.tap(find.text('Refresh access'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(access.refreshes, 1);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(result, SupporterGateResult.cancelled);
    access.pending!.complete(true);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(result, SupporterGateResult.cancelled);
  });

  testWidgets('refresh cannot pop playback after choosing the free action', (
    tester,
  ) async {
    final access = _GateAccess(false)..pending = Completer<bool>();
    SupporterGateResult? result;
    await open(tester, access, (value) => result = value);
    await tester.tap(find.text('Refresh access'));
    await tester.pump();
    await tester.tap(find.text('Watch from beginning'));
    access.pending!.complete(true);
    await tester.pumpAndSettle();
    expect(result, SupporterGateResult.free);
    expect(find.text('Resume'), findsOneWidget);
  });

  testWidgets('Polish dialog fits TV and compact screens with enlarged text', (
    tester,
  ) async {
    final language = AppLanguageController.instance.language;
    AppLanguageController.instance.preview(AppLanguage.polish);
    addTearDown(() => AppLanguageController.instance.preview(language));
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.devicePixelRatio = 1;
    for (final size in [
      const Size(960, 540),
      const Size(640, 360),
      const Size(360, 640),
    ]) {
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      await open(tester, _GateAccess(false, configured: true), (_) {});
      await tester.tap(find.text('Odśwież dostęp'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Zarządzaj posiadanym dostępem'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });
}

class _GateAccess extends SupporterAccess {
  _GateAccess(this.active, {bool configured = false})
    : super(configured: configured);
  final account = _GateSync();
  bool active;
  Object? error;
  int refreshes = 0;
  Completer<bool>? pending;

  @override
  CloudSync get cloudSync => account;
  @override
  Future<bool> allows(SupporterFeature feature) async => active;

  @override
  Future<bool> refresh(SupporterFeature feature) async {
    refreshes++;
    if (error case final error?) throw error;
    return pending == null ? active : await pending!.future;
  }
}

class _GateSync extends CloudSync {
  _GateSync()
    : super(
        client: SupabaseClient(
          'https://example.test',
          'key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
      );

  var paired = true;
  var codes = 0;
  var supporter = SupporterStatus.free;

  @override
  bool get hasSession => paired;

  @override
  String? get deviceId => paired ? 'device' : null;

  @override
  Future<bool> isPaired() async => paired;

  @override
  Future<SupporterStatus> supporterStatus() async => supporter;

  @override
  Future<PairingCode> requestPairingCode({String? label}) async {
    codes++;
    return PairingCode(
      'ABCD2345',
      DateTime.now().add(const Duration(minutes: 5)),
    );
  }

  @override
  Future<bool> pairingStatus(String code) async => paired;
}
