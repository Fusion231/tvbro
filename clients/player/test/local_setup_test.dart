import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:iptvs/data/cloud_crypto.dart';
import 'package:iptvs/data/local_playlist_management.dart';
import 'package:iptvs/data/local_setup.dart';
import 'package:iptvs/sources/source_config.dart';

const id = '7c0823f7-c153-4d82-a348-62fce2b90e84';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'management keeps independent credentials and encrypts the saved URL only',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      const management = LocalPlaylistManagement();
      final credentials = LocalPlaylistCredentials.generate();
      expect(await management.read('first-profile'), isNull);
      await management.save('first-profile', credentials);
      final saved = (await management.read('first-profile'))!;
      expect(saved.token, credentials.token);
      expect(saved.key, credentials.key);
      expect(saved.key, isNot(saved.token));
      expect(await management.read('other-profile'), isNull);
      const source = SourceConfig(
        id: id,
        kind: SourceKind.xtream,
        label: 'Provider',
        fields: {
          'host': 'https://provider.test/setup?access=abcdef',
          'username': 'person',
          'password': 'private_password',
        },
      );
      final scoped = await management.addSource(
        'first-profile',
        saved,
        source.id,
      );
      expect((await management.read('first-profile'))?.sourceIds, {source.id});
      final snapshot = (await scoped.snapshot([
        source,
        source.copyWith(
          id: 'manual-source',
          fields: {'host': 'https://manual.test'},
        ),
      ]))!;
      expect(jsonEncode(snapshot), isNot(contains('provider.test')));
      final decrypted = await aesGcmDecrypt(
        base64Url.decode('${saved.key}='),
        b64Decode(snapshot['iv']!),
        b64Decode(snapshot['ct']!),
        utf8.encode('tvbro-local-management-v1/snapshot'),
      );
      expect(jsonDecode(utf8.decode(decrypted)), {
        'playlists': [
          {
            'id': id,
            'kind': 'xtream',
            'label': 'Provider',
            'url': source.fields['host'],
          },
        ],
      });
    },
  );

  test('browser edits only the chosen URL at the matching revision', () {
    const source = SourceConfig(
      id: id,
      kind: SourceKind.xtream,
      label: 'Original profile',
      fields: {
        'host': 'https://provider.test/old',
        'username': 'me',
        'password': 'secret',
      },
      settings: {'epgOffsetMinutes': 30},
    );
    final change = {
      'id': id,
      'url': 'https://provider.test/new',
      'revision': 7,
    };
    final updated = localManagedPlaylistUpdate([source], change, 7)!;
    expect(updated.label, source.label);
    expect(updated.settings, source.settings);
    expect(updated.fields, {
      ...source.fields,
      'host': 'https://provider.test/new',
    });
    expect(localManagedPlaylistUpdate([source], change, 8), isNull);
    expect(
      localManagedPlaylistUpdate([source], {...change, 'id': 'wrong'}, 7),
      isNull,
    );
    expect(
      localManagedPlaylistUpdate(
        [source],
        {...change, 'url': 'ftp://provider.test/new'},
        7,
      ),
      isNull,
    );
    expect(
      localManagedPlaylistUpdate(
        [source],
        {...change, 'url': 'https://other.test/new'},
        7,
      ),
      isNull,
    );
  });

  test(
    'a playlist roster over the relay size limit falls back to one source',
    () {
      final sources = [
        for (var index = 0; index < 64; index++)
          SourceConfig(
            id: '$index',
            kind: SourceKind.m3u,
            label: 'Playlist $index',
            fields: {
              'playlistUrl':
                  'https://example.test/playlist?token=${'a' * 2048}',
            },
          ),
      ];
      expect(LocalSetupPlaylists.tryCreate(sources), isNull);
      expect(LocalSetupPlaylists.tryCreate([sources.first]), isNotNull);
    },
  );

  test(
    'QR pins the device key without putting the invitation in the query',
    () {
      final link = localSetupLink(
        'https://tvbro.online/play/',
        id: id,
        invite: 'one_time_token',
        publicKey: 'key+with=padding',
        language: 'pl',
      );
      expect(link.path, '/setup/');
      expect(link.queryParameters, {'lang': 'pl'});
      expect(Uri.splitQueryString(link.fragment), {
        'id': id,
        'invite': 'one_time_token',
        'key': 'key+with=padding',
      });
    },
  );

  test(
    'encrypted source binds the payload to the session and direction',
    () async {
      final tv = generateP256KeyPair();
      final browser = generateP256KeyPair();
      final tvSecret = ecdhSharedX(tv.privateKey, browser.publicKey);
      final phoneSecret = ecdhSharedX(browser.privateKey, tv.publicKey);
      final draft = {
        'kind': 'm3u',
        'label': '',
        'fields': {'playlistUrl': 'https://provider.test/a?token=private'},
      };
      final sealed = await sealLocalSetup(draft, phoneSecret, id, 'submit');
      expect(jsonEncode(sealed), isNot(contains('provider.test')));
      expect(await openLocalSetup(sealed, tvSecret, id, 'submit'), draft);
      await expectLater(
        openLocalSetup(sealed, tvSecret, id, 'snapshot'),
        throwsA(isA<CloudCryptoException>()),
      );
    },
  );

  test('web edit preserves identity, extra EPG and source preferences', () {
    const stored = SourceConfig(
      id: id,
      kind: SourceKind.m3u,
      label: 'Living room',
      fields: {
        'playlistUrl': 'https://provider.test/old',
        'epgUrls': 'https://provider.test/extra.xml',
        'userAgent': 'Old Agent',
      },
      settings: {'epgOffsetMinutes': 30},
    );
    final next = localSetupSource(
      {
        'kind': 'm3u',
        'label': 'Living room',
        'fields': {'playlistUrl': 'https://provider.test/new', 'userAgent': ''},
      },
      existing: stored,
      id: 'ignored',
    );
    expect(next.id, id);
    expect(next.settings, {'epgOffsetMinutes': 30});
    expect(next.fields, {
      'playlistUrl': 'https://provider.test/new',
      'epgUrls': 'https://provider.test/extra.xml',
      'userAgent': '',
    });
  });

  test(
    'remote setup rejects invalid URLs, mismatched types and unknown fields',
    () {
      for (final fields in [
        {'playlistUrl': 'file:///playlist.m3u'},
        {'playlistUrl': 'https://provider.test/a', 'unexpected': '1'},
        {'playlistUrl': 'https://provider.test/a', 'userAgent': 'a\r\nb'},
      ]) {
        expect(
          () => localSetupSource({'kind': 'm3u', 'fields': fields}, id: id),
          throwsFormatException,
        );
      }
      expect(
        () => localSetupSource(
          {
            'kind': 'xtream',
            'fields': {
              'host': 'https://provider.test',
              'username': 'user',
              'password': 'pass',
            },
          },
          id: id,
          existing: const SourceConfig(
            id: id,
            kind: SourceKind.m3u,
            label: 'M3U',
            fields: {},
          ),
        ),
        throwsFormatException,
      );
    },
  );
}
