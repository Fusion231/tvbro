import 'dart:io';

import '../sources/source.dart';
import 'net.dart';
import 'provider_request_gate.dart';

Future<({int status, List<int> bytes})> readMetadataResponse(
  Uri uri,
  HttpOperation operation,
  Future<HttpClientResponse> Function() send, {
  ProviderRequestGate? requestGate,
}) {
  final gate = requestGate ?? ProviderRequestGate.instance;
  Future<({int status, List<int> bytes})> read() async {
    final response = await send();
    gate.recordResponse(
      uri,
      response.statusCode,
      retryAfter: response.headers.value(HttpHeaders.retryAfterHeader),
      pauseOnAuthenticationFailure: false,
    );
    try {
      gate.check(uri);
    } on ProviderRequestBlocked {
      try {
        await gate.flushCooldowns();
      } catch (_) {
        // The current process still observes the cooldown.
      }
      try {
        await response.take(0).drain<void>();
      } catch (_) {
        // The rejected body does not change the provider's cooldown.
      }
      rethrow;
    }
    return (
      status: response.statusCode,
      bytes: await operation.readBytes(response),
    );
  }
  // The browser transport admits each HTTP hop itself.
  return const bool.fromEnvironment('dart.library.js_interop')
      ? read()
      : gate.run(uri, read, timeout: operation.remaining);
}

abstract class MetadataProvider {
  String get provider;
  String get authMode;
  bool get ratingsOnly => false;

  Future<ExternalMetadata?> search(MediaItem item);

  Future<ExternalMetadata?> seasonMetadata(
    MediaItem series,
    MediaItem season,
  ) async => null;

  Future<ExternalMetadata?> episodeMetadata(
    MediaItem season,
    MediaItem episode,
  ) async => null;

  void close();
}
