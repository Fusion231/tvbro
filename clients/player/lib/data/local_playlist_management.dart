import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../sources/m3u_source.dart';
import '../sources/source.dart';
import '../sources/source_config.dart';
import 'cloud_config.dart';
import 'cloud_crypto.dart';
import 'load_token.dart';
import 'local_profile_store.dart';
import 'local_setup.dart';
import 'source_store.dart';

const _urlFields = {
  SourceKind.m3u: 'playlistUrl',
  SourceKind.xtream: 'host',
  SourceKind.stalker: 'portal',
};

String _randomKey() =>
    base64UrlEncode(List<int>.generate(32, (_) => _random.nextInt(256)))
        .split('=')
        .first;

final _random = Random.secure();
final _keyPattern = RegExp(r'^[A-Za-z0-9_-]{43}$');

class LocalPlaylistCredentials {
  const LocalPlaylistCredentials._(
    this.token,
    this.key, [
    this.sourceIds = const {},
  ]);

  factory LocalPlaylistCredentials.generate() =>
      LocalPlaylistCredentials._(_randomKey(), _randomKey());

  final String token;
  final String key;
  final Set<String> sourceIds;

  Future<Map<String, String>?> snapshot(Iterable<SourceConfig> sources) async {
    final clear = utf8.encode(
      jsonEncode({
        'playlists': [
          for (final source in sources)
            if (sourceIds.contains(source.id))
              if (source.fields[_urlFields[source.kind]] case final String url)
                {
                  'id': source.id,
                  'kind': source.kind.name,
                  'label': source.label,
                  'url': url,
                },
        ],
      }),
    );
    if (clear.length > 128 * 1024) return null;
    final iv = List<int>.generate(12, (_) => _random.nextInt(256));
    final encrypted = await aesGcmEncrypt(
      base64Url.decode('$key='),
      iv,
      clear,
      utf8.encode('tvbro-local-management-v1/snapshot'),
    );
    return {'iv': base64.encode(iv), 'ct': base64.encode(encrypted)};
  }

  Future<Map<String, Object?>> openSubmission(
    Map<String, Object?> envelope,
  ) async {
    final clear = await aesGcmDecrypt(
      base64Url.decode('$key='),
      b64Decode(envelope['iv'] as String),
      b64Decode(envelope['ct'] as String),
      utf8.encode('tvbro-local-management-v1/submit'),
    );
    return (jsonDecode(utf8.decode(clear)) as Map).cast<String, Object?>();
  }
}

String? _origin(String value) {
  final withScheme = value.contains('://') ? value : 'http://$value';
  final uri = Uri.tryParse(withScheme);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  return uri.origin;
}

SourceConfig? localManagedPlaylistUpdate(
  Iterable<SourceConfig> sources,
  Map<String, Object?> draft,
  int revision,
) {
  if (draft['revision'] != revision || draft['url'] is! String) return null;
  final source = sources
      .where((source) => source.id == draft['id'])
      .firstOrNull;
  final field = _urlFields[source?.kind];
  if (source == null || field == null) return null;
  try {
    final updated = localSetupSource(
      {
        'kind': source.kind.name,
        'label': source.label,
        'fields': {field: draft['url']},
      },
      id: source.id,
      existing: source,
    );
    // URL-only edits must not send locally stored provider credentials to a new host.
    if (source.kind != SourceKind.m3u) {
      final origin = _origin(updated.fields[field]!);
      if (origin == null || origin != _origin(source.fields[field]!)) {
        return null;
      }
    }
    return source.copyWith(fields: updated.fields);
  } on FormatException {
    return null;
  }
}

class LocalPlaylistManagement {
  const LocalPlaylistManagement();

  static const _storage = FlutterSecureStorage();
  static String _storageKey(String profileId) =>
      'local_playlist_management_v1:$profileId';

