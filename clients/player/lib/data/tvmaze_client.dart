import 'dart:convert';
import 'dart:io';

import '../sources/source.dart';
import 'metadata_provider.dart';
import 'net.dart';

/// Public, keyless series metadata. Payloads retain their source URL and
/// CC BY-SA attribution; TVmaze IDs never share the TMDB/TVDB ID namespace.
class TvmazeClient extends MetadataProvider {
  TvmazeClient({
    HttpClient? http,
    this.requestInterval = const Duration(milliseconds: 550),
    this.requestGate,
  }) : _http =
           http ??
           (HttpClient()
             ..connectionTimeout = const Duration(seconds: 15)
             ..idleTimeout = const Duration(seconds: 5)
             ..maxConnectionsPerHost = 1
             ..autoUncompress = false);

  final HttpClient _http;
  final Duration requestInterval;
  final ProviderRequestGate? requestGate;
  Future<void> _queue = Future.value();
  DateTime _nextRequest = DateTime.fromMillisecondsSinceEpoch(0);
  bool _closed = false;

  @override
  String get provider => 'tvmaze';

  @override
  String get authMode => 'public';

  Future<ExternalMetadata?> searchPreview(MediaItem item) =>
      _search(item, preview: true);

  @override
  Future<ExternalMetadata?> search(MediaItem item) =>
      _search(item, preview: false);

  Future<ExternalMetadata?> _search(
    MediaItem item, {
    required bool preview,
  }) async {
    if (item.kind != ContentKind.series) return null;
    final cached = item.extra['metadata'];
    final own = cached is Map ? cached[provider] : null;
    final ownId =
        (own is Map ? _id(own['id']) : null) ?? _id(item.extra['tvmaze_id']);
    const embeds = {'embed[]': ['cast', 'images']};
    if (ownId != null) {
      final details = await _get('/shows/$ownId', preview ? const {} : embeds);
      if (details is Map && _id(details['id']) == ownId) {
        return _map(details, item, castChecked: !preview);
      }
    }
    if (!safeMetadataTitle(item.title)) return null;
    final title = stripPolishReleaseTag(item.title)
        .replaceAll(RegExp(r'^[A-Z]{2,4}\s*[-|:]\s*'), '')
        .replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)'), ' ')
        .replaceAll(
          RegExp(r'\b(4k|uhd|fhd|hd|sd)\b', caseSensitive: false),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (title.isEmpty) return null;
    final results = await _get('/search/shows', {'q': title});
    Map? best;
    var bestScore = 0.0;
    final target = _normalize(title);
    for (final entry in results is List ? results.whereType<Map>() : <Map>[]) {
      final show = entry['show'];
      if (show is! Map || _id(show['id']) == null) continue;
      final name = _normalize(_text(show['name']) ?? '');
      if (name.isEmpty) continue;
      final left = target.split(' ').toSet();
      final right = name.split(' ').toSet();
      var score = target == name
          ? 1.0
          : left.intersection(right).length / left.union(right).length;
      final year = _year(show['premiered']);
      if (item.year != null && year != null) {
        score += _year(item.year) == year ? 0.2 : -0.2;
      }
      if (score > bestScore) {
        best = show;
        bestScore = score;
      }
    }
    if (best == null || bestScore < 0.62) return null;
    if (preview) return _map(best, item);
    try {
      final id = _id(best['id'])!;
      final details = await _get('/shows/$id', embeds);
      if (details is Map && _id(details['id']) == id) {
        return _map(details, item, castChecked: true);
      }
    } catch (_) {
      // Keep the matched synopsis when the optional cast request fails.
    }
    return _map(best, item);
  }

  Future<ExternalMetadata?> episodeDetails(
    String showId,
    int season,
    int number,
  ) async {
    if (_id(showId) == null || season < 1 || number < 1) return null;
    final episode = await _get('/shows/$showId/episodebynumber', {
      'season': '$season',
      'number': '$number',
    });
    if (episode is! Map ||
        episode['season'] != season ||
        episode['number'] != number) {
      return null;
    }
    final episodeId = _id(episode['id']);
    if (episodeId == null) return null;

    Future<List?> credits(String path) async {
      try {
        final result = await _get('/episodes/$episodeId/$path');
        return result is List ? result : null;
      } catch (_) {
        return null;
      }
    }

    final guestCast = await credits('guestcast');
    final guestCrew = await credits('guestcrew');
    return ExternalMetadata(
      provider: provider,
      providerKey: episodeId,
      payload: {
        'id': episodeId,
        'series_tvmaze_id': showId,
        'season': season,
        'number': number,
        'airdate': episode['airdate'],
        if (guestCast != null)
          'guest_cast': [
            for (final row in guestCast.whereType<Map>())
              if (row['person'] is Map)
                {
                  'name': row['person']['name'],
                  'character': row['character'] is Map
                      ? row['character']['name']
                      : null,
                },
          ],
        if (guestCrew != null)
          'episode_crew': [
            for (final row in guestCrew.whereType<Map>())
              if (row['person'] is Map)
                {'name': row['person']['name'], 'job': row['type']},
          ],
      },
      refreshedAt: DateTime.now(),
    );
  }

