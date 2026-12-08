import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_links.dart';
import 'package:iptvs/data/cloud_config.dart';
import 'package:iptvs/screens/legal_screen.dart';
import 'package:iptvs/widgets/focusable_card.dart';

void main() {
  testWidgets(
    'QR setup statistics require opt-in and delete the ID on opt-out',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.physicalSize = const Size(960, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const storage = FlutterSecureStorage();
      final title = find.text('Share QR setup statistics');
      final setting = find.widgetWithText(
        SwitchListTile,
        'Share QR setup statistics',
      );

      await tester.pumpWidget(const MaterialApp(home: LegalScreen()));
      await tester.pumpAndSettle();
      expect(title, findsOneWidget);
      await tester.ensureVisible(title);
      expect(tester.widget<SwitchListTile>(setting).value, isFalse);
      expect(await storage.readAll(), isEmpty);

      await tester.tap(title);
      await tester.pumpAndSettle();
      final saved = (await storage.readAll()).values.single;
      expect(saved, matches(r'^[A-Za-z0-9_-]{43}$'));
      expect(base64Url.decode(base64Url.normalize(saved)), hasLength(32));
      expect(tester.widget<SwitchListTile>(setting).value, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(const MaterialApp(home: LegalScreen()));
      await tester.pumpAndSettle();
      await tester.ensureVisible(title);
      expect(tester.widget<SwitchListTile>(setting).value, isTrue);
      expect((await storage.readAll()).values.single, saved);

      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(setting).value, isFalse);
      expect(await storage.readAll(), isEmpty);
    },
    skip: !CloudConfig.supportsLocalSetup,
  );

  testWidgets('exposes TVBro help and only configured panel pages', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    String? opened;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'launch') {
        opened = (call.arguments as Map)['url'] as String;
      }
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.pumpWidget(const MaterialApp(home: LegalScreen()));
    await tester.pump();

    expect(find.text('Help & about'), findsOneWidget);

    // Every link is a D-pad-navigable FocusableCard with a real handler, so a
    // TV remote can reach and activate it.
    for (final link in {
      'Support': AppLinks.support,
      'Knowledge base': AppLinks.website,
      'Source code & contributors': AppLinks.repository,
      'Privacy policy': AppLinks.privacyPolicy,
      'Delete cloud account': AppLinks.deleteCloudAccount,
    }.entries) {
      if (link.value == null) {
        expect(find.text(link.key), findsNothing);
        continue;
      }
      expect(find.text(link.key), findsOneWidget);
      final card = tester.widget<FocusableCard>(
        find.ancestor(
          of: find.text(link.key),
          matching: find.byType(FocusableCard),
        ),
      );
      expect(card.onTap, isNotNull);
      opened = null;
      card.onTap();
      await tester.pumpAndSettle();
      expect(opened, link.value);
    }
    if (!CloudConfig.hasPanel) {
      expect(find.text('Privacy policy'), findsNothing);
      expect(find.text('Delete cloud account'), findsNothing);
    }
  });

  testWidgets('first link autofocuses so a D-pad user lands on a focus ring', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: LegalScreen()));
    await tester.pump();

    if (AppLinks.support == null) {
      expect(find.byType(FocusableCard), findsNothing);
      return;
    }
    final firstCard = tester.widget<FocusableCard>(
      find.ancestor(
        of: find.text('Support'),
        matching: find.byType(FocusableCard),
      ),
    );
    expect(firstCard.autofocus, isTrue);
  });
}
