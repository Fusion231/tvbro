part of 'vod_transfer.dart';

typedef VodFileInfo = ({int? bytes, int? width, int? height});

const _probeLimit = 256 * 1024;

Future<VodFileInfo> probeVod({
  required StreamInfo stream,
  required HttpClient client,
  required bool Function() cancelled,
}) async {
  const unknown = (bytes: null, width: null, height: null);
  final uri = Uri.tryParse(stream.url);
  if (uri == null ||
      stream.isLive ||
      uri.path.toLowerCase().endsWith('.m3u8')) {
    return unknown;
  }
  final opened = await _openVod(
    client: client,
    uri: uri,
    original: uri,
    headers: stream.headers,
    cancelled: cancelled,
    range: 'bytes=0-${_probeLimit - 1}',
  );
  final response = opened.response;
  final span = _probeSpan(response);
  final mime = response.headers.contentType?.mimeType ?? '';
  if (span == null ||
      cancelled() ||
      response.compressionState !=
          HttpClientResponseCompressionState.notCompressed ||
      opened.uri.path.toLowerCase().endsWith('.m3u8') ||
      mime.contains('mpegurl') ||
      mime.contains('html') ||
      mime.contains('json')) {
    await response.take(0).drain<void>();
    _checkCancelled(cancelled);
    return unknown;
  }

  final buffer = Uint8List(_probeLimit);
  var used = 0;
  await for (final chunk in response.timeout(_timeout)) {
    _checkCancelled(cancelled);
    final end = (used + chunk.length).clamp(0, _probeLimit);
    buffer.setRange(used, end, chunk);
    used = end;
    if (used == _probeLimit) break;
  }
  _checkCancelled(cancelled);
  if (span.length >= 0 && used != span.length.clamp(0, _probeLimit)) {
    return unknown;
  }
  final prefix = Uint8List.sublistView(buffer, 0, used);
  final extension = _videoExtension(prefix);
  if (extension == null) return unknown;
  final size = switch (extension) {
    'mp4' => _mp4Dimensions(prefix),
    'mkv' => _mkvDimensions(prefix),
    _ => null,
  };
  return (bytes: span.total, width: size?.$1, height: size?.$2);
}

({int length, int? total})? _probeSpan(HttpClientResponse response) {
  final length = response.contentLength;
  final range = response.headers['content-range']?.join(',');
  if (response.statusCode == 200) {
    if (range != null &&
        (length <= 0 || range != 'bytes 0-${length - 1}/$length')) {
      return null;
    }
    return (length: length, total: length > 0 ? length : null);
  }
  if (response.statusCode != 206 || range == null) return null;
  final match = RegExp(r'^bytes 0-(\d+)/(\d+|\*)$').firstMatch(range);
  if (match == null) return null;
  final end = int.tryParse(match[1]!);
  final total = int.tryParse(match[2]!);
  if (end == null ||
      end >= _probeLimit ||
      (match[2] != '*' && (total == null || total <= end)) ||
      (length >= 0 && length != end + 1)) {
    return null;
  }
  return (length: end + 1, total: total);
}

(int, int)? _mp4Dimensions(Uint8List bytes) {
  const path = ['moov', 'trak', 'tkhd'];
  final data = ByteData.sublistView(bytes);

  (int, int)? boxes(int start, int end, int depth) {
    while (start + 8 <= end) {
      var length = data.getUint32(start);
      final type = String.fromCharCodes(bytes, start + 4, start + 8);
      final header = length == 1 ? 16 : 8;
      if (start + header > end) return null;
      if (length == 1) {
        length = data.getUint64(start + 8);
      } else if (length == 0) {
        length = end - start;
      }
      if (length < header) return null;
      final body = start + header;
      final next = start + length.clamp(0, end - start);
      if (type == path[depth]) {
        if (type != 'tkhd') {
          final size = boxes(body, next, depth + 1);
          if (size != null) return size;
        } else if (body < next && bytes[body] <= 1) {
          // tkhd uses 16.16 dimensions after the version-dependent timestamps.
          final offset = body + (bytes[body] == 0 ? 76 : 88);
          if (offset + 8 > next) return null;
          final width = data.getUint16(offset);
          final height = data.getUint16(offset + 4);
          if (width > 0 && height > 0) return (width, height);
        }
      }
      start = next;
    }
    return null;
  }

  return boxes(0, bytes.length, 0);
}

(int, int)? _mkvDimensions(Uint8List bytes) {
  // Segment, Tracks, TrackEntry, Video. Skip SeekHead and media payloads.
  const path = [0x18538067, 0x1654ae6b, 0xae, 0xe0];

  (int, int)? elements(int start, int end, int depth) {
    int? readVint({required bool id}) {
      if (start >= end) return null;
      final count = 9 - bytes[start].bitLength;
      if (count > (id ? 4 : 8) || start + count > end) return null;
      var value = bytes[start++] & (id ? 0xff : 0xff >> count);
      for (var i = 1; i < count; i++) {
        value = (value << 8) | bytes[start++];
      }
      if (!id && value == (1 << (count * 7)) - 1) return -1;
      return value;
    }

    int? width, height;
    while (start < end) {
      final id = readVint(id: true);
      final length = readVint(id: false);
      if (id == null || length == null) return null;
      if (length < 0 && id != path.first) return null;
      final next = length < 0 ? end : start + length.clamp(0, end - start);
      if (depth < path.length) {
        if (id == path[depth]) {
          final size = elements(start, next, depth + 1);
          if (size != null) return size;
        }
      } else if (id == 0xb0 || id == 0xba) {
        if (length > 8 || next - start != length) return null;
        var value = 0;
        for (var i = start; i < next; i++) {
          value = (value << 8) | bytes[i];
        }
        if (value <= 0 || value > 65535) return null;
        if (id == 0xb0) {
          width = value;
        } else {
          height = value;
        }
        if (width != null && height != null) return (width, height);
      }
      start = next;
    }
    return null;
  }

  return elements(0, bytes.length, 0);
}
