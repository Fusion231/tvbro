import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:iptvs/data/provider_stream_gate.dart';

import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/net.dart';
import 'package:iptvs/player/buffer_preset.dart';
import 'package:iptvs/player/playback_preferences.dart';
import 'package:iptvs/player/player_screen.dart';
import 'package:iptvs/screens/live_preview_controller.dart';
import 'package:iptvs/sources/demo_source.dart';
import 'package:iptvs/sources/source.dart';

class _PendingPreviewRepository implements LibraryRepository {
  _PendingPreviewRepository([String sourceId = 'demo'])
      : source = DemoSource(sourceId: sourceId);

  @override
  final Source source;

  final resolution = Completer<StreamInfo>();
  var resolveCalls = 0;

  @override
  Future<StreamInfo> resolve(Channel channel) {
    resolveCalls++;
    return resolution.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    ProviderStreamGate.instance.debugReset();
    ProviderRequestGate.instance.debugReset();
  });
  tearDown(() {
    ProviderStreamGate.instance.debugReset();
    ProviderRequestGate.instance.debugReset();
  });

  test(
    'a resumed native preview warms current preferences for its next handoff',
    () async {
      const nativeChannel = MethodChannel('iptvs/native_preview');
      const storageChannel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final allowRead = Completer<void>();
      final reads = <String>[];
      var storedPreferences = '{"quality":"720:2500000"}';
      messenger.setMockMethodCallHandler(nativeChannel, (_) async => null);
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        if (call.method == 'write') {
          storedPreferences = call.arguments['value'] as String;
          return null;
        }
        expect(call.method, 'read');
        reads.add(call.arguments['key'] as String);
        final value = storedPreferences;
        await allowRead.future;
        return value;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(nativeChannel, null);
        messenger.setMockMethodCallHandler(storageChannel, null);
      });

      final repo = _PendingPreviewRepository();
      final preview = LivePreviewController(repo: repo)
        ..adoptFullscreenChannel(
          const Channel(id: 'a', name: 'Channel A'),
          from: repo,
          bufferPreset: BufferPreset.normal,
        )
        ..stream = const StreamInfo(url: 'https://provider.test/live')
        ..nativeActive = true;
      addTearDown(preview.dispose);

      Future<PlaybackPreferences?>? firstRead;
      final key = PlaybackPreferencesStore.key('demo', 'live:a');
      try {
        await preview.play().timeout(const Duration(seconds: 1));
        expect(reads, [key]);
        expect(preview.takePlaybackPreferences('other', 'live:a'), isNull);
        expect(preview.takePlaybackPreferences('demo', 'live:b'), isNull);
        firstRead = preview.takePlaybackPreferences('demo', 'live:a');
        expect(preview.takePlaybackPreferences('demo', 'live:a'), isNull);
      } finally {
        allowRead.complete();
      }
      expect((await firstRead)?.quality, '720:2500000');

      await PlaybackPreferencesStore().write(
        'demo',
        'live:a',
        const PlaybackPreferences(quality: '480:1000000'),
      );
      await preview.play();
      final secondRead = preview.takePlaybackPreferences('demo', 'live:a');
      expect((await secondRead)?.quality, '480:1000000');
      expect(reads, [key, key]);
    },
  );

  test('native A → B → A keeps one owner and the latest stream', () async {
    final repo = _PendingPreviewRepository();
    const account = ProviderStreamAccount(id: 'handoff');
    final preview = LivePreviewController(repo: repo)
      ..nativeActive = true
      ..adoptedByFullscreen = true
      ..stream = const StreamInfo(url: 'https://provider.test/old-a');
    addTearDown(preview.dispose);
    final owner = preview.providerStreamOwner;
    for (final id in ['b', 'a']) {
      final stream = StreamInfo(
        url: 'https://provider.test/fresh-$id',
        providerAccount: account,
      );
      ProviderStreamGate.instance.reserve(stream, owner: owner);
      bool handBack(Object returnedOwner) => preview.adoptFullscreenChannel(
        Channel(id: id, name: id),
        from: repo,
        bufferPreset: BufferPreset.normal,
        returned: (stream: stream, owner: returnedOwner),
      );
      expect(handBack(Object()), isFalse);
      expect(
        preview.adoptFullscreenChannel(
          Channel(id: id, name: id),
          from: _PendingPreviewRepository('other'),
          bufferPreset: BufferPreset.normal,
          returned: (stream: stream, owner: owner),
        ),
        isFalse,
      );
      preview.nativeActive = false;
      expect(handBack(owner), isFalse);
      preview.nativeActive = true;
      expect(preview.stream, isNot(same(stream)));
      expect(handBack(owner), isTrue);
      expect(preview.isPreviewing(repo.source.id, id), isTrue);
      expect(preview.stream, same(stream));
      expect(preview.providerStreamOwner, same(owner));
      expect(ProviderStreamGate.instance.activeStreams(account.id), 1);
      expect(repo.resolveCalls, 0);
    }
    await preview.stop();
    expect(ProviderStreamGate.instance.activeStreams(account.id), 0);
  });

  test('failed provider resolution clears loading and explains the connection failure', () async {
    final repo = _PendingPreviewRepository();
    final errors = <String>[];
    final preview = LivePreviewController(repo: repo, onError: errors.add);
    addTearDown(preview.dispose);
    final opening = preview.start(
      const Channel(id: 'a', name: 'Channel A'),
      bufferPreset: BufferPreset.normal,
    );
    const error = SocketException('Failed host lookup: private-provider.test');
    repo.resolution.completeError(error);
    await opening;

    expect(preview.loading, isFalse);
    expect(preview.hasEmbeddedPlayer, isFalse);
    expect(preview.error, sourceLoadErrorMessage(error));
    expect(preview.error, isNot(contains('private-provider.test')));
    expect(errors, hasLength(1));
  });

  test('a full account prevents preview engine creation before any stream opens', () async {
    const account = ProviderStreamAccount(id: 'limited');
    const stream = StreamInfo(url: 'https://provider.test/live', providerAccount: account);
    ProviderStreamGate.instance.reserve(stream, owner: Object());
    final repo = _PendingPreviewRepository();
    final preview = LivePreviewController(repo: repo);
    addTearDown(preview.dispose);
    final opening = preview.start(const Channel(id: 'a', name: 'A'), bufferPreset: BufferPreset.normal);
    repo.resolution.complete(stream);
    await opening;
    expect(preview.hasEmbeddedPlayer, isFalse);
    expect(preview.loading, isFalse);
    expect(preview.error, contains('limit'));
    expect(ProviderStreamGate.instance.activeStreams(account.id), 1);
  });

  test('late native teardown releases its physical owner instead of a replacement', () async {
    const channel = MethodChannel('iptvs/native_preview');
    final stopped = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'stop') await stopped.future;
          return null;
        });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final preview = LivePreviewController(repo: _PendingPreviewRepository());
    addTearDown(preview.dispose);
    const account = ProviderStreamAccount(id: 'physical', maximumStreams: 2);
    const stream = StreamInfo(url: 'https://provider.test/live', providerAccount: account);
    final oldOwner = preview.providerStreamOwner;
    ProviderStreamGate.instance.reserve(stream, owner: oldOwner);
    preview.nativeActive = true;
    final teardown = preview.discardPlayer();
    expect(preview.providerStreamOwner, isNot(same(oldOwner)));
    ProviderStreamGate.instance.reserve(stream, owner: preview.providerStreamOwner);
    expect(ProviderStreamGate.instance.activeStreams(account.id), 2);
    stopped.complete();
    await teardown;
    expect(ProviderStreamGate.instance.activeStreams(account.id), 1);
  });

  test('a paused stream host prevents preview engine creation after resolving', () async {
    const blockedUrl = 'https://preview-refusal.example.test/live.m3u8';
    ProviderRequestGate.instance.recordResponse(Uri.parse(blockedUrl), 401);
    final repo = _PendingPreviewRepository();
    final errors = <String>[];
    final preview = LivePreviewController(repo: repo, onError: errors.add);
    addTearDown(preview.dispose);

    final opening = preview.start(
      const Channel(id: 'a', name: 'Channel A'),
      bufferPreset: BufferPreset.normal,
    );
    repo.resolution.complete(const StreamInfo(url: blockedUrl));
    await opening;

    expect(repo.resolveCalls, 1);
    expect(preview.loading, isFalse);
    expect(preview.hasEmbeddedPlayer, isFalse);
    expect(preview.nativeActive, isFalse);
    expect(preview.stream, isNull);
    expect(preview.error, contains('HTTP 401'));
    expect(errors, hasLength(1));

    expect(
      () => checkPlaybackProviderRequest(const StreamInfo(url: blockedUrl)),
      throwsA(isA<ProviderRequestBlocked>()),
    );
    const differentProvider = StreamInfo(url: 'https://preview-allowed.example.test/live.m3u8');
    expect(checkPlaybackProviderRequest(differentProvider), same(differentProvider));
  });

  for (final discard in [false, true]) {
    test(
      '${discard ? 'discarding' : 'stopping'} a pending preview prevents a late open',
      () async {
        final repo = _PendingPreviewRepository();
        final errors = <String>[];
        final preview = LivePreviewController(repo: repo, onError: errors.add);
        addTearDown(preview.dispose);

        final opening = preview.start(
          const Channel(id: 'a', name: 'Channel A'),
          bufferPreset: BufferPreset.normal,
        );
        expect(repo.resolveCalls, 1);
        expect(preview.loading, isTrue);

        if (discard) {
          await preview.discardPlayer();
        } else {
          await preview.stop(clearSelection: true);
        }
        repo.resolution.complete(
          const StreamInfo(url: 'https://example.test/channel-a.m3u8'),
        );
        await opening;

        expect(preview.channelId, isNull);
        expect(preview.stream, isNull);
        expect(preview.loading, isFalse);
        expect(preview.error, isNull);
        expect(preview.nativeActive, isFalse);
        expect(preview.hasEmbeddedPlayer, isFalse);
        expect(errors, isEmpty);
      },
    );
  }
}
