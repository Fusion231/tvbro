import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/screens/profile_setup_screen.dart';

void main() {
  testWidgets('cloud download is prominent and returns its own choice', (
    tester,
  ) async {
    ProfileSetupChoice? choice;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfileSetupChoices(
            cloudAvailable: true,
            onChoose: (value) => choice = value,
          ),
        ),
      ),
    );
    expect(
      find.widgetWithText(FilledButton, 'Download from cloud'),
      findsOneWidget,
    );
    await tester.tap(find.text('Download from cloud'));
    expect(choice, ProfileSetupChoice.cloud);
    expect(find.text('Add an IPTV source'), findsOneWidget);
    expect(find.text('Try Demo streams'), findsOneWidget);
  });

  testWidgets('new profile shows only the same two choices as first start', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(home: ProfileSetupScreen(cloudAvailable: true)),
    );

    expect(
      find.widgetWithText(OutlinedButton, 'On this device'),
      findsOneWidget,
    );
    expect(
      find.widgetWithText(OutlinedButton, 'From a cloud account'),
      findsOneWidget,
    );
    expect(find.byType(OutlinedButton), findsNWidgets(2));
    expect(find.text('Try Demo streams'), findsNothing);
    expect(find.text('Skip'), findsNothing);
    expect(find.text('Add an IPTV source'), findsNothing);
  });

  testWidgets('local setup without cloud works with a D-pad', (tester) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    ProfileSetupChoice? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () async {
                result = await Navigator.of(context).push<ProfileSetupChoice>(
                  MaterialPageRoute(
                    builder: (_) => const ProfileSetupScreen(
                      cloudAvailable: false,
                    ),
                  ),
                );
              },
              child: const Text('Open setup'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open setup'));
    await tester.pumpAndSettle();

    expect(find.text('On this TV'), findsOneWidget);
    expect(find.text('From a cloud account'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(result, ProfileSetupChoice.addSource);
  });

  testWidgets('first TV setup takes focus from its host route', (tester) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    final stage = ValueNotifier(0);
    addTearDown(stage.dispose);
    ProfileSetupChoice? choice;
    await tester.pumpWidget(
      MaterialApp(
        home: Focus(
          autofocus: true,
          skipTraversal: true,
          child: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: stage,
              builder: (context, stage, _) => stage != 0
                  ? FirstProfileSetup(
                      cloudAvailable: true,
                      onChoose: (value) => choice = value,
                    )
                  : const CircularProgressIndicator(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    stage.value = 1;
    await tester.pumpAndSettle();
    expect(find.text('On this TV'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(choice, ProfileSetupChoice.addSource);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    stage.value = 2;
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);

    expect(choice, ProfileSetupChoice.cloud);
  });

  testWidgets('cloud setup is reachable with a D-pad on a wide TV', (
    tester,
  ) async {
    debugIsTelevision = true;
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      debugIsTelevision = false;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    ProfileSetupChoice? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<ProfileSetupChoice>(
                  MaterialPageRoute(
                    builder: (_) => const ProfileSetupScreen(
                      cloudAvailable: true,
                    ),
                  ),
                );
              },
              child: const Text('Open setup'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open setup'));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(result, ProfileSetupChoice.cloud);
  });

  for (final size in const [
    Size(320, 568),
    Size(360, 800),
    Size(640, 360),
    Size(960, 540),
    Size(1920, 1080),
  ]) {
    for (final textScale in const [1.0, 1.5, 2.0]) {
      testWidgets(
        'setup choices fit or scroll at ${size.width}x${size.height} with text scale $textScale',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!,
              ),
              home: Scaffold(
                body: SafeArea(
                  child: ProfileSetupChoices(
                    profileName: 'Test profile',
                    cloudAvailable: true,
                    onChoose: (_) {},
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.text('Set up Test profile'), findsOneWidget);
          expect(find.text('Add an IPTV source'), findsOneWidget);
          expect(find.text('Try Demo streams'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