  Future<dynamic> _get(String path, [Map<String, dynamic> query = const {}]) {
    final operation = _queue.then((_) async {
      if (_closed) throw StateError('TVmaze client closed');
      final wait = _nextRequest.difference(DateTime.now());
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      if (_closed) throw StateError('TVmaze client closed');
      final uri = Uri.https('api.tvmaze.com', path, query);
      final operation = HttpOperation(kMetadataJsonWorkload);
      final result = await readMetadataResponse(uri, operation, () async {
        if (_closed) throw StateError('TVmaze client closed');
        _nextRequest = DateTime.now().add(requestInterval);
        final request = await operation.wait(_http.getUrl(uri));
        request.headers.set(HttpHeaders.userAgentHeader, 'TVBro');
        return operation.wait(request.close());
      }, requestGate: requestGate);
      if (result.status == HttpStatus.notFound) return null;
      if (result.status != HttpStatus.ok) {
        throw StateError('TVmaze HTTP ${result.status}');
      }
      return jsonDecode(utf8.decode(result.bytes, allowMalformed: true));
    });
    _queue = operation.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }

  ExternalMetadata _map(Map data, MediaItem item, {bool castChecked = false}) {
    final id = _id(data['id'])!;
    final embedded = data['_embedded'];
    final cast = embedded is Map ? embedded['cast'] : null;
    final images = embedded is Map ? embedded['images'] : null;
    final castRows = cast is List ? cast.whereType<Map>() : const <Map>[];
    final network = data['network'] ?? data['webChannel'];
    final country = network is Map ? network['country'] : null;
    final rating = data['rating'];
    return ExternalMetadata(
      provider: provider,
      providerKey: id,
      title: _text(data['name']),
      overview: _summary(data['summary']),
      poster: _image(data['image']) ?? _artwork(images, 'poster'),
      backdrop: _artwork(images, 'background'),
      year: _year(data['premiered']) ?? item.year,
      rating: rating is Map && rating['average'] is num
          ? (rating['average'] as num).toDouble()
          : null,
      payload: {
        ...Map<String, dynamic>.from(data)..remove('_embedded'),
        if (castChecked) 'images_checked': true,
        'logo_url': ?_artwork(images, 'typography'),
        'attribution_url': 'https://www.tvmaze.com/shows/$id',
        'license_url': 'https://creativecommons.org/licenses/by-sa/4.0/',
        'overview': _summary(data['summary']),
        'runtime': data['runtime'] ?? data['averageRuntime'],
        'first_air_date': data['premiered'],
        if (country is Map) 'country': country['name'],
        if (castChecked)
          'credits': {
            'cast': [
              for (final row in castRows)
                if (row['person'] is Map)
                  {
                    'name': row['person']['name'],
                    'character': row['character'] is Map
                        ? row['character']['name']
                        : null,
                    'photo_url': _image(row['person']['image']),
                  },
            ],
          },
      },
      refreshedAt: DateTime.now(),
    );
  }

  String? _artwork(Object? images, String type) {
    if (images is! List) return null;
    String? fallback;
    for (final image in images.whereType<Map>()) {
      if (image['type'] != type) continue;
      final sizes = image['resolutions'];
      final original = sizes is Map ? sizes['original'] : null;
      if (original is! Map) continue;
      final uri = Uri.tryParse(_text(original['url']) ?? '');
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        continue;
      }
      if (image['main'] == true) return uri.toString();
      fallback ??= uri.toString();
    }
    return fallback;
  }

  String? _id(Object? value) {
    final number = int.tryParse('$value');
    return number != null && number > 0 ? '$number' : null;
  }

  String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;
  String? _year(Object? value) => RegExp(r'^\d{4}').stringMatch('$value');
  String? _image(Object? value) =>
      value is Map ? _text(value['medium']) ?? _text(value['original']) : null;
  String _normalize(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  String? _summary(Object? value) {
    var text = _text(value);
    if (text == null) return null;
    text = text.replaceAll(RegExp(r'<[^>]*>'), ' ');
    text = text.replaceAllMapped(
      RegExp(
        r'&(#x[0-9a-f]+|#\d+|amp|lt|gt|quot|apos|nbsp);',
        caseSensitive: false,
      ),
      (match) {
        final entity = match[1]!.toLowerCase();
        const named = {
          'amp': '&',
          'lt': '<',
          'gt': '>',
          'quot': '"',
          'apos': "'",
          'nbsp': ' ',
        };
        if (named.containsKey(entity)) return named[entity]!;
        final code = entity.startsWith('#x')
            ? int.tryParse(entity.substring(2), radix: 16)
            : int.tryParse(entity.substring(1));
        return code != null &&
                code > 0 &&
                code <= 0x10ffff &&
                (code < 0xd800 || code > 0xdfff)
            ? String.fromCharCode(code)
            : '';
      },
    );
    return _text(text.replaceAll(RegExp(r'\s+'), ' '));
  }

  @override
  void close() {
    _closed = true;
    _http.close(force: true);
  }
}
