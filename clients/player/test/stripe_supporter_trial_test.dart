import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/widgets/pairing_qr.dart';
import 'package:iptvs/widgets/stripe_supporter_trial.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() {
  for (final (label, platform, tv) in [
    ('Windows', TargetPlatform.windows, false),
    ('Android TV', TargetPlatform.android, true),
  ]) {
    testWidgets('$label trial shows QR and browser together before launching', (
      tester,
    ) async {
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final link = Uri.parse('https://tvbro.online/panel/?trial=1&lang=en');
      final launches = <String>[];
      var refreshed = false;
      var active = false;
      debugIsTelevision = tv;
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        debugIsTelevision = false;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'launch') {
          launches.add((call.arguments as Map)['url'] as String);
        }
        return true;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  refreshed = await showStripeSupporterTrial(
                    context,
                    link: link,
                    showSplitScreen: true,
                    annualNetMinor: 7900,
                    currency: 'PLN',
                    refreshAccess: () async => active,
                  );
                },
                child: const Text('Open trial'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open trial'));
      await tester.pumpAndSettle();
      expect(find.text('TVBro Premium'), findsOneWidget);
      expect(find.text('7-day free trial'), findsOneWidget);
      final startTrial = find.widgetWithText(FilledButton, 'Start free trial');
      expect(
        tester.getRect(startTrial).top - tester.getRect(find.byType(Divider)).bottom,
        greaterThanOrEqualTo(8),
      );
      final preview = find.text('Your progress in the cloud');
      final benefit = find.widgetWithText(OutlinedButton, 'Cloud sync');
      expect(
        tester.getTopLeft(preview).dx,
        lessThan(tester.getTopLeft(benefit).dx),
      );
      expect(
        tester.getCenter(find.text('Not now')).dx,
        lessThan(tester.getCenter(find.text('Start free trial')).dx),
      );
      expect(find.text('Refresh access'), findsNothing);
      expect(launches, isEmpty);

      if (tv) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.text('Start free trial'));
      }
      await tester.pumpAndSettle();
      expect(launches, isEmpty);
      expect(find.text('Finish on the website'), findsOneWidget);
      expect(find.textContaining('Stripe'), findsNothing);
      expect(find.text('TVBro Premium'), findsOneWidget);
      expect(find.textContaining('PLN 79.00'), findsOneWidget);
      expect(
        tester.widget<PairingQrView>(find.byType(PairingQrView)).link,
        link.toString(),
      );
      final payment = find.text('Continue to payment');
      final separator = find.byType(VerticalDivider);
      final qr = find.byType(QrImageView);
      expect(tester.getSize(qr).width, greaterThan(PairingQrView.maxSide));
      expect(
        tester.getCenter(payment).dx,
        lessThan(tester.getCenter(separator).dx),
      );
      expect(tester.getCenter(separator).dx, lessThan(tester.getCenter(qr).dx));

      await tester.tap(payment);
      await tester.pumpAndSettle();
      expect(launches, [link.toString()]);
      expect(find.byType(PairingQrView), findsOneWidget);
      await tester.tap(find.text('Back to the offer'));
      await tester.pumpAndSettle();
      expect(find.text('Start free trial'), findsOneWidget);
      await tester.tap(find.text('Start free trial'));
      await tester.pumpAndSettle();
      active = true;
      await tester.tap(find.text('Refresh access'));
      await tester.pumpAndSettle();
      expect(refreshed, isTrue);
    }, variant: TargetPlatformVariant({platform}));
  }

  testWidgets(
    'direct Android opens the browser and falls back to QR on failure',
    (tester) async {
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final link = Uri.parse('https://tvbro.online/panel/?trial=1&lang=en');
      final launches = <String>[];
      var launchSucceeds = true;
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method != 'launch') return false;
        launches.add((call.arguments as Map)['url'] as String);
        return launchSucceeds;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showStripeSupporterTrial(
                  context,
                  link: link,
                  showSplitScreen: true,
                  refreshAccess: () async => false,
                ),
                child: const Text('Open trial'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open trial'));
      await tester.pumpAndSettle();
      final refresh = find.widgetWithText(OutlinedButton, 'Refresh access');
      final close = find.widgetWithText(OutlinedButton, 'Close');
      expect(tester.getRect(refresh).top, tester.getRect(close).top);
      expect(tester.getSize(refresh).width, tester.getSize(close).width);
      expect(
        tester.getTopLeft(close).dx,
        greaterThan(tester.getTopLeft(refresh).dx),
      );
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.text('Start free trial'), findsNothing);
      await tester.tap(find.text('Open trial'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start free trial'));
      await tester.pumpAndSettle();
      expect(launches, [link.toString()]);
      expect(find.byType(PairingQrView), findsNothing);
      launchSucceeds = false;
      await tester.tap(find.text('Start free trial'));
      await tester.pumpAndSettle();
      expect(find.byType(PairingQrView), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('a manually opened web offer only advertises a confirmed trial', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showStripeSupporterTrial(
                context,
                link: Uri.parse('https://tvbro.online/panel/?trial=1'),
                showSplitScreen: true,
                refreshAccess: () async => false,
                showTrial: false,
              ),
              child: const Text('Open web offer'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open web offer'));
    await tester.pumpAndSettle();
    expect(find.text('7-day free trial'), findsNothing);
    expect(find.text('7-day free trial for new subscribers'), findsOneWidget);
    expect(find.text('Start free trial'), findsNothing);
    expect(find.text('Continue with Stripe'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Try TVBro Premium'));
    await tester.pumpAndSettle();
    expect(find.byType(PairingQrView), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets(
    'a Windows trial selected from a feature gate skips the repeated offer',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showStripeSupporterTrial(
                  context,
                  link: Uri.parse(
                    'https://tvbro.online/panel/?trial=1&lang=en',
                  ),
                  showSplitScreen: true,
                  refreshAccess: () async => false,
                  startAtCheckout: true,
                ),
                child: const Text('Start trial from gate'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Start trial from gate'));
      await tester.pumpAndSettle();
      expect(find.text('Start free trial'), findsNothing);
      expect(find.byType(PairingQrView), findsOneWidget);

      await tester.tap(find.text('Back to the offer'));
      await tester.pumpAndSettle();
      expect(find.byType(PairingQrView), findsNothing);
      expect(find.text('Start trial from gate').hitTestable(), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}
