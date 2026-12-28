part of 'vod_transfer.dart';

Future<String> downloadVodHls({
  required String playlist,
  required Uri uri,
  required Map<String, String> headers,
  required Directory directory,
  required HttpClient client,
  required bool Function() cancelled,
  required void Function(int, int?) progress,
  required Future<int?> Function() freeBytes,
}) async {
  final original = uri;
  Future<({HttpClientResponse response, Uri uri})> open(
    Uri target, [
    HlsByteRange? range,
  ]) async {
    final span = range == null
        ? null
        : '${range.offset}-${range.offset + range.length - 1}';
    final result = await _openVod(
      client: client,
      uri: target,
      original: original,
      headers: headers,
      cancelled: cancelled,
      range: span == null ? null : 'bytes=$span',
    );
    final response = result.response;
    final actual = response.headers.value('content-range');
    final valid = span == null
        ? response.statusCode == 200 && actual == null
        : response.statusCode == 206 &&
              actual?.startsWith('bytes $span/') == true;
    if (!valid) {
      await response.take(0).drain<void>();
      throw HttpException('Invalid HLS response (HTTP ${response.statusCode})');
    }
    return result;
  }

  late HlsPlaylist media;
  try {
    for (var depth = 0; ; depth++) {
      _checkCancelled(cancelled);
      media = HlsPlaylist.parse(playlist, uri);
      if (playlist.contains('#EXT-X-SESSION-KEY:') ||
          playlist.contains('#EXT-X-I-FRAMES-ONLY') ||
          media.segments.any((segment) => segment.key != null)) {
        throw UnsupportedError('Unsupported HLS rendition');
      }
      if (media.variant == null) break;
      if (depth >= 3) throw UnsupportedError('Recursive HLS master');
      final opened = await open(media.variant!);
      uri = opened.uri;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in opened.response.timeout(_timeout)) {
        _checkCancelled(cancelled);
        bytes.add(chunk);
        if (bytes.length > 2 * 1024 * 1024) {
          throw UnsupportedError('HLS playlist too large');
        }
      }
      playlist = utf8.decode(bytes.takeBytes());
    }
  } on DvrException {
    throw UnsupportedError('Unsupported HLS playlist');
  } on FormatException {
    throw UnsupportedError('Invalid HLS playlist');
  }
  if (!media.ended || media.segments.isEmpty) {
    throw UnsupportedError('Expected finite HLS video');
  }

  // Only resume whole segments from exactly the same resolved rendition.
  final identity = sha256.convert(utf8.encode('$uri\n$playlist')).toString();
  final journal = File(p.join(directory.path, 'segments'));
  final saved = await journal.exists()
      ? await journal.readAsLines()
      : <String>[];
  final sizes = _hlsSizes(saved);
  final index = File(p.join(directory.path, 'index.m3u8'));
  if (await index.exists()) await index.delete();
  if (saved.firstOrNull != identity) {
    for (final name in sizes.keys) {
      final stale = File(p.join(directory.path, name));
      if (await stale.exists()) await stale.delete();
    }
    sizes.clear();
    await journal.writeAsString(identity, flush: true);
  }
  var total = 0;
  var next = 0;
  Future<String> save(Uri target, HlsByteRange? range, String extension) async {
    _checkCancelled(cancelled);
    final name = '${next++}.$extension';
    final file = File(p.join(directory.path, name));
    var size = sizes[name];
    if (size == null || !await _hlsFileMatches(file, size)) {
      final response = (await open(target, range)).response;
      final partial = File('${file.path}.part');
      final input = StreamIterator(response.timeout(_timeout));
      RandomAccessFile? output;
      try {
        final expected = range?.length ?? response.contentLength;
        if (expected < 0 && !response.headers.chunkedTransferEncoding) {
          throw UnsupportedError('Unknown end of HLS segment');
        }
        await _checkSpace(freeBytes, expected < 0 ? 0 : expected);
        _checkCancelled(cancelled);
        output = await partial.open(mode: FileMode.write);
        final prefix = <int>[];
        var received = 0;
        while (await input.moveNext()) {
          _checkCancelled(cancelled);
          final chunk = input.current;
          if (prefix.length < 189) {
            prefix.addAll(chunk.take(189 - prefix.length));
          }
          received += chunk.length;
          if (received > 64 * 1024 * 1024) {
            throw UnsupportedError('HLS segment too large');
          }
          await output.writeFrom(chunk);
          progress(total + received, null);
          _checkCancelled(cancelled);
        }
        if (received == 0 || (expected >= 0 && received != expected)) {
          throw const HttpException('Incomplete HLS segment');
        }
        if (_videoExtension(prefix) != (extension == 'ts' ? 'ts' : 'mp4')) {
          throw UnsupportedError('Unsupported HLS media');
        }
        if (extension == 'ts' && received % 188 != 0) {
          throw const HttpException('Incomplete MPEG-TS packet');
        }
        await output.flush();
        await output.close();
        output = null;
        await partial.rename(file.path);
        size = received;
        await journal.writeAsString(
          '\n$name $size',
          mode: FileMode.append,
          flush: true,
        );
      } finally {
        await input.cancel();
        await output?.close();
        if (await partial.exists()) await partial.delete();
      }
    }
    total += size;
    progress(total, null);
    return name;
  }

  final local = StringBuffer()
    ..writeln('#EXTM3U')
    ..writeln('#EXT-X-VERSION:7')
    ..writeln('#EXT-X-TARGETDURATION:${media.targetDuration.inSeconds}')
    ..writeln('#EXT-X-PLAYLIST-TYPE:VOD');
  HlsMap? previousMap;
  for (final segment in media.segments) {
    if (segment.discontinuity) local.writeln('#EXT-X-DISCONTINUITY');
    final map = segment.map;
    if (map != null && map != previousMap) {
      final name = await save(map.uri, map.range, 'mp4');
      local.writeln('#EXT-X-MAP:URI="$name"');
      previousMap = map;
    }
    final name = await save(
      segment.uri,
      segment.range,
      map == null ? 'ts' : 'm4s',
    );
    local
      ..writeln(
        '#EXTINF:${(segment.duration.inMicroseconds / 1000000).toStringAsFixed(6)},',
      )
      ..writeln(name);
  }
  local.writeln('#EXT-X-ENDLIST');
  _checkCancelled(cancelled);
  final draft = File('${index.path}.part');
  await draft.writeAsString(local.toString(), flush: true);
  _checkCancelled(cancelled);
  await draft.rename(index.path);
  progress(total, total);
  return 'index.m3u8';
}

