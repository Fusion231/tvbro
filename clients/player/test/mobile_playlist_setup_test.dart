import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/screens/profile_setup_screen.dart';
import 'package:iptvs/screens/sources_screen.dart';
import 'package:iptvs/widgets/app_appearance.dart';
import 'package:iptvs/widgets/local_setup_panel.dart';
import 'package:iptvs/widgets/tv_text_field.dart';

void main() {
  Future<void> openSetup(
    WidgetTester tester, {
    required bool television,
  }) async {
    debugIsTelevision = television;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = television
        ? const Size(1280, 720)
        : const Size(400, 800);
    addTearDown(() {
      debugIsTelevision = false;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: EditSourceScreen(store: SourceStore(), onboarding: true),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('phone opens QR first and keeps the pasted address across tabs', (
    tester,
  ) async {
    const address =
        'https://iptv.example/playlist.m3u?playlist=full&'
        'parameter=long-address-for-the-mobile-editor-that-needs-to-wrap';
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': address};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await openSetup(tester, television: false);

    final qrTab = find.text('QR code');
    final manualTab = find.text('Add manually');
    final qrPanel = find.byType(LocalSetupPanel);
    final save = find.text('Add playlist');
    expect(qrTab, findsOneWidget);
    expect(manualTab, findsOneWidget);
    final style = tester
        .widget<SegmentedButton<bool>>(find.byType(SegmentedButton<bool>))
        .style!;
    expect(
      style.side?.resolve({WidgetState.selected, WidgetState.focused})?.color,
      AppAppearance.line,
    );
    expect(qrPanel.hitTestable(), findsOneWidget);
    expect(save, findsNothing);
    final originalQr = tester.state<State<LocalSetupPanel>>(qrPanel);

    await tester.tap(manualTab);
    await tester.pumpAndSettle();
    expect(save, findsOneWidget);
    expect(qrPanel.hitTestable(), findsNothing);
    await tester.tap(find.text('Paste'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TvTextField>(find.byType(TvTextField)).controller.text,
      address,
    );
    final editor = find.descendant(
      of: find.byType(TvTextField),
      matching: find.byType(EditableText),
    );
    expect(editor, findsOneWidget);
    final height = tester.getSize(editor).height;
    await tester.ensureVisible(editor);
    await tester.tapAt(tester.getCenter(editor));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editor).focusNode.hasFocus, isTrue);
    expect(tester.widget<EditableText>(editor).maxLines, greaterThan(1));
    expect(tester.getSize(editor).height, height);

    await tester.tap(qrTab);
    await tester.pumpAndSettle();
    expect(tester.state<State<LocalSetupPanel>>(qrPanel), same(originalQr));
    await tester.tap(manualTab);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TvTextField>(find.byType(TvTextField)).controller.text,
      address,
    );
  });

  testWidgets('phone does not preselect either first setup card', (
    tester,
  ) async {
    ProfileSetupChoice? choice;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FirstProfileSetup(
            cloudAvailable: true,
            onChoose: (value) => choice = value,
            onSkip: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(choice, isNull);
    await tester.tap(find.text('On this device'));
    expect(choice, ProfileSetupChoice.addSource);
  });

  testWidgets(
    'television still displays the remote and manual setup together',
    (tester) async {
      await openSetup(tester, television: true);

      expect(find.text('Enter with your remote'), findsOneWidget);
      expect(find.text('Add by phone'), findsOneWidget);
      expect(find.text('Add manually'), findsNothing);
    },
  );
}
