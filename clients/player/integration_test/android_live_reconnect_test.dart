// Use a finite 8s MPEG-TS clip over adb reverse, as in android_live_buffer_handoff_test.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const fixture = String.fromEnvironment('LIVE_HANDOFF_FIXTURE_URL');
  testWidgets(
    'live video returns after the first reconnect serves unreadable data',
    (tester) async {
      expect(
        Uri.parse(fixture).host,
        isIn(['127.0.0.1', 'localhost', '10.0.2.2']),
      );
      const native = MethodChannel('iptvs/native_hdr_player');
      final bad = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      bad.listen((request) async {
        request.response.add(List.filled(16384, 0));
        await request.response.close();
      });
      addTearDown(() async {
        native.setMethodCallHandler(null);
        await native.invokeMethod<void>('close');
        await bad.close(force: true);
      });

      final resumed = Completer<void>();
      final gap = Stopwatch();
      var attempts = 0;
      var frames = 0;
      native.setMethodCallHandler((call) async {
        if (call.method == 'resolveAgain') {
          if (++attempts == 1) {
            gap.start();
            return {'url': 'http://127.0.0.1:${bad.port}/live.ts'};
          }
          gap.stop();
          return {'url': fixture};
        }
        if (call.method == 'nativeDiagnostic') {
          final note = (call.arguments as Map)['note'] as String;
          debugPrint(note);
          if (note.startsWith('native first frame')) frames++;
          if (frames == 2 &&
              !resumed.isCompleted &&
              RegExp(r'playback fps=.*rendered=\+[1-9]').hasMatch(note)) {
            resumed.complete();
          }
        }
        return null;
      });
      await native.invokeMethod<void>('open', {'url': fixture, 'isLive': true});
      await resumed.future.timeout(const Duration(seconds: 35));
      expect(attempts, 2);
      expect(gap.elapsedMilliseconds, greaterThanOrEqualTo(7500));
    },
    skip: !Platform.isAndroid || fixture.isEmpty,
  );
}
