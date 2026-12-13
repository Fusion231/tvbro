import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/cloud_crypto.dart';
import 'package:iptvs/data/cloud_sync.dart';
import 'package:iptvs/data/local_playlist_management.dart';
import 'package:iptvs/data/local_profile_store.dart';
import 'package:iptvs/data/local_setup.dart';
import 'package:iptvs/data/source_store.dart';
import 'package:iptvs/screens/account_screen.dart';
import 'package:iptvs/sources/source_config.dart';
import 'package:iptvs/theme.dart';
import 'package:iptvs/widgets/local_setup_panel.dart';
import 'package:iptvs/widgets/pairing_qr.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/metadata_http.dart';

const _source = SourceConfig(
  id: 'existing',
  kind: SourceKind.m3u,
  label: 'My playlist',
  fields: {'playlistUrl': 'https://example.test/playlist.m3u'},
);

void main() {
  test(
    'an unavailable revoke API keeps credentials and allows a retry',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      const management = LocalPlaylistManagement();
      final credentials = LocalPlaylistCredentials.generate();
      await management.save('profile', credentials);
      await expectLater(
        HttpOverrides.runZoned(
          () => management.revoke('profile'),
          createHttpClient: (_) => _SetupHttp(managementStatus: 404),
        ),
        throwsA(isA<LocalSetupException>()),
      );
      expect((await management.read('profile'))?.token, credentials.token);
      expect(
        await HttpOverrides.runZoned(
          () => management.revoke('profile'),
          createHttpClient: (_) => _SetupHttp(),
        ),
        isTrue,
      );
      expect(await management.read('profile'), isNull);
    },
  );

  testWidgets('managed first setup archives the locally accepted URL', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    const profiles = LocalProfileStore();
    final store = SourceStore();
    final transport = _SetupHttp(mode: 'add');
    final submitted = Completer<Map<String, Object?>>();
    transport.submit = submitted.future;
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalSetupPanel(
              store: store,
              autoStart: false,
              createsLocalProfile: true,
              onSave: (source) async {
                await store.save(source);
                await profiles.setActive('created-on-save');
                return true;
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('Show connection code'));
      await _pumpUntil(
        tester,
        () => find.byType(PairingQrView).evaluate().isNotEmpty,
      );
      final shared = ecdhSharedX(
        transport.browser.privateKey,
        transport.deviceKey,
      );
      transport.claim.complete({
        'status': 'joined',
        'revision': 2,
        'managed': true,
        'browserPublicKey': base64.encode(transport.browser.publicKey),
      });
      await _pumpUntil(tester, () => transport.approvals.isNotEmpty);
      final grant = await openLocalSetup(
        (transport.approvals.single['snapshot'] as Map).cast<String, Object?>(),
        shared,
        _SetupHttp.id,
        'snapshot',
      );
      final key = (grant['management'] as Map)['key'] as String;
      final payload = await sealLocalSetup(
        localSetupSnapshot(_source),
        shared,
        _SetupHttp.id,
        'submit',
      );
      submitted.complete({
        'status': 'submitted',
        'revision': 3,
        'managed': true,
        'payload': payload,
      });
      await _pumpUntil(tester, () => transport.receipts.isNotEmpty);
      final receipt = transport.receipts.single;
      expect(receipt['ok'], isTrue);
      final durable = receipt['managedSnapshot'] as Map;
      final clear = await aesGcmDecrypt(
        base64Url.decode('$key='),
        base64.decode(durable['iv'] as String),
        base64.decode(durable['ct'] as String),
        utf8.encode('tvbro-local-management-v1/snapshot'),
      );
      expect(jsonDecode(utf8.decode(clear)), {
        'playlists': [
          {
            'id': _SetupHttp.id,
            'kind': 'm3u',
            'label': _source.label,
            'url': _source.fields['playlistUrl'],
          },
        ],
      });
      final credentials = await const LocalPlaylistManagement().read(
        'created-on-save',
      );
      expect(credentials?.token, transport.createBody['managementToken']);
      expect(credentials?.key, key);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }, createHttpClient: (_) => transport);
  });

  testWidgets('a visible QR renews an expired invitation', (tester) async {
    final transport = _SetupHttp(mode: 'add', expireFirstCreate: true);
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalSetupPanel(autoStart: false, onSave: (_) async => false),
          ),
        ),
      );
      await tester.tap(find.text('Show connection code'));
      await _pumpUntil(
        tester,
        () =>
            transport.creates == 2 &&
            find.byType(PairingQrView).evaluate().isNotEmpty,
      );
      expect(transport.creates, 2);
      expect(find.byType(PairingQrView), findsOneWidget);
      transport.claim.complete({'status': 'cancelled', 'revision': 2});
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }, createHttpClient: (_) => transport);
  });

  testWidgets(
    'a managed QR edit keeps the old URL when the provider rejects the new one',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await const LocalProfileStore().setActive('local-profile');
      final store = SourceStore();
      await store.save(_source);
      final transport = _SetupHttp();
      final submitted = Completer<Map<String, Object?>>();
      transport.submit = submitted.future;
      await HttpOverrides.runZoned(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LocalSetupPanel(
                existing: _source,
                store: store,
                autoStart: false,
                validateManagedEdits: true,
                onSave: (source) async {
                  await store.save(source);
                  return true;
                },
              ),
            ),
          ),
        );
        await tester.tap(find.text('Show connection code'));
        await _pumpUntil(
          tester,
          () => find.byType(PairingQrView).evaluate().isNotEmpty,
        );
        final shared = ecdhSharedX(
          transport.browser.privateKey,
          transport.deviceKey,
        );
        const newUrl = 'https://example.test/rejected.m3u';
        final payload = await sealLocalSetup(
          localSetupSnapshot(_source.copyWith(fields: {'playlistUrl': newUrl})),
          shared,
          _SetupHttp.id,
          'submit',
        );
        transport.claim.complete({
          'status': 'joined',
          'revision': 2,
          'managed': true,
          'browserPublicKey': base64.encode(transport.browser.publicKey),
        });
        submitted.complete({
          'status': 'submitted',
          'revision': 3,
          'managed': true,
          'retryable': true,
          'payload': payload,
        });
        await _pumpUntil(tester, () => transport.receipts.isNotEmpty);
        expect(transport.providerUrls, [Uri.parse(newUrl)]);
        expect(transport.receipts.single['ok'], isFalse);
        expect(transport.receipts.single['retry'], isTrue);
        expect(transport.receipts.single, isNot(contains('managedSnapshot')));
        expect(
          (await store.list()).single.fields['playlistUrl'],
          _source.fields['playlistUrl'],
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }, createHttpClient: (_) => transport);
    },
  );

  for (final (valid, managed) in [(true, true), (false, true), (true, false)]) {
    test(
      'a queued provider URL must be managed and load ($valid, $managed)',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        FlutterSecureStorage.setMockInitialValues({});
        final provider = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => provider.close(force: true));
        provider.listen((request) async {
          request.response.statusCode = valid ? 200 : 404;
          request.response.write(
            '#EXTM3U\n#EXTINF:-1,Fixture channel\nhttps://example.invalid/fixture.ts\n',
          );
          await request.response.close();
        });
        final store = SourceStore();
        await store.save(_source);
        const profile = 'managed-browser';
        await const LocalProfileStore().setActive(profile);
        final credentials = LocalPlaylistCredentials.generate();
        const management = LocalPlaylistManagement();
        await management.save(profile, credentials);
        if (managed) {
          await management.addSource(profile, credentials, _source.id);
        }
        final url = 'http://127.0.0.1:${provider.port}/playlist.m3u';
        final iv = List<int>.filled(12, 42);
        final ciphertext = await aesGcmEncrypt(
          base64Url.decode('${credentials.key}='),
          iv,
          utf8.encode(
            jsonEncode({'id': _source.id, 'url': url, 'revision': 5}),
          ),
          utf8.encode('tvbro-local-management-v1/submit'),
        );
        final transport = _SetupHttp(
          provider: _ProviderHttp().createHttpClient(null),
        );
        transport.managementFrame = {
          'revision': 6,
          'pending': {'iv': base64.encode(iv), 'ct': base64.encode(ciphertext)},
        };
        final applied = await HttpOverrides.runZoned(
          () => management.sync(store, stillCurrent: () => true),
          createHttpClient: (_) => transport,
        );
        final accepts = valid && managed;
        expect(applied, accepts ? _source.id : null);
        expect(
          (await store.list()).single.fields['playlistUrl'],
          accepts ? url : _source.fields['playlistUrl'],
        );
        expect(transport.managementReceipts.single['token'], credentials.token);
        expect(transport.managementReceipts.single['revision'], 6);
        expect(transport.managementReceipts.single['ok'], accepts);
      },
    );
  }

  for (final (ref, profileChanges, saved) in [
    ('1', false, true),
    (null, false, true),
    ('outside-session', false, false),
    ('1', true, false),
  ]) {
    testWidgets(
      'account QR submit ref=$ref with profile change=$profileChanges',
      (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        const stats = LocalSetupStats();
        if (ref == '1' && !profileChanges) await stats.setEnabled(true);
        final expectedId = await stats.installationId();
        const profiles = LocalProfileStore();
        await profiles.setActive('original-profile');
        final store = SourceStore();
        final second = _source.copyWith(id: 'second', label: 'Second playlist');
        await store.save(_source);
        await store.save(second);
        final sync = CloudSync(
          client: SupabaseClient(
            'https://example.test',
            'key',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
          ),
        );
        final transport = _SetupHttp();
        final submit = Completer<Map<String, Object?>>();
        transport.submit = submit.future;
        await HttpOverrides.runZoned(() async {
          await tester.pumpWidget(
            MaterialApp(
              home: AccountScreen(
                store: store,
                sync: sync,
                onCloudSettings: () async {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Edit playlist in browser'));
          await tester.pumpAndSettle();
          expect(find.text('Choose a playlist'), findsNothing);
          if (defaultTargetPlatform != TargetPlatform.windows) {
            await tester.tap(find.text('Show connection code'));
          }
          await _pumpUntil(
            tester,
            () => find.byType(PairingQrView).evaluate().isNotEmpty,
          );
          final qr = tester.widget<PairingQrView>(find.byType(PairingQrView));
          if (expectedId == null) {
            expect(transport.createBody, isNot(contains('installationId')));
          } else {
            expect(transport.createBody['installationId'], expectedId);
            expect(qr.link, isNot(contains(expectedId)));
          }
          final shared = ecdhSharedX(
            transport.browser.privateKey,
            transport.deviceKey,
          );
          transport.claim.complete({
            'status': 'joined',
            'revision': 2,
            'browserPublicKey': base64.encode(transport.browser.publicKey),
          });
          await _pumpUntil(tester, () => transport.approvals.isNotEmpty);
          final snapshot = await openLocalSetup(
            (transport.approvals.single['snapshot'] as Map)
                .cast<String, Object?>(),
            shared,
            _SetupHttp.id,
            'snapshot',
          );
          expect(snapshot, {
            ...localSetupSnapshot(_source),
            'playlists': [
              {'ref': '0', ...localSetupSnapshot(_source)},
              {'ref': '1', ...localSetupSnapshot(second)},
            ],
          });
          if (profileChanges) await profiles.setActive('different-profile');
          final payload = await sealLocalSetup(
            {
              'kind': 'm3u',
              'label': 'Edited in browser',
              'fields': {'playlistUrl': 'https://example.test/browser.m3u'},
              'sourceRef': ?ref,
            },
            shared,
            _SetupHttp.id,
            'submit',
          );
          submit.complete({
            'status': 'submitted',
            'revision': 3,
            'payload': payload,
          });
          await _pumpUntil(tester, () => transport.receipts.isNotEmpty);
          expect(transport.receipts.single['ok'], saved);
          expect(transport.receipts.single, isNot(contains('installationId')));
          expect(transport.approvals.single, isNot(contains('installationId')));
          final sources = await store.list();
          expect(sources.map((source) => source.label), [
            if (saved && ref == null) 'Edited in browser' else _source.label,
            if (saved && ref == '1') 'Edited in browser' else second.label,
          ]);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        }, createHttpClient: (_) => transport);
      },
      variant: ref == '1' && !profileChanges
          ? const TargetPlatformVariant({
              TargetPlatform.android,
              TargetPlatform.windows,
            })
          : const DefaultTestVariant(),
    );
  }

  testWidgets('a mobile submission waits for the app to resume', (
    tester,
  ) async {
    final transport = _SetupHttp(mode: 'add');
    final saving = Completer<SourceConfig>();
    final saveResult = Completer<bool>();
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });

    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalSetupPanel(
              phoneLayout: true,
              onSave: (source) {
                saving.complete(source);
                return saveResult.future;
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('Show connection code'));
      await _pumpUntil(
        tester,
        () => find.byType(PairingQrView).evaluate().isNotEmpty,
      );
      final payload = await sealLocalSetup(
        localSetupSnapshot(_source),
        ecdhSharedX(transport.browser.privateKey, transport.deviceKey),
        _SetupHttp.id,
        'submit',
      );
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      transport.claim.complete({
        'status': 'submitted',
        'revision': 2,
        'browserPublicKey': base64.encode(transport.browser.publicKey),
        'payload': payload,
        'retryable': true,
      });
      await _pumpUntil(tester, () => saving.isCompleted);
      expect(saving.isCompleted, isFalse);

      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pumpUntil(tester, () => saving.isCompleted);
      expect(saving.isCompleted, isTrue);
      expect((await saving.future).fields, _source.fields);
      expect(find.text('Loading your library…'), findsOneWidget);
      saveResult.complete(true);
      await _pumpUntil(tester, () => transport.receipts.isNotEmpty);
      expect(transport.receipts.single['ok'], isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }, createHttpClient: (_) => transport);
  });

  for (final (platform, width) in [
    (TargetPlatform.android, 400.0),
    (TargetPlatform.android, 900.0),
    (TargetPlatform.windows, 900.0),
  ]) {
    testWidgets('$platform at width $width opens the same invite as the QR', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = tester.binding.defaultBinaryMessenger;
      String? openedUrl;
      messenger.setMockMethodCallHandler(channel, (call) async {
        openedUrl = (call.arguments as Map)['url'] as String?;
        return true;
      });
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        messenger.setMockMethodCallHandler(channel, null);
      });

      final transport = _SetupHttp();
      await HttpOverrides.runZoned(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LocalSetupPanel(
                existing: _source,
                phoneLayout: width < 600,
                onSave: (_) async => true,
              ),
            ),
          ),
        );
        if (platform != TargetPlatform.windows) {
          await tester.tap(find.text('Show connection code'));
        }
        await _pumpUntil(
          tester,
          () => find.byType(PairingQrView).evaluate().isNotEmpty,
        );
        final qr = tester.widget<PairingQrView>(find.byType(PairingQrView));
        final uri = Uri.parse(qr.link);
        final link = find.widgetWithText(
          TextButton,
          '${uri.authority}${uri.path}',
        );
        expect(link, findsOneWidget);
        await tester.tap(link);
        await tester.pump();
        expect(openedUrl, qr.link);
        transport.claim.complete({'status': 'cancelled', 'revision': 2});
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }, createHttpClient: (_) => transport);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('scanning opens an existing playlist without TV actions', (
    tester,
  ) async {
    final transport = _SetupHttp();
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalSetupPanel(existing: _source, onSave: (_) async => true),
          ),
        ),
      );
      await tester.tap(find.text('Show connection code'));
      await _pumpUntil(
        tester,
        () => find.byType(PairingQrView).evaluate().isNotEmpty,
      );
      expect(find.byType(PairingQrView), findsOneWidget);
      final qr = tester.widget<PairingQrView>(find.byType(PairingQrView));
      final invite = Uri.parse(qr.link).fragment;
      expect(Uri.splitQueryString(invite)['invite'], _SetupHttp.invite);
      final code = find.text('ABCD 2345');
      expect(code, findsOneWidget);
      final qrPosition = tester.getTopLeft(find.byType(PairingQrView));
      final uri = Uri.parse(qr.link);
      expect(find.text('${uri.authority}${uri.path}'), findsOneWidget);
      expect(find.text('Cancel waiting'), findsNothing);

      transport.claim.complete({
        'status': 'joined',
        'revision': 2,
        'browserPublicKey': base64.encode(transport.browser.publicKey),
      });
      await _pumpUntil(tester, () => transport.approvals.isNotEmpty);

      expect(transport.approvals, hasLength(1));
      expect(find.text('Allow editing'), findsNothing);
      expect(find.text('Cancel waiting'), findsNothing);
      expect(code, findsOneWidget);
      final qrFinder = find.byType(PairingQrView);
      expect(tester.widget<PairingQrView>(qrFinder).link, qr.link);
      expect(tester.getTopLeft(qrFinder), qrPosition);
      final connected = tester.widget<Text>(find.text('Browser connected'));
      expect(connected.style?.color, AppColors.success);

      final data = await openLocalSetup(
        (transport.approvals.single['snapshot'] as Map).cast<String, Object?>(),
        ecdhSharedX(transport.browser.privateKey, transport.deviceKey),
        _SetupHttp.id,
        'snapshot',
      );
      expect(data, localSetupSnapshot(_source));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }, createHttpClient: (_) => transport);
  });
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() ready) async {
  for (var frame = 0; frame < 20 && !ready(); frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 5));
  }
}

