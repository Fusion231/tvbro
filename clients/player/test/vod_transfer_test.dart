import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/provider_request_gate.dart';
import 'package:iptvs/downloads/vod_transfer.dart';
import 'package:iptvs/sources/source.dart';
import 'package:path/path.dart' as p;

void main() {
  final movie = Uint8List(8192)
    ..setAll(0, '\x00\x00\x00\x18ftypisom'.codeUnits)
    ..setAll(24, '\x00\x00\x00\x08moov\x00\x00\x00\x00mdat'.codeUnits);
  late Directory folder;
  late HttpServer server;
  late StreamInfo stream;
  late int? available;
  late List<(int, int?)> progress;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('tvbro-vod-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    stream = StreamInfo(
      url: 'http://127.0.0.1:${server.port}/movie?token=secret',
      isLive: false,
      headers: const {'Authorization': 'Bearer secret'},
    );
    available = null;
    progress = [];
  });

  tearDown(() async {
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  Future<String> run({bool pause = false}) async {
    final client = HttpClient();
    var stopped = false;
    try {
      return await downloadVod(
        stream: stream,
        directory: folder,
        client: client,
        cancelled: () => stopped,
        progress: (received, total) {
          progress.add((received, total));
          if (pause && received > 0) stopped = true;
        },
        freeBytes: () async => available,
      );
    } finally {
      client.close(force: true);
    }
  }

  test(
    'redirect keeps the media bytes and strips cross-origin credentials',
    () async {
      final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => cdn.close(force: true));
      server.listen((request) {
        expect(request.headers.value('authorization'), 'Bearer secret');
        request.response.redirect(Uri.parse('http://127.0.0.1:${cdn.port}/v'));
      });
      cdn.listen((request) {
        expect(request.headers.value('authorization'), isNull);
        request.response
          ..contentLength = movie.length
          ..add(movie)
          ..close();
      });
      final name = await run();
      expect(await File(p.join(folder.path, name)).readAsBytes(), movie);
      expect(progress.last, (8192, 8192));
      expect(folder.listSync(), hasLength(1));
    },
  );

  for (final mode in [
    'resume',
    'ignore',
    'invalid',
    'changed',
    '416',
    'no validator',
  ]) {
    test(
      'paused file resumes only on exact range and validator ($mode)',
      () async {
        final paused = Completer<void>();
        var requests = 0;
        final replacement = Uint8List.fromList(movie)..[16] = 2;
        server.listen((request) async {
          requests++;
          final response = request.response;
          final range = request.headers.value('range');
          if (mode != 'no validator') response.headers.set('etag', '"v1"');
          if (requests == 1) {
            response
              ..bufferOutput = false
              ..contentLength = movie.length
              ..add(movie.sublist(0, 1024));
            await response.flush();
            await paused.future;
            return;
          }
          if (requests == 2 && mode != 'no validator') {
            expect(range, 'bytes=1024-');
            expect(request.headers.value('if-range'), '"v1"');
          } else {
            expect(range, isNull);
          }
          if (range == null || mode == 'ignore') {
            response.add(replacement);
          } else if (mode == '416') {
            response.statusCode = 416;
          } else {
            if (mode == 'changed') response.headers.set('etag', '"v2"');
            final start = mode == 'invalid' ? 1023 : 1024;
            response
              ..statusCode = 206
              ..headers.set('content-range', 'bytes $start-8191/8192')
              ..contentLength = movie.length - start
              ..add(movie.sublist(start));
          }
          await response.close();
        });
        await expectLater(run(pause: true), throwsException);
        paused.complete();
        expect(progress.last, (1024, 8192));
        for (final file in folder.listSync().whereType<File>()) {
          expect(file.path, isNot(endsWith('.mp4')));
          expect(await file.readAsString(), isNot(contains('secret')));
        }
        final name = await run();
        final result = await File(p.join(folder.path, name)).readAsBytes();
        expect(result, mode == 'resume' ? movie : replacement);
        expect(progress.last, (8192, 8192));
        expect(folder.listSync(), hasLength(1));
      },
    );
  }

  for (final (range, complete) in [
    ('bytes 0-8191/8192', true),
    ('bytes 0-8191/16384', false),
    ('bytes 1-8192/8193', false),
    ('bytes 0-8190/8191', false),
  ]) {
    test('HTTP 200 with Content-Range $range', () async {
      server.listen((request) {
        request.response
          ..headers.set('content-range', range)
          ..contentLength = movie.length
          ..add(movie)
          ..close();
      });
      if (complete) {
        expect(await run(), 'video.mp4');
        expect(progress.last, (movie.length, movie.length));
      } else {
        await expectLater(run(), throwsA(isA<HttpException>()));
        expect(folder.listSync(), isEmpty);
      }
    });
  }

  test('rejects a login page advertised as video', () async {
    server.listen((request) {
      request.response
        ..headers.set('content-type', 'video/mp4')
        ..write('<html>login required</html>')
        ..close();
    });
    await expectLater(run(), throwsUnsupportedError);
    expect(folder.listSync(), isEmpty);
  });

  test(
    'detects an HLS playlist and resolves segments at the redirect',
    () async {
      final ts = Uint8List(564)
        ..[0] = 71
        ..[188] = 71
        ..[376] = 71;
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/movie') {
          await response.redirect(Uri.parse('/redirect/playlist'));
          return;
        }
        if (request.uri.path == '/redirect/playlist') {
          response.write('#EXTM3U\n#EXTINF:2,\nchunk.ts\n#EXT-X-ENDLIST\n');
        } else if (request.uri.path == '/redirect/chunk.ts') {
          response.add(ts);
        } else {
          response.statusCode = 404;
        }
        await response.close();
      });
      expect(await run(), 'index.m3u8');
      expect(progress.last, (564, 564));
    },
  );

  test('does not publish an incomplete MPEG-TS packet', () async {
    final ts = Uint8List(563)
      ..[0] = 71
      ..[188] = 71
      ..[376] = 71;
    server.listen((request) {
      request.response
        ..add(ts)
        ..close();
    });
    await expectLater(run(), throwsA(isA<HttpException>()));
    expect(await File(p.join(folder.path, 'video.ts')).exists(), isFalse);
  });

  final fileType = movie.sublist(0, 24);
  List<int> box(String type, [List<int> body = const []]) => [
    0,
    0,
    0,
    body.length + 8,
    ...type.codeUnits,
    ...body,
  ];
  final media = box('mdat', [1, 2]);
  final metadata = box('moov');
  var track = box('stsd', [0, 0, 0, 0, 0, 0, 0, 1, ...box('encv')]);
  for (final type in ['stbl', 'minf', 'mdia', 'trak', 'moov']) {
    track = box(type, track);
  }
  for (final (label, bytes, error) in [
    ('partial header', movie.sublist(0, 12), throwsException),
    ('ftyp only', fileType, throwsException),
    (
      'truncated mdat',
      [...fileType, ...metadata, ...media.take(9)],
      throwsException,
    ),
    ('missing moov', [...fileType, ...media], throwsException),
    (
      'pssh',
      [...fileType, ...box('moov', box('pssh')), ...media],
      throwsUnsupportedError,
    ),
    (
      'encrypted track',
      [...fileType, ...track, ...media],
      throwsUnsupportedError,
    ),
  ]) {
    test('rejects MP4 with $label before publishing', () async {
      server.listen((request) {
        request.response
          ..add(bytes)
          ..close();
      });
      await expectLater(run(), error);
      expect(await File(p.join(folder.path, 'video.mp4')).exists(), isFalse);
    });
  }

  test('skips extended-size MP4 media to reach a trailing moov', () async {
    final bytes = [
      ...fileType,
      0,
      0,
      0,
      1,
      ...'mdat'.codeUnits,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      24,
      ...'psshencv'.codeUnits,
      ...metadata,
    ];
    server.listen((request) {
      request.response
        ..add(bytes)
        ..close();
    });
    expect(await run(), 'video.mp4');
  });

  test('provider refusal blocks the next attempt on this host', () async {
    addTearDown(ProviderRequestGate.instance.debugReset);
    var requests = 0;
    server.listen((request) {
      requests++;
      request.response
        ..statusCode = 429
        ..close();
    });
    await expectLater(run(), throwsA(isA<ProviderRequestBlocked>()));
    await expectLater(run(), throwsA(isA<ProviderRequestBlocked>()));
    expect(requests, 1);
  });

  test('rejects an incomplete HTTP body without publishing it', () async {
    server.listen((request) async {
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket
        ..write('HTTP/1.1 200 OK\r\nContent-Length: 8192\r\n\r\n')
        ..add(movie.sublist(0, 1024));
      await socket.close();
    });
    await expectLater(run(), throwsException);
    expect(await File(p.join(folder.path, 'video.mp4')).exists(), isFalse);
  });

  test(
    'fails before writing video when the disk has insufficient space',
    () async {
      available = 100;
      server.listen((request) {
        request.response
          ..contentLength = movie.length
          ..add(movie)
          ..close();
      });
      await expectLater(run(), throwsA(isA<FileSystemException>()));
      expect(folder.listSync(), isEmpty);
    },
  );
}
