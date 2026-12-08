import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/data/distribution_channel.dart';
import 'package:iptvs/screens/library_home_view.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/widgets/stripe_supporter_trial.dart';
import 'package:iptvs/widgets/supporter_trial_prompt.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('Stripe trial opens the regular panel only on external channels', () {
    const panel = 'https://tvbro.online/';
    final link = stripeSupporterTrialLink(
      panel,
      DistributionChannel.githubDirect,
    )!;
    expect(link.path, '/panel/');
    expect(link.queryParameters['trial'], '1');
    expect(
      stripeSupporterTrialLink(panel, DistributionChannel.googlePlay),
      isNull,
    );
    expect(
      stripeSupporterTrialLink(panel, DistributionChannel.appStore),
      isNull,
    );
  });

  testWidgets('opens once after eligibility and can reopen from Home', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final favoritesFocus = FocusNode();
    addTearDown(favoritesFocus.dispose);
    final trialTile = find.widgetWithText(OutlinedButton, 'Try TVBro Premium');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var opened = 0;
    var eligible = false;
    var manualOffer = false;
    Future<SupporterHomeOffer?> loadOffer() async => eligible || manualOffer
        ? (
            showAutomatically: eligible,
            open: (context, {required manuallyRequested}) async {
              opened++;
              await showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Dismiss trial'),
                    ),
                  ],
                ),
              );
              return false;
            },
          )
        : null;

    Future<void> startHome() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryHomeView(
              onSelected: (_) {},
              focusNodes: const {},
              onFavoritesSelected: () {},
              favoritesFocusNode: favoritesFocus,
              header: SupporterTrialPrompt(loadOffer: loadOffer),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await startHome();
    expect(trialTile, findsNothing);
    expect(opened, 0);

    manualOffer = true;
    await startHome();
    expect(trialTile, findsOneWidget);
    expect(opened, 0);

    eligible = true;
    await startHome();
    expect(opened, 1);
    await tester.tap(find.text('Dismiss trial'));
    await tester.pumpAndSettle();

    await startHome();
    expect(opened, 1);
    final heading = find.text('What would you like to watch?');
    expect(tester.getTopLeft(trialTile).dx, tester.getTopLeft(heading).dx);
    expect(tester.getSize(trialTile).width, lessThan(450));
    await tester.tap(trialTile);
    await tester.pumpAndSettle();
    expect(opened, 2);

    eligible = false;
    await tester.tap(find.text('Dismiss trial'));
    await tester.pumpAndSettle();
    expect(trialTile, findsOneWidget);
    await tester.tap(trialTile);
    await tester.pumpAndSettle();
    expect(opened, 3);

    manualOffer = false;
    await tester.tap(find.text('Dismiss trial'));
    await tester.pumpAndSettle();
    expect(trialTile, findsNothing);

    eligible = true;
    await startHome();
    expect(trialTile, findsOneWidget);
    eligible = false;
    await tester.tap(trialTile);
    await tester.pumpAndSettle();
    expect(opened, 3);
    expect(trialTile, findsNothing);
  });

  testWidgets(
    'a prior version marking the intro as seen leaves only the tile',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'supporter_trial_intro_shown': '1',
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SupporterTrialPrompt(
              loadOffer: () async => (
                showAutomatically: true,
                open: (_, {required manuallyRequested}) async {
                  opened++;
                  return false;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(opened, 0);
      await tester.tap(find.text('Try TVBro Premium'));
      await tester.pumpAndSettle();
      expect(opened, 1);
    },
  );

  testWidgets('the TV remote can reopen Premium from the first Home tile', (
    tester,
  ) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    final live = FocusNode();
    addTearDown(live.dispose);
    final favorites = FocusNode();
    addTearDown(favorites.dispose);
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              onPressed: () {},
              icon: const Icon(Icons.settings),
            ),
          ),
          body: LibraryHomeView(
            onSelected: (_) {},
            focusNodes: {ContentKind.live: live},
            onFavoritesSelected: () {},
            favoritesFocusNode: favorites,
            header: SupporterTrialPrompt(
              loadOffer: () async => (
                showAutomatically: false,
                open: (_, {required manuallyRequested}) async {
                  opened++;
                  return false;
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(live.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(opened, 1);
  });
}