class _ProviderHttp extends HttpOverrides {}

class _SetupHttp extends Fake implements HttpClient {
  _SetupHttp({
    this.mode = 'edit',
    this.expireFirstCreate = false,
    this.provider,
    this.managementStatus = 200,
  });

  static const id = 'a7dd365f-72aa-4073-8db4-3a4da89cb569';
  static const invite = '0000000000000000000000000000000000000000000';
  final String mode;
  final bool expireFirstCreate;
  final HttpClient? provider;
  final int managementStatus;
  final providerUrls = <Uri>[];
  Map<String, Object?>? managementFrame;
  final managementReceipts = <Map<String, Object?>>[];
  int creates = 0;
  final browser = generateP256KeyPair();
  final claim = Completer<Map<String, Object?>>();
  Future<Map<String, Object?>>? submit;
  final approvals = <Map<String, Object?>>[];
  final receipts = <Map<String, Object?>>[];
  late Map<String, Object?> createBody;
  late List<int> deviceKey;

  @override
  Duration? connectionTimeout;
  @override
  bool autoUncompress = false;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    providerUrls.add(url);
    return provider?.getUrl(url) ?? _SetupRequest((_) async => {}, status: 404);
  }

  @override
  Future<HttpClientRequest> postUrl(Uri url) async => _SetupRequest((
    body,
  ) async {
    switch (url.pathSegments.last) {
      case 'create':
        creates++;
        expect(body['mode'], mode);
        createBody = body;
        deviceKey = base64.decode(body['publicKey'] as String);
        return {
          'id': id,
          'invite': invite,
          'deviceToken': 'device',
          'code': 'ABCD2345',
          'revision': 1,
          'expiresAt': DateTime.now()
              .add(
                Duration(minutes: expireFirstCreate && creates == 1 ? -1 : 10),
              )
              .toIso8601String(),
        };
      case 'device':
        if (body['revision'] == 1) return claim.future;
        if (body['revision'] == 2 && submit != null) return submit!;
        return {'status': 'cancelled', 'revision': 3};
      case 'approve':
        approvals.add(body);
        expect(body['id'], id);
        expect(body['token'], 'device');
        return {};
      case 'ack':
        receipts.add(body);
        if (body['retry'] == true) {
          return {'status': 'approved', 'revision': 4, 'retrying': true};
        }
        return {'status': 'acknowledged', 'revision': 3};
      case 'manage-device':
        if (body['action'] == 'read') return managementFrame!;
        managementReceipts.add(body);
        if (body['action'] == 'revoke') return {'revoked': true};
        return {};
      case 'cancel':
        return {};
      default:
        fail('Unexpected setup request');
    }
  }, status: url.pathSegments.last == 'manage-device' ? managementStatus : 200);

  @override
  void close({bool force = false}) => provider?.close(force: force);
}

class _SetupRequest extends Fake implements HttpClientRequest {
  _SetupRequest(this.respond, {this.status = 200});
  final Future<Map<String, Object?>> Function(Map<String, Object?>) respond;
  final int status;

  @override
  final HttpHeaders headers = MetadataHeaders();
  @override
  bool followRedirects = true;
  Map<String, Object?> body = const {};

  @override
  void write(Object? object) =>
      body = (jsonDecode(object as String) as Map).cast<String, Object?>();

  @override
  Future<HttpClientResponse> close() async =>
      _SetupResponse(await respond(body), status);
}

class _SetupResponse extends Stream<List<int>> implements HttpClientResponse {
  _SetupResponse(this.body, this.statusCode);
  final Map<String, Object?> body;

  @override
  final int statusCode;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream.value(utf8.encode(jsonEncode(body))).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
