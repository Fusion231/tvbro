import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/downloads/vod_playback.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory directory;
  late HttpClient client;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('vod-playback-');
    addTearDown(() => root.delete(recursive: true));
    directory = await Directory(p.join(root.path, 'job')).create();
    client = HttpClient();
    addTearDown(() => client.close(force: true));
  });

  Future<Uri> open(String name, String content) async {
    await File(p.join(directory.path, name)).writeAsString(content);
    final player = await VodPlayback.open(directory, name);
    addTearDown(player.close);
    expect(player.stream.isLive, isFalse);
    expect(player.stream.headers, isEmpty);
    expect(player.stream.providerAccount, isNull);
    final uri = Uri.parse(player.stream.url);
    expect(uri.host, '127.0.0.1');
    expect(uri.pathSegments.last, name);
    return uri;
  }

  Future<({int status, HttpHeaders headers, String body})> request(
    Uri uri, {
    String method = 'GET',
    String? range,
  }) async {
    final req = await client.openUrl(method, uri);
    if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
    final response = await req.close();
    return (
      status: response.statusCode,
      headers: response.headers,
      body: await response.transform(utf8.decoder).join(),
    );
  }

  test('offline video supports HEAD and byte seeks', () async {
    final uri = await open('video.mp4', '0123456789');
    final head = await request(uri, method: 'HEAD');
    expect(head.status, 200);
    expect(head.body, isEmpty);
    expect(head.headers.contentLength, 10);
    expect(head.headers.contentType?.mimeType, 'video/mp4');
    expect(head.headers.value('accept-ranges'), 'bytes');
    final seek = await request(uri, range: 'bytes=3-5');
    expect(seek.status, 206);
    expect(seek.body, '345');
    expect(seek.headers.value('content-range'), 'bytes 3-5/10');
    expect((await request(uri, range: 'bytes=7-')).body, '789');
    expect((await request(uri, range: 'bytes=-2')).body, '89');
    expect((await request(uri, range: 'bytes=8-20')).body, '89');
    for (final range in [
      'bytes=10-',
      'bytes=5-2',
      'bytes=0-1,4-5',
      'bytes=-',
    ]) {
      final bad = await request(uri, range: range);
      expect(bad.status, 416);
      expect(bad.headers.value('content-range'), 'bytes */10');
    }
  });

  test(
    'a direct session exposes only its selected video until closed',
    () async {
      final uri = await open('video.mkv', 'movie');
      await File(p.join(directory.path, '1.ts')).writeAsString('other');
      expect((await request(uri)).body, 'movie');
      expect((await request(uri, method: 'POST')).status, 405);
      expect((await request(uri.resolve('1.ts'))).status, 404);
      expect((await request(uri.resolve('/wrong/video.mkv'))).status, 404);
      final other = await VodPlayback.open(directory, 'video.mkv');
      final otherUri = Uri.parse(other.stream.url);
      expect(otherUri.path, isNot(uri.path));
      await other.close();
      await expectLater(request(otherUri), throwsA(isA<SocketException>()));
    },
  );

  test(
    'HLS only permits numeric media siblings under the session URL',
    () async {
      const playlist = '#EXTM3U\n0.ts\n#EXT-X-ENDLIST\n';
      final uri = await open('index.m3u8', playlist);
      final manifest = await request(uri);
      expect(
        manifest.headers.contentType?.mimeType,
        'application/vnd.apple.mpegurl',
      );
      expect(manifest.body, playlist);
      for (final name in ['0.ts', '1.mp4', '2.m4s']) {
        await File(p.join(directory.path, name)).writeAsString(name);
        expect((await request(uri.resolve(name))).body, name);
      }
      await File(p.join(directory.parent.path, '9.ts'))
          .writeAsString('private');
      await File(p.join(directory.path, 'other.ts')).writeAsString('private');
      for (final path in [
        'other.ts',
        '..%2F9.ts',
        '..%5C9.ts',
        'nested/0.ts',
      ]) {
        expect((await request(uri.resolve(path))).status, 404);
      }
    },
  );

  test(
    'opening a missing, partial, escaped or linked download fails',
    () async {
      final parent = directory.parent;
      await File(p.join(parent.path, 'video.mp4')).writeAsString('private');
      await File(p.join(directory.path, 'video.part')).writeAsString('partial');
      for (final name in [
        'video.mp4',
        'video.part',
        '../video.mp4',
        r'..\video.mp4',
      ]) {
        await expectLater(
          VodPlayback.open(directory, name),
          throwsA(isA<FileSystemException>()),
        );
      }
      final link = Link(p.join(parent.path, 'link'));
      if (Platform.isWindows) {
        // A junction works without Developer Mode or administrator rights.
        final result = await Process.run('cmd', [
          '/d',
          '/c',
          'mklink',
          '/J',
          'link',
          'job',
        ], workingDirectory: parent.path);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      } else {
        await link.create(directory.path);
      }
      await File(p.join(directory.path, 'video.mp4')).writeAsString('private');
      await expectLater(
        VodPlayback.open(Directory(link.path), 'video.mp4'),
        throwsA(isA<FileSystemException>()),
      );
    },
  );
}
