import 'dart:convert';
import 'dart:io';

import '../sources/source.dart';
import 'metadata_provider.dart';
import 'net.dart';

class MdblistClient implements MetadataProvider {
  final String apiKey;
  final HttpClient _http;

  MdblistClient({required this.apiKey, HttpClient? http})
    : _http =
          http ??
          (HttpClient()
            ..connectionTimeout = _connectTimeout
            ..autoUncompress = false);

  static const _connectTimeout = Duration(seconds: 15);

  static const providerKey = 'mdblist';
  static const _base = 'https://api.mdblist.com';

  @override
  String get provider => providerKey;

  @override
  String get authMode => 'api_key';

  @override
  bool get ratingsOnly => true;

  @override
  Future<ExternalMetadata?> search(MediaItem item) async {
    final id = _providerId(item);
    if (id == null) return null;
    final mediaType = item.kind == ContentKind.series ? 'show' : 'movie';
    final uri = Uri.parse(
      '$_base/${id.provider}/$mediaType/${Uri.encodeComponent(id.value)}/',
    ).replace(queryParameters: {'apikey': apiKey});
    final data = await _request(uri);
    if (data is! Map) return null;
    return _metadata(data, id.value);
  }

  bool matchesCache(MediaItem item, ExternalMetadata cached) {
    final id = _providerId(item, batch: true);
    final lookup = cached.payload['batch_lookup'];
    return lookup == null || (id != null && lookup == '${id.provider}:${id.value}');
  }

  Future<Map<String, ExternalMetadata?>> previewBatch(List<MediaItem> items) async {
    final groups = <String, Map<String, String>>{};
    for (final item in items) {
      if ((item.rating ?? 0) > 0) continue;
      final id = _providerId(item, batch: true);
      if (id == null) continue;
      final valid = id.provider == 'imdb'
          ? RegExp(r'^tt[0-9]{7,12}$')
          : RegExp(r'^[1-9][0-9]{0,9}$');
      if (valid.hasMatch(id.value)) {
        groups.putIfAbsent(id.provider, () => {})[item.id] = id.value;
      }
    }
    final results = <String, ExternalMetadata?>{};
    final type = items.first.kind == ContentKind.series ? 'show' : 'movie';
    for (final group in groups.entries) {
      final ids = group.value.values.toSet();
      if (ids.length < 2) continue;
      final provider = group.key;
      final uri = Uri.parse('$_base/$provider/$type/').replace(queryParameters: {'apikey': apiKey});
      final data = await _request(uri, ids: [
        for (final id in ids) provider == 'imdb' ? id : int.parse(id),
      ]);
      if (data is! List) continue;
      final rows = <String, Map>{};
      for (final row in data.whereType<Map>()) {
        final keys = row['ids'];
        final id = (keys is Map ? keys[provider] : null) ?? row['${provider}_id'] ?? row[provider];
        if (ids.contains('$id')) rows['$id'] = row;
      }
      for (final entry in group.value.entries) {
        final row = rows[entry.value];
        final result = row == null ? null : _metadata({
          ...row, 'batch_lookup': '$provider:${entry.value}',
        }, entry.value);
        results[entry.key] = result?.rating == null ? null : result;
      }
    }
    return results;
  }

  ExternalMetadata _metadata(Map data, String fallbackId) {
    final map = Map<String, dynamic>.from(data);
    return ExternalMetadata(
      provider: providerKey,
      providerKey: _firstString(map, ['id', 'imdb_id', 'title']) ?? fallbackId,
      rating: _rating(map),
      payload: map,
      refreshedAt: DateTime.now(),
    );
  }

  @override
  Future<ExternalMetadata?> seasonMetadata(
    MediaItem series,
    MediaItem season,
  ) async => null;

  @override
  Future<ExternalMetadata?> episodeMetadata(
    MediaItem season,
    MediaItem episode,
  ) async => null;

  Future<dynamic> _request(Uri uri, {List<Object>? ids}) async {
    final operation = HttpOperation(kMetadataJsonWorkload);
    final result = await readMetadataResponse(uri, operation, () async {
      final request = await operation.wait(ids == null ? _http.getUrl(uri) : _http.postUrl(uri));
      if (ids != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode({'ids': ids}));
      }
      return operation.wait(request.close());
    });
    if (result.status != 200) {
      throw StateError('MDBList HTTP ${result.status}');
    }
    return jsonDecode(utf8.decode(result.bytes, allowMalformed: true));
  }

  ({String provider, String value})? _providerId(MediaItem item, {bool batch = false}) {
    final imdb = _firstString(item.extra, ['imdb_id', 'imdbId']);
    if (imdb != null) return (provider: 'imdb', value: imdb);
    final metadata = item.extra['metadata'];
    if (metadata is Map) {
      for (final provider in ['tmdb', 'tvdb']) {
        final payload = metadata[provider];
        if (payload is Map) {
          final imdbFromPayload = _firstString(payload, ['imdb_id', 'imdbId']);
          if (imdbFromPayload != null) {
            return (provider: 'imdb', value: imdbFromPayload);
          }
          final id = _firstString(payload, ['id', 'tvdb_id', 'tvdbId']);
          if (id != null && RegExp(r'^\d+$').hasMatch(id)) {
            return (provider: provider, value: id);
          }
        }
      }
    }
    final tmdb = _firstString(item.extra, ['tmdb_id', 'tmdbId']);
    if (tmdb != null && RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(tmdb)) {
      return (provider: 'tmdb', value: tmdb);
    }
    if (batch) return null;
    final direct = item.providerId;
    if (direct != null && RegExp(r'^\d+$').hasMatch(direct)) {
      return (provider: 'tmdb', value: direct);
    }
    return null;
  }

  double? _rating(Map<String, dynamic> map) {
    final score = _readDouble(map['score']);
    if (score != null) return score > 10 ? score / 10 : score;
    final ratings = map['ratings'];
    if (ratings is List) {
      for (final row in ratings.whereType<Map>()) {
        final rating = _readDouble(
          row['value'] ?? row['rating'] ?? row['score'],
        );
        if (rating != null) return rating > 10 ? rating / 10 : rating;
      }
    }
    return null;
  }

  String? _firstString(Map<dynamic, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value == null) continue;
      final text = value.toString().trim();
      if (text.isNotEmpty && text != 'null') return text;
    }
    return null;
  }

  double? _readDouble(dynamic value) {
    if (value is double) return value;
    if (value is int) return value.toDouble();
    if (value == null) return null;
    return double.tryParse(value.toString());
  }

  @override
  void close() => _http.close(force: true);
}
