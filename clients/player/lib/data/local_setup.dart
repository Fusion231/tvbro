import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../sources/source_config.dart';
import 'cloud_crypto.dart';
import 'net.dart';

const localSetupFields = <SourceKind, Set<String>>{
  SourceKind.m3u: {'playlistUrl', 'epgUrl', 'userAgent'},
  SourceKind.xtream: {'host', 'username', 'password'},
  SourceKind.stalker: {'portal', 'mac'},
};

final _scheme = RegExp(
  r'^([a-z][a-z0-9+.-]*):(?![0-9]+(?:/|$))',
  caseSensitive: false,
);

bool _isLocalSetupUrl(String value) {
  final scheme = _scheme.firstMatch(value)?.group(1)?.toLowerCase();
  if (scheme != null && scheme != 'http' && scheme != 'https') return false;
  return looksLikeValidUrl(value, requireScheme: scheme != null);
}

Uri localSetupLink(
  String panel, {
  String? id,
  String? invite,
  String? publicKey,
  required String language,
}) => Uri.parse(panel).replace(
  path: '/setup/',
  queryParameters: {'lang': language},
  fragment: id == null
      ? null
      : Uri(queryParameters: {'id': id, 'invite': invite, 'key': publicKey})
            .query,
);

Future<Map<String, String>> sealLocalSetup(
  Map<String, Object?> data,
  List<int> shared,
  String id,
  String direction,
) async {
  final aad = utf8.encode('tvbro-local-setup-v1/$id/$direction');
  final key = await hkdfSha256(shared, const [], aad, 32);
  final random = Random.secure();
  final iv = List<int>.generate(12, (_) => random.nextInt(256));
  final ciphertext = await aesGcmEncrypt(
    key,
    iv,
    utf8.encode(jsonEncode(data)),
    aad,
  );
  return {'iv': base64.encode(iv), 'ct': base64.encode(ciphertext)};
}

Future<Map<String, Object?>> openLocalSetup(
  Map<String, Object?> envelope,
  List<int> shared,
  String id,
  String direction,
) async {
  final aad = utf8.encode('tvbro-local-setup-v1/$id/$direction');
  final key = await hkdfSha256(shared, const [], aad, 32);
  final data = await aesGcmDecrypt(
    key,
    b64Decode(envelope['iv'] as String),
    b64Decode(envelope['ct'] as String),
    aad,
  );
  return (jsonDecode(utf8.decode(data)) as Map).cast<String, Object?>();
}

Map<String, Object?> localSetupSnapshot(SourceConfig source) => {
  'kind': source.kind.name,
  'label': source.label,
  'fields': {
    for (final entry in source.fields.entries)
      if (localSetupFields[source.kind]!.contains(entry.key))
        entry.key: entry.value,
  },
};

/// A session-scoped list whose refs reveal no stored source or profile ID.
class LocalSetupPlaylists {
  LocalSetupPlaylists._(this._sources, this.snapshot);

  final Map<String, SourceConfig> _sources;
  final Map<String, Object?> snapshot;

  static LocalSetupPlaylists? tryCreate(List<SourceConfig> sources) {
    if (sources.isEmpty) return null;
    final byRef = {
      for (final (index, source) in sources.indexed) '$index': source,
    };
    final snapshot = <String, Object?>{
      ...localSetupSnapshot(sources.first),
      'playlists': [
        for (final entry in byRef.entries)
          {'ref': entry.key, ...localSetupSnapshot(entry.value)},
      ],
    };
    // Leave space for the optional management key inside the relay's 128 KiB limit.
    if (utf8.encode(jsonEncode(snapshot)).length > 128 * 1024 - 100) {
      return null;
    }
    return LocalSetupPlaylists._(byRef, snapshot);
  }

  SourceConfig sourceFor(Map<String, Object?> submission) {
    if (!submission.containsKey('sourceRef')) return _sources.values.first;
    final original = _sources[submission['sourceRef']];
    if (original == null) throw const FormatException('Unknown playlist');
    return original;
  }
}

/// Presence of a valid ID in secure storage records consent on this device.
class LocalSetupStats {
  const LocalSetupStats();

  static const _storage = FlutterSecureStorage();
  static const _key = 'local_setup_stats_installation_id';
  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{43}$');

  Future<String?> installationId() async {
    try {
      final value = await _storage.read(key: _key);
      return value != null && _idPattern.hasMatch(value) ? value : null;
    } on Exception {
      return null;
    }
  }

  Future<void> setEnabled(bool enabled) async {
    if (!enabled) {
      await _storage.delete(key: _key);
      return;
    }
    if (await installationId() != null) return;
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    await _storage.write(
      key: _key,
      value: base64UrlEncode(bytes).split('=').first,
    );
  }
}

SourceConfig localSetupSource(
  Map<String, Object?> data, {
  required String id,
  SourceConfig? existing,
}) {
  final kind = localSetupFields.keys
      .where((k) => k.name == data['kind'])
      .firstOrNull;
  final fields = data['fields'];
  final label = data['label'] ?? '';
  if (kind == null ||
      (existing != null && kind != existing.kind) ||
      fields is! Map ||
      label is! String ||
      label.length > 1024) {
    throw const FormatException('Invalid playlist');
  }
  final allowed = localSetupFields[kind]!;
  final merged = {...?existing?.fields};
  for (final entry in fields.entries) {
    final key = entry.key;
    final value = entry.value;
    if (!allowed.contains(key) ||
        value is! String ||
        value.contains(RegExp(r'[\x00-\x1f\x7f]')) ||
        value.length > (key == 'userAgent' ? 512 : 4096)) {
      throw const FormatException('Invalid playlist fields');
    }
    merged[key as String] = value.trim();
  }
  for (final field in allowed) {
    final value = merged[field] ?? '';
    if (value.isEmpty && (field == 'epgUrl' || field == 'userAgent')) continue;
    if (value.isEmpty ||
        (const {'host', 'portal', 'playlistUrl', 'epgUrl'}.contains(field) &&
            !_isLocalSetupUrl(value))) {
      throw const FormatException('Invalid playlist fields');
    }
  }
  return SourceConfig(
    id: existing?.id ?? id,
    kind: kind,
    label: label.trim().isEmpty ? kind.name : label.trim(),
    fields: merged,
    settings: existing?.settings ?? const {},
  );
}

class LocalSetupException implements Exception {
  const LocalSetupException(this.status);
  final int status;
}

/// Owns the requests for a single on-screen session.
class LocalSetupApi {
  LocalSetupApi(String url) : _base = Uri.parse(url);

  final Uri _base;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5);

  Future<Map<String, Object?>> post(
    String action,
    Map<String, Object?> body,
  ) async {
    if (_base.scheme != 'https') throw const LocalSetupException(400);
    final uri = _base.replace(path: '/local-setup/v1/$action');
    final request = await _client
        .postUrl(uri)
        .timeout(const Duration(seconds: 6));
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close().timeout(
      const Duration(seconds: 24),
      onTimeout: () {
        request.abort();
        throw const LocalSetupException(503);
      },
    );
    if (response.statusCode != 200 && response.statusCode != 201) {
      await response.drain<void>().timeout(const Duration(seconds: 3));
      throw LocalSetupException(response.statusCode);
    }
    final output = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 5))) {
      if (output.length + chunk.length > 192 * 1024) {
        throw const FormatException('Invalid setup response');
      }
      output.add(chunk);
    }
    return (jsonDecode(utf8.decode(output.takeBytes())) as Map)
        .cast<String, Object?>();
  }

  void close() => _client.close(force: true);
}
