import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/downloads/vod_platform.dart';
import 'package:iptvs/l10n/app_language.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('iptvs/vod_downloads');

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    onPauseVodDownload = null;
    onOpenVodDownloads = null;
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'Android notification shows actual progress and routes its actions',
    (tester) async {
      final events = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        events.add(call);
        return null;
      });
      await startVodBackground();
      String? paused;
      var opened = false;
      onPauseVodDownload = (id) => paused = id;
      onOpenVodDownloads = () => opened = true;
      await updateVodBackground(
        id: 'one',
        title: 'Movie',
        amount: '2 MB / 8 MB',
        percent: 25,
        bytesPerSecond: 1048576,
        remainingBytes: 6291456,
      );
      expect(events.last.method, 'progress');
      final data = events.last.arguments as Map;
      expect(data['title'], 'Movie');
      expect(data['percent'], 25);
      expect(data['amount'], '2 MB / 8 MB');
      expect(data['estimate'], contains('1 MB/s'));
      expect(data['estimate'], contains('6 s'));
      await updateVodBackground(id: 'two', title: 'Show', amount: '2 MB');
      expect(events.last.arguments['percent'], isNull);
      expect(events.last.arguments['estimate'], isNull);
      for (final call in const [
        MethodCall('pause', 'one'),
        MethodCall('openDownloads'),
      ]) {
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(call),
          null,
        );
      }
      expect(paused, 'one');
      expect(opened, isTrue);
    },
  );

  testWidgets('Wi-Fi reports the active route and changes until cancelled', (
    tester,
  ) async {
    final watching = <bool>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'watchWifi');
      watching.add(call.arguments as bool);
      return true;
    });
    final states = <bool>[];
    final subscription = vodWifi.listen(states.add);
    await tester.pump();
    expect(states, [true]);

    for (final route in [true, false, true, null]) {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('wifiChanged', route)),
        null,
      );
      await tester.pump();
    }
    expect(states, [true, false, true, false]);
    await subscription.cancel();
    expect(watching, [true, false]);
  });

  test('unavailable network status never authorizes Wi-Fi only', () async {
    expect(await vodWifi.first, isFalse);
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'unavailable');
    });
    expect(await vodWifi.first, isFalse);
  });

  testWidgets('a late initial response cannot undo Wi-Fi loss', (tester) async {
    final initial = Completer<bool>();
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.arguments == true ? initial.future : false,
    );
    final states = <bool>[];
    final subscription = vodWifi.listen(states.add);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('wifiChanged', false)),
      null,
    );
    initial.complete(true);
    await tester.pump();
    await subscription.cancel();
    expect(states, [false]);
  });

  test(
    'Android starts and stops download protection in the app language',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final language = AppLanguageController.instance;
      final original = language.language;
      addTearDown(() => language.preview(original));
      final calls = <(String, Object?)>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add((call.method, call.arguments));
        return null;
      });
      language.preview(AppLanguage.polish);
      await startVodBackground();
      await stopVodBackground();
      language.preview(AppLanguage.english);
      await startVodBackground();
      await stopVodBackground();
      expect(calls, [
        ('start', 'pl'),
        ('stop', null),
        ('start', 'en'),
        ('stop', null),
      ]);
    },
  );

  test('Android reports foreground launch failures to the queue', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'start_failed');
    });
    await expectLater(startVodBackground(), throwsA(isA<PlatformException>()));
  });

  testWidgets('a missing Android start acknowledgement releases the service', (
    tester,
  ) async {
    final pending = Completer<void>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'start') await pending.future;
      return null;
    });
    final failure = expectLater(
      startVodBackground(),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'start_failed'),
      ),
    );
    await tester.pump(const Duration(seconds: 8));
    pending.complete();
    await failure;
    expect(calls, ['start', 'stop']);
  });

  testWidgets('Android timeout is independent of Wi-Fi changes', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (_) async => true);
    final states = <bool>[];
    final subscription = vodWifi.listen(states.add);
    var timeouts = 0;
    onVodBackgroundTimeout = () => timeouts++;
    addTearDown(() => onVodBackgroundTimeout = null);
    await startVodBackground();
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('backgroundTimeout')),
      null,
    );
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('wifiChanged', false)),
      null,
    );
    await tester.pump();
    await subscription.cancel();
    expect(timeouts, 1);
    expect(states, [true, false]);
  });

  test('Windows transfers run without an Android service', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await startVodBackground();
    await stopVodBackground();
  });
}
