import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../sources/source.dart';

class VodPlayback {
  VodPlayback._(this._server, this.stream);

  final HttpServer _server;
  final StreamInfo stream;

  static final _video = RegExp(r'^video\.(mp4|mkv|webm|avi|ts)$');
  static final _segment = RegExp(r'^[0-9]+\.(ts|m4s|mp4)$');
  static final _range = RegExp(r'^bytes=([0-9]*)-([0-9]*)$');

  static Future<VodPlayback> open(Directory directory, String name) async {
    if ((name != 'index.m3u8' && !_video.hasMatch(name)) ||
        await _file(directory, name) == null) {
      throw const FileSystemException('Offline video unavailable');
    }

    final random = Random.secure();
    final token = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(
      (request) => _serve(request, directory, name, token),
      onError: (Object _) {},
    );
    return VodPlayback._(
      server,
      StreamInfo(
        url: 'http://127.0.0.1:${server.port}/$token/$name',
        isLive: false,
      ),
    );
  }

  Future<void> close() async {
    await _server.close(force: true);
  }

  static Future<File?> _file(Directory directory, String name) async {
    final file = File(p.join(directory.path, name));
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
      return null;
    }
    return file;
  }

  static Future<void> _serve(
    HttpRequest request,
    Directory directory,
    String name,
    String token,
  ) async {
    final response = request.response;
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      final path = request.uri.pathSegments;
      if (path.length != 2 ||
          path.first != token ||
          (path.last != name &&
              !(name == 'index.m3u8' && _segment.hasMatch(path.last)))) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      final file = await _file(directory, path.last);
      if (file == null) {
        response.statusCode = HttpStatus.notFound;
        return;
      }

      final size = await file.length();
      var start = 0;
      var end = size - 1;
      final range = request.headers[HttpHeaders.rangeHeader]?.join(',');
      if (range != null) {
        final match = _range.firstMatch(range);
        if (match == null) {
          start = size;
        } else if (match[1]!.isEmpty) {
          start = max(0, size - (int.tryParse(match[2]!) ?? 0));
        } else {
          start = int.tryParse(match[1]!) ?? size;
          if (match[2]!.isNotEmpty) {
            end = min(end, int.tryParse(match[2]!) ?? -1);
          }
        }
        if (start > end) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
          return;
        }
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$size',
        );
      }
      response.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.cacheControlHeader, 'no-store')
        ..set('X-Content-Type-Options', 'nosniff')
        ..contentType = ContentType.parse(switch (p.extension(path.last)) {
          '.m3u8' => 'application/vnd.apple.mpegurl',
          '.ts' => 'video/mp2t',
          '.mkv' => 'video/x-matroska',
          '.webm' => 'video/webm',
          '.avi' => 'video/x-msvideo',
          _ => 'video/mp4',
        });
      response.contentLength = end - start + 1;
      if (request.method == 'GET') {
        await response.addStream(file.openRead(start, end + 1));
      }
    } catch (_) {
      // Players cancel in-flight reads while seeking or leaving playback.
      try {
        response.statusCode = HttpStatus.internalServerError;
      } catch (_) {}
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }
}
