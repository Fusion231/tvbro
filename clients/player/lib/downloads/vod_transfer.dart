import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;

import '../data/provider_request_gate.dart';
import '../dvr/dvr_models.dart' show DvrException;
import '../dvr/hls_playlist.dart';
import '../sources/source.dart';

part 'vod_hls.dart';
part 'vod_probe.dart';

const kVodReserveBytes = 64 * 1024 * 1024;
const _timeout = Duration(seconds: 20);

void _checkCancelled(bool Function() cancelled) {
  if (cancelled()) throw const HttpException('Download cancelled');
}

Future<void> _checkSpace(
  Future<int?> Function() freeBytes,
  int requiredBytes,
) async {
  final free = await freeBytes();
  if (free != null && free < requiredBytes + kVodReserveBytes) {
    throw const FileSystemException('Insufficient free space');
  }
}

Map<String, String> _vodHeaders(Map<String, String> headers, bool sameOrigin) {
  const managed = {
    'host',
    'connection',
    'content-length',
    'transfer-encoding',
    'range',
    'if-range',
    'accept-encoding',
  };
  const shareable = {'user-agent', 'accept', 'accept-language'};
  return {
    for (final entry in headers.entries)
      if (sameOrigin
          ? !managed.contains(entry.key.toLowerCase())
          : shareable.contains(entry.key.toLowerCase()))
        entry.key: entry.value,
  };
}

