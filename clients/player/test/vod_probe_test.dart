import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/downloads/vod_transfer.dart';
import 'package:iptvs/sources/source.dart';

void main() {
  // FFmpeg 1280x720 color clips, cut immediately after the dimensions.
  final mp4 = base64Decode(
    'AAAAIGZ0eXBpc29tAAACAGlzb21pc282aXNvMm1wNDEAAAL3bW9vdgAAAGxtdmhkAAAA'
    'AAAAAAAAAAAAAAAD6AAAAAAAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAB'
    'AAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAh50'
    'cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAABQAAAALQAAA=',
  );
  final webm = base64Decode(
    'GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwH/////////EU2b'
    'dKtNu4tTq4QVSalmU6yBoU27i1OrhBZUrmtTrIG7TbuMU6uEElTDZ1OsggEK7AEAAAAA'
    'AABoAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAVSalmlSrXsYMPQkBNgIRMYXZmV0GETGF2ZhZUrmvKrgEAAAAAAABB14EBc8WI'
    'AAAAAAAAAAGcgQAitZyDdW5kiIEAhoVWX1ZQOIOBASPjg4Q7msoA4JKwggUAuoIC0A==',
  );
  const unknown = (bytes: null, width: null, height: null);
  late HttpServer server;
  late HttpClient client;
  late bool cancelled;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    client = HttpClient();
    cancelled = false;
  });

  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
  });

  Future<VodFileInfo> run([String path = '/movie']) => probeVod(
    stream: StreamInfo(
      url: 'http://127.0.0.1:${server.port}$path',
      isLive: false,
      headers: const {'Authorization': 'Bearer secret'},
    ),
    client: client,
    cancelled: () => cancelled,
  );

  test('one range GET returns the MP4 dimensions and full size', () async {
    var requests = 0;
    server.listen((request) {
      requests++;
      expect(request.method, 'GET');
      expect(request.headers.value('range'), 'bytes=0-262143');
      expect(request.headers.value('authorization'), 'Bearer secret');
      request.response
        ..statusCode = 206
        ..headers.set('content-range', 'bytes 0-247/6000000000')
        ..contentLength = mp4.length
        ..add(mp4)
        ..close();
    });
    expect(await run(), (bytes: 6000000000, width: 1280, height: 720));
    expect(requests, 1);
  });

  test('stops at 256 KiB when the WebM server ignores Range', () async {
    server.listen((request) {
      request.response
        ..contentLength = 4000000
        ..add(Uint8List(262144)..setAll(0, webm))
        ..flush();
    });
    expect(await run().timeout(const Duration(seconds: 3)), (
      bytes: 4000000,
      width: 1280,
      height: 720,
    ));
  });

  test('chunked MKV gives dimensions without claiming a file size', () async {
    final mkv = base64Decode(
      'GkXfo6NChoEBQveBAULygQRC84EIQoKIbWF0cm9za2FCh4EEQoWBAhhTgGcB////////'
      '/xFNm3Sxv4SmwIq2TbuLU6uEFUmpZlOsgaFNu4tTq4QWVK5rU6yBwU27jFOrhBJUw2dT'
      'rIIBQewBAAAAAAAAYgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
      'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
      'AAAAAAAAAAAAFUmpZpu/hBr137Aq17GDD0JATYCETGF2ZldBhExhdmYWVK5r+7+E91E3'
      'LK4BAAAAAAAAbNeBAXPFiAAAAAAAAAABnIEAIrWcg3VuZIiBAIaPVl9NUEVHNC9JU08v'
      'QVNQg4EBI+ODhDuaygDgkrCCDwC6gghw',
    );
    server.listen((request) {
      request.response
        ..statusCode = 206
        ..headers.set('content-range', 'bytes 0-329/*')
        ..add(mkv)
        ..close();
    });
    expect(await run(), (bytes: null, width: 3840, height: 2160));
  });

  for (final (status, range) in [
    (200, 'bytes 0-247/5000'),
    (206, 'bytes 1-248/5000'),
    (206, 'bytes 0-247/247'),
    (206, 'bytes 0-246/5000'),
    (206, null),
  ]) {
    test('rejects inconsistent HTTP $status with $range', () async {
      server.listen((request) {
        final response = request.response;
        if (range != null) response.headers.set('content-range', range);
        response
          ..statusCode = status
          ..contentLength = mp4.length
          ..add(mp4)
          ..close();
      });
      expect(await run(), unknown);
    });
  }

  test('incomplete or misplaced video metadata only supplies size', () async {
    final inputs = [
      mp4.sublist(0, 247),
      webm.sublist(0, 303),
      Uint8List.fromList(mp4)..setAll(36, 'mdat'.codeUnits),
      Uint8List.fromList(webm)..[40] = 0,
    ];
    server.listen((request) {
      final bytes = inputs[int.parse(request.uri.pathSegments.single)];
      request.response
        ..contentLength = bytes.length
        ..headers.set(
          'content-range',
          'bytes 0-${bytes.length - 1}/${bytes.length}',
        )
        ..add(bytes)
        ..close();
    });
    for (final (i, bytes) in inputs.indexed) {
      expect(await run('/$i'), (
        bytes: bytes.length,
        width: null,
        height: null,
      ));
    }
  });

  test('ignores unknown data and never requests HLS segments', () async {
    final paths = <String>[];
    server.listen((request) {
      paths.add(request.uri.path);
      final body = request.uri.path == '/movie'
          ? '#EXTM3U\n#EXTINF:2,\nchunk.ts\n#EXT-X-ENDLIST\n'
          : '<html>Login</html>';
      request.response
        ..contentLength = body.length
        ..write(body)
        ..close();
    });
    expect(await run('/movie.m3u8'), unknown);
    expect(await run(), unknown);
    expect(await run('/login'), unknown);
    expect(paths, ['/movie', '/login']);
  });

  test('cancellation while opening discards the response', () async {
    server.listen((request) {
      cancelled = true;
      request.response
        ..contentLength = mp4.length
        ..add(mp4)
        ..close();
    });
    await expectLater(run(), throwsA(isA<HttpException>()));
  });
}
