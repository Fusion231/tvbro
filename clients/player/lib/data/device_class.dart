import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, visibleForTesting;
import 'package:flutter/services.dart';

import 'diagnostics_log.dart';

/// Whether this device is a **television** (Android leanback / `UI_MODE_TYPE_
/// TELEVISION` or Tizen TV profile), as opposed to a phone, tablet or desktop.
///
/// Read synchronously by layout decisions, so it is resolved once during boot
/// ([detectDeviceClass]) rather than awaited per build. It cannot change for
/// the life of the process: a TV does not become a phone.
bool get isTelevision => _isTelevision;
bool _isTelevision = false;
bool get isLowRamDevice => _isLowRamDevice;
bool _isLowRamDevice = false;

/// An Android or iOS phone or tablet, with Android TV excluded.
bool get isMobileDevice =>
    !isTelevision &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Overrides the detected value for tests. Restore it in a `tearDown` — this is
/// process-global by design, so a leaked `true` makes every later widget test
/// silently render the ten-foot layout.
@visibleForTesting
set debugIsTelevision(bool value) => _isTelevision = value;

/// Resolves [isTelevision] from the platform. Call once, before the first
/// frame; safe to call again (idempotent).
///
/// Fails **closed to `false`**: an unanswered channel (a platform with no
/// handler, a test binding, an engine still starting) leaves the ordinary
/// width-based layout rules in charge, which is the behaviour every non-TV
/// device wants anyway.
///
/// Bounded, because this is awaited **before `runApp`** — a platform call that
/// never answers there is not a degraded layout, it is an app that never
/// starts. The native side is a synchronous property read, so the timeout
/// should be unreachable; it exists so that being wrong about that costs a
/// phone layout instead of a boot.
const Duration _detectTimeout = Duration(seconds: 2);

/// Tizen's Linux runtime identifies the application API and device profile.
bool isTizenTelevisionEnvironment({
  required String operatingSystem,
  required Map<String, String> environment,
}) {
  if (operatingSystem != 'linux' || environment['ELM_PROFILE'] != 'tv') {
    return false;
  }
  final apiVersion = environment['TIZEN_API_VERSION'];
  return apiVersion != null && RegExp(r'^[1-9]\d*\.\d+$').hasMatch(apiVersion);
}

Future<void> detectDeviceClass() async {
  if (isTizenTelevisionEnvironment(
    operatingSystem: Platform.operatingSystem,
    environment: Platform.environment,
  )) {
    _isTelevision = true;
    DiagnosticsLog.instance.addAndPrint(
      'library',
      'device class television=$isTelevision',
    );
    return;
  }
  if (defaultTargetPlatform != TargetPlatform.android) return;
  try {
    final device = await const MethodChannel('iptvs/device')
        .invokeMapMethod<String, bool>('deviceClass')
        .timeout(_detectTimeout);
    _isTelevision = device?['television'] ?? false;
    _isLowRamDevice = device?['lowRam'] ?? false;
  } catch (error) {
    _isTelevision = false;
    _isLowRamDevice = false;
    DiagnosticsLog.instance.addAndPrint(
      'library',
      'device class unavailable: ${error.runtimeType}',
    );
    return;
  }
  DiagnosticsLog.instance.addAndPrint(
    'library',
    'device class television=$isTelevision lowRam=$isLowRamDevice',
  );
}
