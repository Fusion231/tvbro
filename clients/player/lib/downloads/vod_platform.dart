import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/net.dart' show formatBytes;
import '../l10n/app_localizations.dart';

const _channel = MethodChannel('iptvs/vod_downloads');

String formatVodBytes(int bytes) =>
    AppLanguageController.instance.language == AppLanguage.polish
    ? formatBytes(bytes).replaceFirst('.', ',')
    : formatBytes(bytes);

void Function()? onVodBackgroundTimeout;
void Function(String)? onPauseVodDownload;
void Function()? onOpenVodDownloads;
void Function(bool)? _wifiChanged;

Future<void> _handlePlatformCall(MethodCall call) async {
  switch (call.method) {
    case 'wifiChanged':
      _wifiChanged?.call(call.arguments == true);
    case 'backgroundTimeout':
      onVodBackgroundTimeout?.call();
    case 'pause':
      if (call.arguments case final String id) onPauseVodDownload?.call(id);
    case 'openDownloads':
      onOpenVodDownloads?.call();
  }
}

Future<bool> _watchWifi(bool enabled) async {
  try {
    return await _channel.invokeMethod<Object>('watchWifi', enabled) == true;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

Stream<bool> get vodWifi {
  late final StreamController<bool> wifi;
  wifi = StreamController<bool>(
    onListen: () async {
      var changed = false;
      _channel.setMethodCallHandler(_handlePlatformCall);
      _wifiChanged = (connected) {
        changed = true;
        wifi.add(connected);
      };
      final current = await _watchWifi(true);
      if (!changed && wifi.hasListener) wifi.add(current);
    },
    onCancel: () async {
      _wifiChanged = null;
      await _watchWifi(false);
    },
  );
  return wifi.stream.distinct();
}

Future<void> startVodBackground() async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    _channel.setMethodCallHandler(_handlePlatformCall);
    await _channel
        .invokeMethod<void>(
          'start',
          AppLanguageController.instance.language.code,
        )
        .timeout(
          const Duration(seconds: 7),
          onTimeout: () {
            unawaited(stopVodBackground().catchError((Object _) {}));
            throw PlatformException(code: 'start_failed');
          },
        );
  }
}

Future<void> updateVodBackground({
  required String id,
  required String title,
  required String amount,
  int? percent,
  int? bytesPerSecond,
  int? remainingBytes,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  String? estimate;
  if (bytesPerSecond != null && bytesPerSecond > 0) {
    estimate = '${formatVodBytes(bytesPerSecond)}/s';
    if (remainingBytes != null && remainingBytes > 0) {
      final seconds = (remainingBytes / bytesPerSecond).ceil();
      final time = [
        if (seconds >= 60) '${seconds ~/ 60} min',
        if (seconds % 60 != 0) '${seconds % 60} s',
      ].join(' ');
      estimate += '  ·  ${tr('{time} left', {'time': time})}';
    }
  }
  // Notification updates are best-effort, the transfer owns the service.
  try {
    await _channel.invokeMethod<void>('progress', {
      'id': id,
      'title': title,
      'amount': amount,
      'percent': percent,
      'estimate': estimate,
    });
  } on PlatformException {
    return;
  } on MissingPluginException {
    return;
  }
}

Future<void> stopVodBackground() async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    await _channel.invokeMethod<void>('stop');
  }
}