  Future<LocalPlaylistCredentials?> read(String profileId) async {
    final raw = await _storage.read(key: _storageKey(profileId));
    if (raw == null) return null;
    try {
      final separator = raw.indexOf('.');
      final stored = raw.startsWith('{')
          ? jsonDecode(raw) as Map
          : <String, Object?>{
              if (separator >= 0) ...{
                'token': raw.substring(0, separator),
                'key': raw.substring(separator + 1),
              },
            };
      final token = stored['token'];
      final key = stored['key'];
      final sources = stored['sourceIds'];
      if (token is! String ||
          key is! String ||
          !_keyPattern.hasMatch(token) ||
          !_keyPattern.hasMatch(key)) {
        return null;
      }
      return LocalPlaylistCredentials._(
        token,
        key,
        sources is List
            ? Set.unmodifiable(sources.whereType<String>())
            : const {},
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String profileId, LocalPlaylistCredentials credentials) =>
      _storage.write(
        key: _storageKey(profileId),
        value: jsonEncode({
          'token': credentials.token,
          'key': credentials.key,
          'sourceIds': credentials.sourceIds.toList(),
        }),
      );

  Future<LocalPlaylistCredentials> addSource(
    String profileId,
    LocalPlaylistCredentials credentials,
    String sourceId,
  ) async {
    final stored = await read(profileId);
    if (stored != null && stored.token != credentials.token) {
      throw StateError('Browser access changed');
    }
    final scoped = LocalPlaylistCredentials._(
      credentials.token,
      credentials.key,
      Set.unmodifiable({
        ...?stored?.sourceIds,
        ...credentials.sourceIds,
        sourceId,
      }),
    );
    await save(profileId, scoped);
    return scoped;
  }

  Future<bool> revoke(String profileId) async {
    final credentials = await read(profileId);
    if (credentials == null) return false;
    final api = LocalSetupApi(CloudConfig.url);
    try {
      final receipt = await api.post('manage-device', {
        'token': credentials.token,
        'action': 'revoke',
      });
      if (receipt['revoked'] != true) throw const LocalSetupException(502);
    } finally {
      api.close();
    }
    await _storage.delete(key: _storageKey(profileId));
    return true;
  }

  Future<String?> sync(
    SourceStore store, {
    required bool Function() stillCurrent,
  }) async {
    if (!CloudConfig.supportsLocalSetup || !stillCurrent()) return null;
    const profiles = LocalProfileStore();
    final profileId = await profiles.activeId();
    if (profileId == null) return null;
    final credentials = await read(profileId);
    if (credentials == null) return null;
    Future<bool> ownsSourceList() async =>
        stillCurrent() &&
        await profiles.activeId() == profileId &&
        stillCurrent();
    if (!await ownsSourceList()) return null;

    final api = LocalSetupApi(CloudConfig.url);
    String? applied;
    try {
      final auth = {'token': credentials.token};
      final response = await api.post('manage-device', {
        ...auth,
        'action': 'read',
      });
      final pending = response['pending'];
      final revision = response['revision'];
      if (pending is! Map || revision is! int || !await ownsSourceList()) {
        return null;
      }
      Map<String, Object?>? draft;
      try {
        draft = await credentials.openSubmission(
          pending.cast<String, Object?>(),
        );
      } catch (_) {
        // A corrupt envelope cannot replace the last accepted URL.
      }
      if (!await ownsSourceList()) return null;
      final sources = await store.list();
      final next = draft == null
          ? null
          : localManagedPlaylistUpdate(
              sources.where(
                (source) => credentials.sourceIds.contains(source.id),
              ),
              draft,
              revision - 1,
            );
      final previous = sources
          .where((source) => source.id == next?.id)
          .firstOrNull;
      var accepted = false;
      if (next != null && previous != null) {
        final field = _urlFields[next.kind]!;
        final changed = next.fields[field] != previous.fields[field];
        // An ACK can be lost after the write; rereading it avoids importing twice.
        if (!changed || await providerHasContent(next)) {
          if (!await ownsSourceList()) return null;
          if (changed) {
            final current = await api.post('manage-device', {
              ...auth,
              'action': 'read',
            });
            if (current['revision'] != revision || current['pending'] == null) {
              return null;
            }
          }
          accepted =
              !changed ||
              await store.saveIfUnchanged(
                previous,
                next,
                stillCurrent: ownsSourceList,
              );
          if (accepted && changed) applied = next.id;
        }
      }
      if (!await ownsSourceList()) return applied;
      final snapshot = accepted
          ? await credentials.snapshot(await store.list())
          : null;
      if (!await ownsSourceList()) return applied;
      await api.post('manage-device', {
        ...auth,
        'action': 'ack',
        'revision': revision,
        'ok': accepted,
        'snapshot': ?snapshot,
      });
    } catch (_) {
      // Offline devices retry on the next foreground check.
    } finally {
      api.close();
    }
    return applied;
  }

  static Future<bool> providerHasContent(SourceConfig config) async {
    final source = config.build();
    final token = LoadToken();
    try {
      Future<bool> check() async {
        if (source is M3uSource) {
          var hasContent = false;
          await source.readCatalog(token, (batches) async {
            await for (final batch in batches) {
              if (batch.channels.isNotEmpty ||
                  batch.media.roots.values.any((items) => items.isNotEmpty)) {
                hasContent = true;
                break;
              }
            }
          });
          return hasContent;
        }
        await source.connect();
        if ((await source.channels()).isNotEmpty) return true;
        if ((await source.mediaItems(
          ContentKind.movie,
          maxPages: 1,
        )).isNotEmpty) {
          return true;
        }
        return (await source.mediaItems(
          ContentKind.series,
          maxPages: 1,
        )).isNotEmpty;
      }

      return await check().timeout(const Duration(seconds: 45));
    } catch (_) {
      return false;
    } finally {
      token.cancel();
      await source.dispose();
    }
  }
}
