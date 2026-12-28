import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/downloads/vod_transfer.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory directory;
  late HttpServer server;
  late HttpClient client;
  late List<(int, int?)> progress;
  File file(String name) => File(p.join(directory.path, name));

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('vod-hls-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    client = HttpClient();
    progress = [];
  });

  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  Future<String> download(String playlist, {int? space, bool pause = false}) =>
      downloadVodHls(
        playlist: playlist,
        uri: Uri.parse('http://127.0.0.1:${server.port}/secret/index.m3u8'),
        headers: const {'Authorization': 'secret'},
        directory: directory,
        client: client,
        cancelled: () => pause && progress.isNotEmpty,
        progress: (bytes, total) => progress.add((bytes, total)),
        freeBytes: () async => space,
      );

  test(
    'saves a muxed rendition with only local map and segment references',
    () async {
      final media = [
        for (final tag in ['ftyp', 'moof', 'moof']) ...[
          0,
          0,
          0,
          24,
          ...tag.codeUnits,
          ...List.filled(16, 0),
        ],
      ];
      server.listen((request) async {
        final response = request.response;
        if (request.headers.value('Authorization') != 'secret') {
          response.statusCode = 400;
        } else if (request.uri.path == '/secret/video.m3u8') {
          response.write('''#EXTM3U
#EXT-X-MAP:URI="data?token=secret",BYTERANGE="24@0"
#EXTINF:2,secret
#EXT-X-BYTERANGE:24@24
data?token=secret
#EXT-X-DISCONTINUITY
#EXTINF:1.75,
#EXT-X-BYTERANGE:24
data?token=secret
#EXT-X-ENDLIST
''');
        } else if (request.uri.path == '/secret/data') {
          final range = request.headers.value('Range')!.substring(6);
          final parts = range.split('-').map(int.parse);
          response.statusCode = 206;
          response.headers.set('Content-Range', 'bytes $range/72');
          response.add(media.sublist(parts.first, parts.last + 1));
        } else {
          response.statusCode = 404;
        }
        await response.close();
      });

      final name = await download('''#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="audio.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=2000,AUDIO="a"
separate.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1000
video.m3u8
''');
      expect(name, 'index.m3u8');
      final index = await file(name).readAsString();
      expect(index, isNot(contains('secret')));
      expect(index, isNot(contains('http')));
      expect(index, contains('#EXT-X-DISCONTINUITY'));
      expect(index, contains('#EXTINF:1.75'));
      expect(index.trim(), endsWith('#EXT-X-ENDLIST'));
      final map = RegExp(r'#EXT-X-MAP:URI="(\d+\.mp4)"').firstMatch(index);
      final segments = RegExp(r'^\d+\.m4s$', multiLine: true).allMatches(index);
      expect(segments, hasLength(2));
      expect(await file(map![1]!).readAsBytes(), media.take(24));
      expect(progress.last, (72, 72));
      expect(await vodHlsComplete(directory), isTrue);
      await file(segments.last[0]!).writeAsBytes([1]);
      expect(await vodHlsComplete(directory), isFalse);
    },
  );

  const ts = '#EXTINF:2,\na.ts\n#EXT-X-ENDLIST';
  final packets = List.generate(564, (i) => i % 188 == 0 ? 0x47 : 0);
  test(
    'rejects live, encrypted, separate audio and empty media before saving',
    () async {
      for (final body in [
        '#EXTINF:2,\na.ts',
        '#EXT-X-KEY:METHOD=AES-128,URI="key"\n$ts',
        '#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="key"\n$ts',
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="audio.m3u8"\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=2000,AUDIO="a"\nvideo.m3u8',
        '#EXT-X-ENDLIST',
      ]) {
        await expectLater(download('#EXTM3U\n$body'), throwsUnsupportedError);
      }
      expect(await directory.list().isEmpty, isTrue);
    },
  );

  test('never publishes a login page or writes past free space', () async {
    server.listen((request) async {
      request.response.write('<html>login</html>');
      await request.response.close();
    });
    await expectLater(
      download('#EXTM3U\n$ts', space: 0),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(download('#EXTM3U\n$ts'), throwsUnsupportedError);
    expect(await file('index.m3u8').exists(), isFalse);
  });

  test('rejects unsolicited ranges and a truncated transport stream', () async {
    server.listen((request) async {
      if (request.uri.path.endsWith('a.ts')) {
        request.response.headers.set('content-range', 'bytes 0-563/1128');
        request.response.add(packets);
      } else {
        request.response.add(packets.sublist(0, 563));
      }
      await request.response.close();
    });
    await expectLater(
      download('#EXTM3U\n#EXTINF:2,\nb.ts\n#EXT-X-ENDLIST'),
      throwsA(isA<HttpException>()),
    );
    await expectLater(download('#EXTM3U\n$ts'), throwsA(isA<HttpException>()));
    expect(await file('index.m3u8').exists(), isFalse);
  });

  test(
    'pause cancels a stalled segment without publishing the index',
    () async {
      final stopped = Completer<void>();
      addTearDown(stopped.complete);
      server.listen((request) async {
        request.response.bufferOutput = false;
        request.response.add(packets);
        await request.response.flush();
        await stopped.future;
      });
      await expectLater(
        download(
          '#EXTM3U\n$ts',
          pause: true,
        ).timeout(const Duration(seconds: 3)),
        throwsA(isA<HttpException>()),
      );
      expect(await vodHlsComplete(directory), isFalse);
    },
  );

  test('retry reuses only completed segments of the same playlist', () async {
    var fail = true;
    var firstRequests = 0;
    server.listen((request) async {
      if (request.uri.path.endsWith('/a.ts')) firstRequests++;
      if (fail && request.uri.path.endsWith('/b.ts')) {
        request.response.statusCode = 500;
      } else {
        request.response.add(packets);
      }
      await request.response.close();
    });
    const body = '#EXTM3U\n#EXTINF:2,\na.ts\n#EXTINF:1,\nb.ts\n#EXT-X-ENDLIST';
    await expectLater(download(body), throwsA(isA<HttpException>()));
    expect(await vodHlsComplete(directory), isFalse);
    fail = false;
    final index = await download(body);
    expect(firstRequests, 1);
    expect(progress.last, (1128, 1128));
    expect(await vodHlsComplete(directory), isTrue);
    final lines = await file(index).readAsLines();
    await file(lines.firstWhere((line) => line.endsWith('.ts'))).delete();
    expect(await vodHlsComplete(directory), isFalse);
    await download('#EXTM3U\n$ts');
    expect(await vodHlsComplete(directory), isTrue);
    expect(
      await file(lines.lastWhere((line) => line.endsWith('.ts'))).exists(),
      isFalse,
    );
  });
}
