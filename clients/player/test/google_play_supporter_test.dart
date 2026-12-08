import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/widgets/google_play_supporter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  const preferences = MethodChannel('plugins.flutter.io/shared_preferences');
  const billing = MethodChannel('iptvs/google_play_supporter');
  const product = 'tvbro_supporter';
  late HttpOverrides? previousHttpOverrides;
  late HttpServer server;
  late Map<String, Object> status;
  late List<String> requests;
  late List<MethodCall> billingCalls;
  late Object? Function(MethodCall) handleBilling;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path == '/auth/v1/logout') {
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
        return;
      }
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      final action = body['action'] as String;
      requests.add(action);
      request.response
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(switch (action) {
            'status' => status,
            'prepare' => {'checkout_id': 'checkout', 'account_id': 'account'},
            'cancel' => <String, Object>{},
            _ => throw StateError('Unexpected billing action: $action'),
          }),
        );
      await request.response.close();
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          preferences,
          (call) async => call.method == 'getAll' ? <String, Object>{} : true,
        );
    await Supabase.initialize(
      url: 'http://127.0.0.1:${server.port}',
      publishableKey: 'test',
      authOptions: const FlutterAuthClientOptions(
        persistSession: false,
        autoRefreshToken: false,
        detectSessionInUri: false,
      ),
    );
  });
  tearDownAll(() async {
    await Supabase.instance.dispose();
    await server.close(force: true);
    HttpOverrides.global = previousHttpOverrides;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(preferences, null);
  });

  setUp(() async {
    final auth = Supabase.instance.client.auth;
    if (auth.currentSession != null) {
      await auth.signOut(scope: SignOutScope.local);
    }
    status = {
      'product_id': product,
      'can_purchase': true,
      'play_managed': false,
    };
    requests = [];
    billingCalls = [];
    handleBilling = (call) =>
        throw StateError('Unexpected call: ${call.method}');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(billing, (call) async {
          billingCalls.add(call);
          return handleBilling(call);
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(billing, null);
  });

  Future<void> pairDevice() async {
    String encode(Map<String, Object> value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    final token =
        '${encode({'alg': 'HS256', 'typ': 'JWT'})}.'
        '${encode({'sub': 'device', 'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600})}.test';
    await Supabase.instance.client.auth.recoverSession(
      jsonEncode({
        'access_token': token,
        'token_type': 'bearer',
        'user': {'id': 'device', 'aud': 'authenticated', 'is_anonymous': true},
      }),
    );
  }

  Future<void> openTrial(
    WidgetTester tester, {
    bool showSplitScreen = false,
    Size size = const Size(360, 640),
    VoidCallback? onTrialUnavailable,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showGooglePlaySupporterTrial(
                context,
                offer: (
                  productId: product,
                  plans: [
                    (
                      id: 'annual-5',
                      price: '79,00 zł',
                      devices: 5,
                      trialPrice: '0 zł',
                      currency: 'PLN',
                    ),
                    (
                      id: 'annual-10',
                      price: '149,00 zł',
                      devices: 10,
                      trialPrice: '0 zł',
                      currency: 'PLN',
                    ),
                  ],
                ),
                showSplitScreen: showSplitScreen,
                onTrialUnavailable: onTrialUnavailable,
              ),
              child: const Text('Open trial'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open trial'));
    await tester.pumpAndSettle();
  }

  testWidgets('TV preview rotation keeps focus on its checkout button', (
    tester,
  ) async {
    debugIsTelevision = true;
    addTearDown(() => debugIsTelevision = false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await openTrial(tester, size: const Size(960, 540), showSplitScreen: true);

    expect(find.text('TVBro Premium'), findsOneWidget);
    expect(find.text('7-day free trial'), findsOneWidget);
    final checkout = find.widgetWithText(FilledButton, 'Start free trial');
    final focus = FocusManager.instance.primaryFocus;
    expect(
      focus?.context?.findAncestorWidgetOfExactType<FilledButton>(),
      tester.widget<FilledButton>(checkout),
    );
    expect(
      find.text(
        'Your progress follows you to another device on the same profile.',
      ),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 5));
    expect(
      find.text('Playback starts from your saved position.'),
      findsOneWidget,
    );
    expect(FocusManager.instance.primaryFocus, focus);
    expect(billingCalls, isEmpty);

    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Schedule recurring recordings'));
    await tester.pump(const Duration(seconds: 4));
    expect(
      find.text(
        'Set the schedule once. TVBro records the program on the days you choose.',
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.text('Watch two broadcasts at once and choose which one you hear.'),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('reduced motion leaves the selected preview in place', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await openTrial(tester, size: const Size(960, 540));
    await tester.pump(const Duration(seconds: 10));
    expect(
      find.text(
        'Your progress follows you to another device on the same profile.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Schedule recurring recordings'));
    await tester.pump(const Duration(seconds: 10));
    expect(
      find.text(
        'Set the schedule once. TVBro records the program on the days you choose.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('an unpaired device can open account setup before checkout', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    bool? accessRefreshed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                accessRefreshed = await showGooglePlaySupporter(
                  context,
                  onPairAccount: () async {
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (context) => Scaffold(
                          body: TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Finish account setup'),
                          ),
                        ),
                      ),
                    );
                    return false;
                  },
                );
              },
              child: const Text('Open purchase options'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open purchase options'));
    await tester.pumpAndSettle();
    expect(find.text('Buy with Google Play'), findsNothing);
    expect(find.text('Finish account setup'), findsNothing);

    final pair = find.text('Connect email account');
    expect(pair, findsOneWidget);
    final pairButton = find.ancestor(
      of: pair,
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    );
    expect(tester.getSize(pairButton).width, greaterThan(240));
    expect(
      tester.getTopLeft(pair).dy,
      lessThan(tester.getTopLeft(find.text('Close')).dy),
    );
    await tester.tap(pair);
    await tester.pumpAndSettle();
    expect(find.text('Finish account setup'), findsOneWidget);
    expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);

    await tester.tap(find.text('Finish account setup'));
    await tester.pumpAndSettle();
    expect(find.text('Open purchase options'), findsOneWidget);
    expect(accessRefreshed, isFalse);
  });

  test(
    'an existing account subscription prevents the Play trial lookup',
    () async {
      await pairDevice();
      status['can_purchase'] = false;

      expect(await loadGooglePlaySupporterTrial(), isNull);
      expect(requests, ['status']);
      expect(billingCalls, isEmpty);
    },
  );

  testWidgets('a verified email resumes the purchase options without buying', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showGooglePlaySupporter(
                context,
                onPairAccount: () async => true,
              ),
              child: const Text('Open purchase options'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open purchase options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connect email account'));
    await tester.pumpAndSettle();
    expect(find.text('TVBro Premium in Google Play'), findsOneWidget);
    expect(find.text('Connect email account'), findsNothing);
    expect(requests, isNot(contains('prepare')));
    expect(billingCalls, isEmpty);
  });

  test(
    'only valid eligible Play trial plans are displayed in device order',
    () async {
      await pairDevice();
      handleBilling = (_) => [
        {
          'id': 'annual-25',
          'price': '309,00 zł',
          'trialPrice': '0 zł',
          'currency': 'PLN',
        },
        {
          'id': 'annual-10',
          'price': '149,00 zł',
          'trialPrice': '0 zł',
          'currency': 'PLN',
        },
        {
          'id': 'annual-30',
          'price': '359,00 zł',
          'trialPrice': '0 zł',
          'currency': 'PLN',
        },
        {
          'id': 'annual-05',
          'price': '79,00 zł',
          'trialPrice': '0 zł',
          'currency': 'PLN',
        },
        {
          'id': 'annual-15',
          'price': '',
          'trialPrice': '0 zł',
          'currency': 'PLN',
        },
      ];

      final offer = await loadGooglePlaySupporterTrial();
      expect(offer?.productId, product);
      expect(offer?.plans.map((plan) => plan.devices), [10, 25]);
      expect(offer?.plans.first.price, '149,00 zł');
      expect(billingCalls.single.method, 'trialPlans');
      expect(billingCalls.single.arguments, {'product': product});
    },
  );

  testWidgets(
    'trial selection updates the post-trial price and can be dismissed',
    (tester) async {
      await openTrial(tester);
      expect(find.text('7-day free trial'), findsOneWidget);
      expect(
        find.textContaining('79,00 zł/year').hitTestable(),
        findsOneWidget,
      );
      expect(find.text('Watch two channels at once'), findsNothing);
      expect(find.byTooltip('Close').hitTestable(), findsOneWidget);
      final refresh = find.widgetWithText(OutlinedButton, 'Refresh access');
      final close = find.widgetWithText(OutlinedButton, 'Close');
      expect(tester.getRect(refresh).top, tester.getRect(close).top);
      expect(tester.getSize(refresh).width, tester.getSize(close).width);
      expect(
        tester.getTopLeft(close).dx,
        greaterThan(tester.getTopLeft(refresh).dx),
      );

      await tester.ensureVisible(find.text('10'));
      await tester.tap(find.text('10'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('149,00 zł/year').hitTestable(),
        findsOneWidget,
      );
      expect(find.textContaining('79,00 zł/year'), findsNothing);

      handleBilling = (_) => <Map<String, Object>>[];
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(
        find.text('No Google Play purchase was found on this account.'),
        findsOneWidget,
      );
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.text('7-day free trial'), findsNothing);
      expect(billingCalls.map((call) => call.method), ['purchases']);
    },
  );

  testWidgets(
    'an offer that disappears at checkout never starts a paid purchase',
    (tester) async {
      await tester.runAsync(pairDevice);
      handleBilling = (_) => throw PlatformException(code: 'trial_unavailable');
      var offerUnavailable = false;
      await openTrial(
        tester,
        showSplitScreen: true,
        onTrialUnavailable: () => offerUnavailable = true,
      );
      expect(find.text('Watch two channels at once'), findsOneWidget);
      await tester.ensureVisible(find.text('10'));
      await tester.tap(find.text('10'));
      await tester.pumpAndSettle();

      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Start free trial').hitTestable(),
      );
      await tester.runAsync(button.onPressed! as Future<void> Function());
      await tester.pumpAndSettle();

      expect(billingCalls.single.method, 'buyTrial');
      expect(billingCalls.single.arguments, {
        'product': product,
        'plan': 'annual-10',
        'price': '149,00 zł',
        'account': 'account',
        'checkout': 'checkout',
      });
      expect(requests, ['prepare', 'cancel']);
      expect(offerUnavailable, isTrue);
      expect(
        find.text('The free trial is currently unavailable.'),
        findsOneWidget,
      );
      expect(find.text('Buy with Google Play'), findsNothing);
      expect(find.text('Start free trial'), findsNothing);
    },
  );
}