Map<String, int> _hlsSizes(List<String> lines) {
  final entry = RegExp(r'^(\d+\.(?:mp4|ts|m4s)) (\d{1,9})$');
  return {
    for (final line in lines.skip(1))
      if (entry.firstMatch(line) case final match?)
        match[1]!: int.parse(match[2]!),
  };
}

Future<bool> _hlsFileMatches(File file, int size) async =>
    size > 0 &&
    await FileSystemEntity.type(file.path, followLinks: false) ==
        FileSystemEntityType.file &&
    await file.length() == size;

Future<bool> vodHlsComplete(Directory directory) async {
  try {
    final index = File(p.join(directory.path, 'index.m3u8'));
    final lines = await index.readAsLines();
    if (lines.isEmpty ||
        lines.first != '#EXTM3U' ||
        lines.last != '#EXT-X-ENDLIST') {
      return false;
    }
    final sizes = _hlsSizes(
      await File(p.join(directory.path, 'segments')).readAsLines(),
    );
    final map = RegExp(r'^#EXT-X-MAP:URI="(\d+\.mp4)"$');
    final tag = RegExp(
      r'^#(?:EXTM3U|EXT-X-(?:VERSION:\d+|TARGETDURATION:\d+|PLAYLIST-TYPE:VOD|DISCONTINUITY|ENDLIST)|EXTINF:\d+\.\d+,)$',
    );
    var segments = 0;
    for (final line in lines) {
      if (tag.hasMatch(line)) continue;
      final name = map.firstMatch(line)?[1] ?? line;
      final size = sizes.remove(name);
      if (size == null ||
          !await _hlsFileMatches(File(p.join(directory.path, name)), size)) {
        return false;
      }
      if (!name.endsWith('.mp4')) segments++;
    }
    return segments > 0 && sizes.isEmpty;
  } on FileSystemException {
    return false;
  } on FormatException {
    return false;
  }
}
