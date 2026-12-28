import 'dart:io';

import '../sources/source.dart';
import 'net.dart';

final _privateTitle = RegExp(
  r'://|//|[\r\n]|\b(?:user(?:name)?|pass(?:word)?|token|access_token|auth|api_key|mac)\s*[:=]|/(?:live|series|movie|timeshift)/\S+/',
  caseSensitive: false,
);

final _polishReleaseSuffix = RegExp(
  r'(?:\s+(?:lektor|dubbing|napisy)\s+(?:pl|kino)|'
  r'\s*[\[(](?:lektor|dubbing|napisy)(?:\s+pl)?[\])]|'
  r'(?<=[)\]])\s+(?:polski(?:\s+kino)?|lektor|dubbing|napisy))+$',
  caseSensitive: false,
);

String stripPolishReleaseTag(String title) =>
    title.trim().replaceFirst(_polishReleaseSuffix, '');

bool safeMetadataTitle(String title) =>
    title.trim().isNotEmpty &&
    title.length <= 180 &&
    !_privateTitle.hasMatch(title);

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