Future<({HttpClientResponse response, Uri uri})> _openVod({
  required HttpClient client,
  required Uri uri,
  required Uri original,
  required Map<String, String> headers,
  required bool Function() cancelled,
  String? range,
  String? ifRange,
}) async {
  final gate = ProviderRequestGate.instance;
  for (var redirects = 0; redirects <= 5; redirects++) {
    _checkCancelled(cancelled);
    if (!{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (original.scheme == 'https' && uri.scheme != 'https')) {
      throw UnsupportedError('Invalid media URL');
    }
    gate.check(original);
    gate.check(uri);
    final request = await client.getUrl(uri).timeout(_timeout);
    request.followRedirects = false;
    _vodHeaders(
      headers,
      uri.origin == original.origin,
    ).forEach(request.headers.set);
    request.headers.set('accept-encoding', 'identity');
    if (range != null) request.headers.set('range', range);
    if (ifRange != null) request.headers.set('if-range', ifRange);
    final response = await request.close().timeout(_timeout);
    final retry = response.headers.value('retry-after');
    try {
      for (final host in {original, uri}) {
        gate.recordResponse(host, response.statusCode, retryAfter: retry);
      }
      gate.check(original);
      gate.check(uri);
    } on ProviderRequestBlocked {
      try {
        await gate.flushCooldowns();
      } finally {
        await response.take(0).drain<void>();
      }
      rethrow;
    }
    if (!response.isRedirect) return (response: response, uri: uri);
    final location = response.headers.value('location');
    await response.take(0).drain<void>();
    if (location == null) break;
    uri = uri.resolve(location);
  }
  throw const HttpException('Invalid media redirect');
}

String? _videoExtension(List<int> first) {
  if (first.length >= 189 && first[0] == 0x47 && first[188] == 0x47) {
    return 'ts';
  }
  if (first.length < 8) return null;
  final signature = String.fromCharCodes(first, 0, 8);
  if (signature.startsWith('\x1a\x45\xdf\xa3')) return 'mkv';
  if (signature.startsWith('RIFF') &&
      first.length >= 12 &&
      String.fromCharCodes(first, 8, 12) == 'AVI ') {
    return 'avi';
  }
  const boxes = {
    'ftyp',
    'styp',
    'moof',
    'sidx',
    'moov',
    'mdat',
    'emsg',
    'prft',
  };
  if (boxes.contains(signature.substring(4))) return 'mp4';
  return null;
}

// Only descend to sample descriptions. Never scan media bytes for DRM tags.
Future<void> _checkMp4(File file, int length, bool Function() cancelled) async {
  const path = ['moov', 'trak', 'mdia', 'minf', 'stbl', 'stsd'];
  const incomplete = HttpException('Incomplete MP4');
  final input = await file.open();
  var metadata = false;
  var media = false;

  Future<void> boxes(int start, int end, int depth) async {
    while (start < end) {
      _checkCancelled(cancelled);
      await input.setPosition(start);
      final bytes = await input.read(16);
      if (bytes.length < 8) throw incomplete;
      final header = ByteData.sublistView(bytes);
      final type = String.fromCharCodes(bytes, 4, 8);
      var size = header.getUint32(0);
      final headerSize = size == 1 ? 16 : 8;
      if (size == 0) {
        size = end - start;
      } else if (size == 1) {
        if (bytes.length < 16) throw incomplete;
        size = header.getUint64(8);
      }
      if (size < headerSize || size > end - start) throw incomplete;
      if (type == 'pssh' || type == 'encv' || type == 'enca') {
        throw UnsupportedError('Protected MP4');
      }
      if (depth == 0 && type == 'moov') metadata = true;
      if (depth == 0 && type == 'mdat' && size > headerSize) media = true;
      if (depth < path.length && type == path[depth]) {
        // stsd starts with version, flags and entry count.
        final skip = headerSize + (type == 'stsd' ? 8 : 0);
        if (skip > size) throw incomplete;
        await boxes(start + skip, start + size, depth + 1);
      }
      start += size;
    }
  }

  try {
    await boxes(0, length, 0);
    if (!metadata || !media) throw incomplete;
  } finally {
    await input.close();
  }
}

// Only strong, bounded entity tags can be reused with If-Range.
final _strongTag = RegExp(r'^"[a-zA-Z0-9._:-]{1,128}"$');

Future<String> downloadVod({
  required StreamInfo stream,
  required Directory directory,
  required HttpClient client,
  required bool Function() cancelled,
  required void Function(int, int?) progress,
  required Future<int?> Function() freeBytes,
}) async {
  final original = Uri.tryParse(stream.url);
  if (original == null || stream.isLive) throw UnsupportedError('Not VOD');
  final part = File(p.join(directory.path, 'video.part'));
  final resume = File(p.join(directory.path, 'video.resume'));
  var offset = 0;
  var expected = 0;
  String? tag;
  String? extension;
  if (await part.exists() &&
      await resume.exists() &&
      await resume.length() <= 160) {
    final lines = await resume.readAsLines(encoding: latin1);
    if (lines.length == 2 && _strongTag.hasMatch(lines[1])) {
      expected = int.tryParse(lines[0]) ?? 0;
      final length = await part.length();
      if (length > 0 && length < expected) {
        extension = _videoExtension(
          await part.openRead(0, length.clamp(0, 189)).first,
        );
        if (extension != null) {
          offset = length;
          tag = lines[1];
        }
      }
    }
  }

  Future<({HttpClientResponse response, Uri uri})> open() => _openVod(
    client: client,
    uri: original,
    original: original,
    headers: stream.headers,
    cancelled: cancelled,
    range: offset > 0 ? 'bytes=$offset-' : null,
    ifRange: offset > 0 ? tag : null,
  );

  try {
    var opened = await open();
    var response = opened.response;
    if (offset > 0) {
      final valid =
          response.statusCode == 206 &&
          response.headers.value('etag') == tag &&
          response.headers.value('content-range') ==
              'bytes $offset-${expected - 1}/$expected' &&
          (response.contentLength == -1 ||
              response.contentLength == expected - offset);
      if (!valid) {
        offset = 0;
        if (response.statusCode == 206 || response.statusCode == 416) {
          await response.take(0).drain<void>();
          opened = await open();
          response = opened.response;
        }
      }
    }
    if (offset == 0) {
      // Some VOD providers include Content-Range even for a complete HTTP 200.
      final range = response.headers['content-range']?.join(',');
      final length = response.contentLength;
      final fullRange = length > 0 && range == 'bytes 0-${length - 1}/$length';
      if (response.statusCode != 200 || (range != null && !fullRange)) {
        await response.take(0).drain<void>();
        throw const HttpException('Invalid download response');
      }
    }

    final chunks = StreamIterator(response.timeout(_timeout));
    RandomAccessFile? output;
    try {
      final mime = response.headers.contentType?.mimeType ?? '';
      final buffer = BytesBuilder(copy: false);
      while (buffer.length < 12 && await chunks.moveNext()) {
        _checkCancelled(cancelled);
        buffer.add(chunks.current);
      }
      if (buffer.isEmpty) throw const HttpException('Empty download');
      var first = buffer.takeBytes();
      final prefix = utf8
          .decode(first.take(64).toList(), allowMalformed: true)
          .trimLeft();
      if (offset == 0 &&
          (mime.contains('mpegurl') ||
              opened.uri.path.toLowerCase().endsWith('.m3u8') ||
              original.path.toLowerCase().endsWith('.m3u8') ||
              prefix.startsWith('#EXTM3U'))) {
        const limit = 2 * 1024 * 1024;
        buffer.add(first);
        while (buffer.length <= limit && await chunks.moveNext()) {
          _checkCancelled(cancelled);
          buffer.add(chunks.current);
        }
        if (buffer.length > limit) throw UnsupportedError('Playlist too large');
        return await downloadVodHls(
          playlist: utf8.decode(buffer.takeBytes()),
          uri: opened.uri,
          headers: _vodHeaders(
            stream.headers,
            opened.uri.origin == original.origin,
          ),
          directory: directory,
          client: client,
          cancelled: cancelled,
          progress: progress,
          freeBytes: freeBytes,
        );
      }
      if (mime.contains('html') ||
          mime.contains('json') ||
          prefix.toLowerCase().startsWith('<html') ||
          prefix.toLowerCase().startsWith('<!doctype') ||
          response.compressionState !=
              HttpClientResponseCompressionState.notCompressed) {
        throw UnsupportedError('Invalid video response');
      }
      if (offset == 0) {
        if (first.first == 0x47 && first.length < 189) {
          buffer.add(first);
          while (buffer.length < 189 && await chunks.moveNext()) {
            buffer.add(chunks.current);
          }
          first = buffer.takeBytes();
        }
        extension = _videoExtension(first);
        if (extension == 'mkv' &&
            (mime == 'video/webm' ||
                opened.uri.path.toLowerCase().endsWith('.webm'))) {
          extension = 'webm';
        }
        if (extension == null) throw UnsupportedError('Unsupported video');
      }

      final size = offset > 0 ? expected : response.contentLength;
      if (size < 0 && !response.headers.chunkedTransferEncoding) {
        throw UnsupportedError('Unknown end of video');
      }
      await _checkSpace(freeBytes, size >= 0 ? size - offset : first.length);
      _checkCancelled(cancelled);
      output = await part.open(
        mode: offset > 0 ? FileMode.append : FileMode.write,
      );
      if (offset == 0) {
        final etag = response.headers.value('etag');
        if (size > 0 && etag != null && _strongTag.hasMatch(etag)) {
          await resume.writeAsString('$size\n$etag', flush: true);
        } else if (await resume.exists()) {
          await resume.delete();
        }
      }
      var written = offset;
      var checked = written;
      List<int> chunk = first;
      do {
        _checkCancelled(cancelled);
        if (written - checked >= 8 * 1024 * 1024) {
          await _checkSpace(
            freeBytes,
            size >= 0 ? size - written : chunk.length,
          );
          checked = written;
        }
        await output.writeFrom(chunk);
        written += chunk.length;
        progress(written, size < 0 ? null : size);
        _checkCancelled(cancelled);
        if (!await chunks.moveNext()) break;
        chunk = chunks.current;
      } while (true);
      if ((size >= 0 && written != size) ||
          (extension == 'ts' && written % 188 != 0)) {
        throw const HttpException('Incomplete video');
      }
      await output.flush();
      await output.close();
      output = null;
      if (extension == 'mp4') await _checkMp4(part, written, cancelled);
      _checkCancelled(cancelled);
      final name = 'video.$extension';
      await part.rename(p.join(directory.path, name));
      if (await resume.exists()) await resume.delete();
      if (size < 0) progress(written, written);
      return name;
    } finally {
      await output?.close();
      await chunks.cancel();
    }
  } on FormatException {
    throw UnsupportedError('Invalid media format');
  } on HttpException {
    // dart:io can include the signed media URL in an exception.
    throw const HttpException('Download interrupted');
  }
}
