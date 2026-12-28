import 'dart:convert';
import 'dart:io';

import '../sources/source.dart';
import 'media_info.dart';
import 'metadata_provider.dart';
import 'net.dart';

typedef _CommonsImage = ({String image, Map<String, String> credit});

class WikimediaClient extends MetadataProvider {
  WikimediaClient({
    String language = 'en',
    HttpClient? http,
    this.requestInterval = const Duration(milliseconds: 550),
  }) : language = language == 'pl' ? 'pl' : 'en',
       _http =
           http ??
           (HttpClient()
             ..connectionTimeout = const Duration(seconds: 10)
             ..autoUncompress = false);

  static const providerName = 'wikimedia';
  static const _wikidata = 'www.wikidata.org';
  static const _commons = 'commons.wikimedia.org';
  static final _entityId = RegExp(r'^Q[1-9]\d*$');
  static final _titleYear = RegExp(r'[\[(]((?:18|19|20)\d{2})[\])]');
  static final _releaseTag = RegExp(
    r'\s*[\[(](?:4k|uhd|fhd|hd|sd|hdr|lq|cam|(?:multi|dual|(?:[a-z]{2,12} )?eng)[ -]+subs?)[\])]\s*',
    caseSensitive: false,
  );
  static final _articleQualifier = RegExp(
    r'\s*\((?:\d{4} )?(?:film|serial telewizyjny|tv series)(?:(?: z roku| z)? \d{4})?\)$',
    caseSensitive: false,
  );

  final String language;
  final HttpClient _http;
  final Duration requestInterval;
  Future<void> _queue = Future.value();
  DateTime _nextRequest = DateTime.fromMillisecondsSinceEpoch(0);
  bool _closed = false;
  String? _lastIdentity;
  (String, Map)? _lastWork;
  DateTime _expires = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  String get provider => providerName;

  @override
  String get authMode => 'public';

  static bool needsMetadata(MediaItem item) {
    if (item.kind == ContentKind.series) return needsSynopsis(item);
    if (item.kind != ContentKind.movie) return false;
    final info = MediaInfo.fromItem(item);
    return isMissing(item.description) ||
        isMissing(item.poster) ||
        isMissing(item.year) ||
        (item.rating ?? 0) <= 0 ||
        info.durationSeconds == null ||
        info.cast.isEmpty ||
        info.cast.take(8).any((member) => member.photoUrl == null) ||
        info.directors.isEmpty ||
        info.genres.isEmpty ||
        info.writers.isEmpty ||
        info.producers.isEmpty ||
        info.awards.isEmpty;
  }

  static bool needsSynopsis(MediaItem item) {
    if (isMissing(item.description)) return true;
    final metadata = item.extra['metadata'];
    final tvmaze = metadata is Map ? metadata['tvmaze'] : null;
    return item.kind == ContentKind.series &&
        tvmaze is Map &&
        tvmaze['overview'] == item.description;
  }

  static bool isMissing(String? value) =>
      value == null ||
      const {
        '',
        '-',
        '--',
        'null',
        'n/a',
        'unknown',
      }.contains(value.trim().toLowerCase());

  String matchIdentity(MediaItem item) => jsonEncode([
    item.kind == ContentKind.movie ? 5 : 4,
    language,
    item.kind.name,
    item.title,
    item.year,
    MediaInfo.fromItem(item).originalTitle,
    if (item.kind == ContentKind.series) _text(item.extra['providerTitle']),
    for (final (property, id) in _externalIds(item)) '$property=$id',
  ]);

  bool matchesCache(MediaItem item, ExternalMetadata cached) =>
      cached.payload['match_identity'] == matchIdentity(item);

  Future<String?> tvmazeId(MediaItem item) async {
    if (item.kind != ContentKind.series) return null;
    final match = await _work(item);
    return match == null ? null : _tvmazeId(match.$2);
  }

  static String? _tvmazeId(Map film) {
    final ids = _claims(film, 'P8600').whereType<String>().toSet();
    return ids.length == 1 && RegExp(r'^[1-9]\d{0,9}$').hasMatch(ids.single)
        ? ids.single
        : null;
  }

  // Only successful batch queries may record misses. A lone title waits for focus.
  Future<Map<String, ExternalMetadata?>> previewBatch(List<MediaItem> items) async {
    final byId = <MediaItem, (String, String)>{};
    final byTitle = <MediaItem, String>{};
    for (final item in items) {
      if (!safeMetadataTitle(item.title) || !needsMetadata(item)) continue;
      final id = _externalIds(item).firstOrNull;
      if (id != null) {
        byId[item] = id;
      } else {
        final title = _cleanTitle(item.title);
        if (!title.contains('|') && safeMetadataTitle(title) &&
            (item.kind == ContentKind.series || _year(item.year) != null ||
                _titleYear.hasMatch(item.title))) {
          byTitle[item] = title;
        }
      }
    }
    final results = <String, ExternalMetadata?>{};
    final matches = <MediaItem, MapEntry<String, Map>>{};
    final statements = {for (final (p, id) in byId.values) '$p=$id'};
    if (statements.length >= 2) {
      final result = await _get(_wikidata, {
        'action': 'query',
        'list': 'search',
        'srsearch': 'haswbstatement:${statements.join('|')}',
        'srlimit': '${statements.length * 2}',
      });
      final ids = _rows(_map(result['query'])['search'])
          .map((row) => row['title']).whereType<String>().where(_entityId.hasMatch).toSet();
      if (ids.length >= 2 && result['continue'] == null) {
        final entities = await _entities(ids);
        for (final entry in byId.entries) {
          final (property, id) = entry.value;
          final hits = entities.entries.where((e) => _isWork(e.value, entry.key.kind) &&
              _claims(e.value, property).any((value) => '$value' == id));
          results[entry.key.id] = null;
          if (hits.length == 1) matches[entry.key] = hits.single;
        }
      } else {
        for (final item in byId.keys) {
          results[item.id] = null;
        }
      }
    }
    if (byTitle.values.toSet().length >= 2) {
      final titles = <String>{};
      for (final entry in byTitle.entries) {
        final title = entry.value;
        final year = _year(entry.key.year) ?? _titleYear.firstMatch(entry.key.title)?[1];
        titles.add(title);
        if (entry.key.kind == ContentKind.series) {
          titles.add('$title (${language == 'pl' ? 'serial telewizyjny' : 'TV series'})');
        } else {
          titles.add('$title (film)');
          titles.add(language == 'pl' ? '$title (film z $year roku)' : '$title ($year film)');
        }
      }
      final entities = await _entities(const [], titles: titles);
      for (final entry in byTitle.entries) {
        final item = entry.key;
        final year = _year(item.year) ?? _titleYear.firstMatch(item.title)?[1];
        final hits = entities.entries.where((e) => _matchesTitle(e.value, entry.value, year, item.kind));
        results[item.id] = null;
        if (hits.length == 1) matches[item] = hits.single;
      }
    }
    final extracts = <MediaItem, ({String text, String url})>{};
    for (final locale in {language, 'en'}) {
      final articles = <MediaItem, String>{};
      for (final entry in matches.entries) {
        final item = entry.key;
        if (extracts.containsKey(item) || !needsSynopsis(item) ||
            (item.kind == ContentKind.series && locale != language)) {
          continue;
        }
        final title = _text(_map(_map(entry.value.value['sitelinks'])['${locale}wiki'])['title']);
        if (title != null && !title.contains('|')) articles[item] = title;
      }
      final titles = articles.values.toSet();
      if (titles.length < 2) continue;
      final host = '$locale.wikipedia.org';
      final response = await _optionalGet(host, {
        'action': 'query', 'titles': titles.join('|'), 'prop': 'extracts',
        'exintro': '1', 'explaintext': '1', 'exchars': '1000', 'exlimit': '${titles.length}',
      });
      for (final page in _rows(_map(response['query'])['pages'])) {
        final title = _text(page['title']);
        final text = _text(page['extract']);
        if (title == null || text == null) continue;
        for (final item in articles.keys.where((item) => articles[item] == title)) {
          extracts[item] = (text: text, url: Uri.https(host, '/wiki/${title.replaceAll(' ', '_')}').toString());
        }
      }
    }
    final posters = <MediaItem, String>{};
    final genres = <MediaItem, List<String>>{};
    for (final entry in matches.entries) {
      final film = entry.value.value;
      final file = _claims(film, 'P3383').whereType<String>().firstOrNull;
      if (file != null && !file.contains('|') && isMissing(entry.key.poster)) {
        posters[entry.key] = _fileKey(file);
      }
      if (MediaInfo.fromItem(entry.key).genres.isEmpty) {
        genres[entry.key] = _claimIds(film, 'P136').take(4).toList();
      }
    }
    final images = posters.values.toSet().length >= 2
        ? await _commonsImages(posters.values, width: 500)
        : const <String, _CommonsImage>{};
    final genreIds = genres.values.expand((ids) => ids).toSet();
    var labels = <String, Map>{};
    if (genres.values.where((ids) => ids.isNotEmpty).length >= 2 && genreIds.length >= 2) {
      try {
        labels = await _entities(genreIds, labelsOnly: true);
      } catch (_) {
        // Genre labels are optional.
      }
    }
    for (final entry in matches.entries) {
      final item = entry.key;
      final names = genres[item]?.map((id) => _label(labels[id])).whereType<String>().toList();
      results[item.id] = _metadata(
        item, entry.value.key, entry.value.value, MediaInfo.fromItem(item),
        true, null, extracts[item], images[posters[item]],
        {if (names != null && names.isNotEmpty) 'genres': names},
      );
    }
    return results;
  }

  Future<ExternalMetadata?> searchPreview(MediaItem item) =>
      _search(item, preview: true);

  @override
  Future<ExternalMetadata?> search(
    MediaItem item, {
    ExternalMetadata? cachedPreview,
    void Function(ExternalMetadata)? onSynopsis,
  }) => _search(item, preview: false, cachedPreview: cachedPreview, onSynopsis: onSynopsis);

  Future<ExternalMetadata?> _search(
    MediaItem item, {
    required bool preview,
    ExternalMetadata? cachedPreview,
    void Function(ExternalMetadata)? onSynopsis,
  }) async {
    if (!needsMetadata(item)) return null;
    final series = item.kind == ContentKind.series;
    final info = MediaInfo.fromItem(item);
    if (preview &&
        !needsSynopsis(item) &&
        !isMissing(item.poster) &&
        !isMissing(item.year) &&
        info.durationSeconds != null &&
        info.genres.isNotEmpty &&
        (item.rating ?? 0) > 0) {
      return null;
    }
    final match = await _work(item);
    if (match == null) return null;
    final (id, film) = match;
    final cached = cachedPreview != null &&
            cachedPreview.providerKey == id &&
            matchesCache(item, cachedPreview)
        ? cachedPreview
        : null;
    final overview = cached?.overview == null &&
            (isMissing(item.description) ||
                (series && language == 'pl' && needsSynopsis(item)))
        ? await _extract(film, localizedOnly: series)
        : null;
    if (overview != null) {
      onSynopsis?.call(ExternalMetadata(
        provider: providerName,
        providerKey: id,
        overview: overview.text,
        payload: {'wikipedia_url': overview.url},
        refreshedAt: DateTime.now(),
      ));
    }
    final poster = cached?.poster == null && isMissing(item.poster) ? await _poster(film) : null;
    final credits = await _credits(film, info, preview: preview);
    return _metadata(item, id, film, info, preview, cached, overview, poster, credits);
  }

  ExternalMetadata? _metadata(
    MediaItem item,
    String id,
    Map film,
    MediaInfo info,
    bool preview,
    ExternalMetadata? cached,
    ({String text, String url})? overview,
    _CommonsImage? poster,
    Map<String, Object> credits,
  ) {
    final series = item.kind == ContentKind.series;
    final rating = (item.rating ?? 0) > 0 ? null : _rating(film);
    final linkedShow = series ? _tvmazeId(film) : null;
    final titleYear = _year(item.year) ?? _titleYear.firstMatch(item.title)?[1];
    final dates = _dates(film).toList()..sort();
    final releaseDate =
        dates.where((date) => _year(date) == titleYear).firstOrNull ??
        dates.firstOrNull;
    final minutes = info.durationSeconds == null ? _minutes(film) : null;
    final year = isMissing(item.year) ? _year(releaseDate) : null;
    if (cached == null && overview == null &&
        poster == null &&
        year == null &&
        rating == null &&
        linkedShow == null &&
        minutes == null &&
        (info.releaseDate != null || releaseDate == null) &&
        credits.isEmpty &&
        (preview ||
            (info.writers.isNotEmpty &&
                info.producers.isNotEmpty &&
                info.awards.isNotEmpty))) {
      return null;
    }
    return ExternalMetadata(
      provider: providerName,
      providerKey: id,
      overview: overview?.text ?? cached?.overview,
      poster: poster?.image ?? cached?.poster,
      year: year,
      rating: rating?.value,
      payload: {
        ...?cached?.payload,
        'id': id,
        'match_identity': matchIdentity(item),
        if (!preview) 'film_credits_checked': true,
        'tvmaze_id': ?linkedShow,
        'rating_source': ?rating?.source,
        'rating_date': ?rating?.date,
        if (overview != null) 'wikipedia_url': overview.url,
        ...?poster?.credit,
        if (info.releaseDate == null && releaseDate != null)
          'release_date': releaseDate,
        'runtime': ?minutes,
        ...credits,
      },
      refreshedAt: DateTime.now(),
    );
  }

  static Iterable<(String, String)> _externalIds(MediaItem item) sync* {
    final details = _map(item.extra['details']);
    final show = _map(_map(item.extra['metadata'])['tvmaze']);
    if (item.kind == ContentKind.series) {
      final id = '${show['id']}';
      if (RegExp(r'^[1-9]\d{0,9}$').hasMatch(id)) yield ('P8600', id);
    }
    final fields = [
      if (item.kind == ContentKind.series) _map(show['externals']),
      _map(details['info']),
      _map(details['movie_data']),
      details,
      item.extra,
    ];
    for (final (property, keys, pattern) in [
      ('P345', ['imdb_id', 'imdbId', 'imdb'], RegExp(r'^tt\d{7,12}$')),
      (
        item.kind == ContentKind.movie ? 'P4947' : 'P4983',
        ['tmdb_id', 'tmdbId', 'tmdb'],
        RegExp(r'^[1-9]\d{0,9}$'),
      ),
    ]) {
      final externalId = [
        for (final map in fields)
          for (final key in keys) map[key]?.toString().trim(),
        if (property == 'P345') item.providerId?.trim(),
      ].whereType<String>().where(pattern.hasMatch).firstOrNull;
      if (externalId != null) yield (property, externalId);
    }
  }

  // Reuse one match across the linked ID, preview and details lookups.
  Future<(String, Map)?> _work(MediaItem item) async {
    final identity = matchIdentity(item);
    if (DateTime.now().isBefore(_expires)) {
      if (_lastIdentity == identity) return _lastWork;
      final previous = _lastWork;
      final show = _map(_map(item.extra['metadata'])['tvmaze']);
      if (previous != null &&
          item.kind == ContentKind.series &&
          _isWork(previous.$2, item.kind) &&
          _tvmazeId(previous.$2) == '${show['id']}') {
        return previous;
      }
    }
    final work = await _findWork(item);
    _lastIdentity = identity;
    _lastWork = work;
    _expires = DateTime.now().add(const Duration(minutes: 1));
    return work;
  }

  Future<(String, Map)?> _findWork(MediaItem item) async {
    for (final (property, externalId) in _externalIds(item)) {
      final result = await _get(_wikidata, {
        'action': 'query',
        'list': 'search',
        'srsearch': 'haswbstatement:$property=$externalId',
        'srlimit': '8',
      });
      final ids = _rows(_map(result['query'])['search'])
          .map((row) => row['title']);
      final entities = await _entities(ids);
      final matched = entities.entries
          .where(
            (entry) =>
                _isWork(entry.value, item.kind) &&
                _claims(
                  entry.value,
                  property,
                ).any((value) => '$value' == externalId),
          )
          .toList();
      if (matched.length == 1) {
        return (matched.single.key, matched.single.value);
      }
    }

    final year = _year(item.year) ?? _titleYear.firstMatch(item.title)?[1];
    if (year == null && item.kind == ContentKind.movie) return null;
    final titles = {
      item.title,
      if (item.kind == ContentKind.series) ?_text(item.extra['providerTitle']),
      ?MediaInfo.fromItem(item).originalTitle,
    };
    for (final raw in titles) {
      final matches = await _findByTitle(raw, year, item.kind);
      if (matches.isNotEmpty) {
        return matches.length == 1
            ? (matches.single.key, matches.single.value)
            : null;
      }
    }
    return null;
  }

  static String _cleanTitle(String raw) => stripPolishReleaseTag(raw)
        .replaceFirst(
          RegExp(r'^\s*[A-Z]{2,4}(?:\s+(?:4[Kk]|UHD|FHD|HD|SD))?\s*[-|:]\s*'),
          '',
        )
        .replaceFirst(_titleYear, ' ')
        .replaceAll(_releaseTag, ' ')
        .trim();

  Future<List<MapEntry<String, Map>>> _findByTitle(
    String raw,
    String? year,
    ContentKind kind,
  ) async {
    final title = _cleanTitle(raw);
    if (!safeMetadataTitle(raw) || !safeMetadataTitle(title)) {
      return [];
    }
    for (final locale in {language, 'en'}) {
      final result = await _get(_wikidata, {
        'action': 'wbsearchentities',
        'search': title,
        'language': locale,
        'uselang': locale,
        'type': 'item',
        'limit': '8',
      });
      final entities = await _entities(
        _rows(result['search']).map((row) => row['id']),
      );
      final matches = entities.entries
          .where((entry) => _matchesTitle(entry.value, title, year, kind))
          .toList();
      if (matches.isNotEmpty) return matches;
    }
    return [];
  }

  static bool _matchesTitle(Map film, String title, String? year, ContentKind kind) =>
      _isWork(film, kind) &&
      _titles(film).any((value) => _normalize(value) == _normalize(title)) &&
      (year == null ||
          _dates(film, property: kind == ContentKind.series ? 'P580' : 'P577')
              .any((date) => _year(date) == year));

  Future<Map<String, Map>> _entities(
    Iterable<Object?> values, {
    bool creditsOnly = false,
    bool labelsOnly = false,
    Set<String>? titles,
  }) async {
    final ids = values.whereType<String>().where(_entityId.hasMatch).toSet();
    if (ids.isEmpty && titles == null) return {};
    final result = await _get(_wikidata, {
      'action': 'wbgetentities',
      if (titles == null)
        'ids': ids.join('|')
      else ...{
        'sites': '${language}wiki',
        'titles': titles.join('|'),
      },
      'languages': {language, 'en'}.join('|'),
      'props': labelsOnly
          ? 'labels'
          : creditsOnly
          ? 'labels|aliases|claims'
          : 'labels|aliases|claims|sitelinks',
      if (!creditsOnly && !labelsOnly)
        'sitefilter': {
          for (final locale in {language, 'en'}) '${locale}wiki',
        }.join('|'),
    });
    final entities = _map(result['entities']);
    if (titles != null) ids.addAll(entities.keys.whereType<String>().where(_entityId.hasMatch));
    return {
      for (final id in ids)
        if (entities[id] is Map) id: entities[id] as Map,
    };
  }

  Future<({String text, String url})?> _extract(
    Map film, {
    bool localizedOnly = false,
  }) async {
    for (final locale in {language, if (!localizedOnly) 'en'}) {
      final title = _text(
        _map(_map(film['sitelinks'])['${locale}wiki'])['title'],
      );
      if (title == null) continue;
      final host = '$locale.wikipedia.org';
      final result = await _optionalGet(host, {
        'action': 'query',
        'titles': title,
        'prop': 'extracts',
        'exintro': '1',
        'explaintext': '1',
        'exchars': '1000',
        'redirects': '1',
      });
      final page = _rows(_map(result['query'])['pages']).firstOrNull;
      final text = _text(page?['extract']);
      if (text != null) {
        final article = _text(page?['title']) ?? title;
        if (localizedOnly &&
            _normalize(article.replaceFirst(_articleQualifier, '')) !=
                _normalize(title.replaceFirst(_articleQualifier, ''))) {
          continue;
        }
        return (
          text: text,
          url: Uri.https(
            host,
            '/wiki/${article.replaceAll(' ', '_')}',
          ).toString(),
        );
      }
    }
    return null;
  }

  Future<_CommonsImage?> _poster(Map film) async {
    final filename = _claims(film, 'P3383').whereType<String>().firstOrNull;
    if (filename == null) return null;
    return (await _commonsImages([filename], width: 500))[_fileKey(filename)];
  }

  Future<Map<String, _CommonsImage>> _commonsImages(
    Iterable<String> filenames, {
    required int width,
  }) async {
    final files = filenames
        .where((name) => !name.contains('|'))
        .map(_fileKey)
        .where((name) => name.isNotEmpty)
        .toSet();
    if (files.isEmpty) return {};
    final result = await _optionalGet(_commons, {
      'action': 'query',
      'titles': files.map((name) => 'File:$name').join('|'),
      'prop': 'imageinfo',
      'iiprop': 'url|extmetadata',
      'iiurlwidth': '$width',
      'iiextmetadatafilter':
          'License|LicenseShortName|LicenseUrl|Artist|Attribution|Restrictions',
    });
    final images = <String, _CommonsImage>{};
    for (final page in _rows(_map(result['query'])['pages'])) {
      final title = _text(page['title']);
      if (title == null || !title.startsWith('File:')) continue;
      final name = _fileKey(title.substring(5));
      if (!files.contains(name)) continue;
      final image = _licensedImage(title, _rows(page['imageinfo']).firstOrNull);
      if (image != null) images[name] = image;
    }
    return images;
  }

  static String _fileKey(String name) {
    final trimmed = name.replaceAll('_', ' ').trim();
    if (trimmed.isEmpty) return '';
    return trimmed[0].toUpperCase() + trimmed.substring(1);
  }

  _CommonsImage? _licensedImage(String title, Map? image) {
    final fields = _map(image?['extmetadata']);
    String? field(String name) => _text(_map(fields[name])['value']);
    final license = field('License')?.toLowerCase();
    final thumb = Uri.tryParse(_text(image?['thumburl']) ?? '');
    final licenseUrl = Uri.tryParse(field('LicenseUrl') ?? '');
    final publicDomain = const {'pd', 'cc-zero'}.contains(license);
    final creativeCommons = RegExp(r'^cc-by(?:-sa)?-(?:2\.0|2\.5|3\.0|4\.0)$')
        .hasMatch(license ?? '');
    final artist = (field('Attribution') ?? field('Artist'))
        ?.replaceAll(RegExp(r'<[^>]*>'), '')
        .trim();
    final validLicenseLink =
        licenseUrl?.scheme == 'https' &&
        licenseUrl?.host == 'creativecommons.org';
    if (field('Restrictions') != null ||
        (!publicDomain &&
            !(creativeCommons && validLicenseLink && _text(artist) != null)) ||
        thumb?.scheme != 'https' ||
        !const {
          'upload.wikimedia.org',
          'thumb.wikimedia.org',
        }.contains(thumb?.host)) {
      return null;
    }
    return (
      image: thumb.toString(),
      credit: {
        'commons_url': Uri.https(
          _commons,
          '/wiki/${title.replaceAll(' ', '_')}',
        ).toString(),
        'commons_license': field('LicenseShortName') ?? license!,
        if (validLicenseLink) 'commons_license_url': licenseUrl.toString(),
        if (_text(artist) != null) 'commons_artist': artist!,
      },
    );
  }

  Future<Map<String, Object>> _credits(
    Map film,
    MediaInfo info, {
    required bool preview,
  }) async {
    final genres = info.genres.isEmpty
        ? _claimIds(film, 'P136').take(4).toList()
        : <String>[];
    if (preview) {
      try {
        final labels = await _entities(genres, labelsOnly: true);
        final names = labels.values.map(_label).whereType<String>().toList();
        return {if (names.isNotEmpty) 'genres': names};
      } catch (_) {
        return {};
      }
    }
    final missingPhotos = {
      for (final member in info.cast.take(8))
        if (member.photoUrl == null) member.name.toLowerCase(),
    };
    final castIds = info.cast.isEmpty || missingPhotos.isNotEmpty
        ? _claimIds(film, 'P161').take(8).toSet()
        : <String>{};
    final fields = {
      if (info.cast.isEmpty) 'cast': castIds,
      if (info.directors.isEmpty)
        'director': _claimIds(film, 'P57').take(4).toList(),
      if (genres.isNotEmpty) 'genres': genres,
      if (info.writers.isEmpty)
        'writers': _claimIds(film, 'P58').take(8).toList(),
      if (info.producers.isEmpty)
        'producers': _claimIds(film, 'P162').take(8).toList(),
      if (info.awards.isEmpty)
        'awards_won': _claimIds(film, 'P166').take(16).toList(),
    };
    final Map<String, Map> entities;
    try {
      entities = await _entities([
        ...castIds,
        ...fields.values.expand((ids) => ids),
      ], creditsOnly: true);
    } catch (_) {
      return {};
    }
    final actorsByName = <String, List<Map>>{};
    for (final id in castIds) {
      final entity = entities[id];
      if (entity == null) continue;
      if (info.cast.isEmpty) {
        final name = _label(entity)?.toLowerCase();
        if (name != null) actorsByName.putIfAbsent(name, () => []).add(entity);
      } else {
        final aliases = {
          for (final row in _map(entity['labels']).values.whereType<Map>())
            if (_text(row['value']) case final label?) _normalize(label),
          for (final rows in _map(entity['aliases']).values)
            for (final row in _rows(rows))
              if (_text(row['value']) case final alias?) _normalize(alias),
        };
        for (final name in missingPhotos) {
          if (aliases.contains(_normalize(name))) {
            actorsByName.putIfAbsent(name, () => []).add(entity);
          }
        }
      }
    }
    final photoFiles = {
      for (final actor in actorsByName.entries)
        if (actor.value.length == 1)
          actor.key: ?_claims(
            actor.value.single,
            'P18',
          ).whereType<String>().firstOrNull,
    };
    final images = await _commonsImages(photoFiles.values, width: 150);
    final photos = {
      for (final entry in photoFiles.entries)
        if (images[_fileKey(entry.value)] case final image?)
          entry.key: {'photo_url': image.image, ...image.credit},
    };
    return {
      for (final entry in fields.entries)
        if (entry.value.any(entities.containsKey))
          entry.key: [for (final id in entry.value) ?_label(entities[id])],
      if (photos.isNotEmpty) 'cast_photos': photos,
    };
  }

  String? _label(Map? entity) {
    final labels = _map(entity?['labels']);
    return _text(_map(labels[language])['value']) ??
        _text(_map(labels['en'])['value']);
  }

  static Iterable<String> _titles(Map film) sync* {
    for (final row in _map(film['labels']).values.whereType<Map>()) {
      if (_text(row['value']) case final text?) yield text;
    }
    for (final rows in _map(film['aliases']).values) {
      for (final row in _rows(rows)) {
        if (_text(row['value']) case final text?) yield text;
      }
    }
    for (final value in _claims(film, 'P1476').whereType<Map>()) {
      if (_text(value['text']) case final text?) yield text;
    }
  }

  static bool _isWork(Map entity, ContentKind kind) =>
      _claimIds(entity, 'P31').any(
        (type) => kind == ContentKind.series
            ? type == 'Q5398426'
            : type == 'Q11424' || type == 'Q202866',
      );

  static Iterable<String> _claimIds(Map entity, String property) => _claims(
    entity,
    property,
  ).whereType<Map>().map((value) => value['id']).whereType<String>();

  static Iterable<Object> _claims(Map entity, String property) sync* {
    for (final row in _rows(_map(entity['claims'])[property])) {
      if (row['rank'] == 'deprecated') continue;
      final value = _map(_map(row['mainsnak'])['datavalue'])['value'];
      if (value != null) yield value as Object;
    }
  }

  static Iterable<String> _dates(Map film, {String property = 'P577'}) =>
      _claims(film, property)
          .whereType<Map>()
          .where(
            (value) =>
                value['precision'] is int && (value['precision'] as int) >= 9,
          )
          .map(
            (value) =>
                RegExp(r'^\+(\d{4}(?:-\d{2}-\d{2})?)T')
                    .firstMatch('${value['time']}')?[1],
          )
          .whereType<String>()
          .map(
            (value) => value.endsWith('-00-00') ? value.substring(0, 4) : value,
          );

  static ({double value, String source, String? date})? _rating(Map film) {
    ({double value, String source, String? date})? best;
    for (final row in _rows(_map(film['claims'])['P444'])) {
      if (row['rank'] == 'deprecated') continue;
      final qualifiers = _map(row['qualifiers']);
      final by = _rows(qualifiers['P447']);
      if (by.length != 1) continue;
      final id = _map(_map(by.single['datavalue'])['value'])['id'];
      final source = switch (id) {
        'Q37312' => 'IMDb',
        'Q150248' => 'Metacritic',
        _ => null,
      };
      if (source == null) continue;
      final raw = _map(_map(row['mainsnak'])['datavalue'])['value'];
      final score = RegExp(
        r'^(\d+(?:[.,]\d+)?)\s*/\s*(10|100)$',
      ).firstMatch('$raw');
      if (score == null || score[2] != (source == 'IMDb' ? '10' : '100')) {
        continue;
      }
      final value = double.parse(score[1]!.replaceAll(',', '.')) /
          (source == 'IMDb' ? 1 : 10);
      if (value <= 0 || value > 10) continue;
      final time = _rows(qualifiers['P585']).firstOrNull;
      final stamp = _map(_map(time?['datavalue'])['value']);
      final date = RegExp(
        r'^\+(\d{4}-\d{2}-\d{2})T',
      ).firstMatch('${stamp['time']}')?[1];
      if (best == null ||
          (best.source != source
              ? source == 'IMDb'
              : (date ?? '').compareTo(best.date ?? '') > 0)) {
        best = (value: value, source: source, date: date);
      }
    }
    return best;
  }

  static int? _minutes(Map film) {
    for (final value in _claims(film, 'P2047').whereType<Map>()) {
      final amount = double.tryParse('${value['amount']}');
      if (amount != null &&
          amount.isFinite &&
          amount > 0 &&
          '${value['unit']}'.endsWith('/Q7727')) {
        return amount.round();
      }
    }
    return null;
  }

  static String? _year(String? text) =>
      RegExp(r'^\d{4}').stringMatch(text?.trim() ?? '');
  static String _normalize(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();
  static Map _map(Object? value) => value is Map ? value : const {};
  static Iterable<Map> _rows(Object? value) =>
      value is List ? value.whereType<Map>() : const [];
  static String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  Future<Map> _optionalGet(String host, Map<String, String> query) async {
    try {
      return await _get(host, query);
    } catch (_) {
      return {};
    }
  }

  Future<Map> _get(String host, Map<String, String> query) {
    Future<Map> send({bool retry = true}) async {
      if (_closed) throw StateError('Wikimedia client closed');
      final wait = _nextRequest.difference(DateTime.now());
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      if (_closed) throw StateError('Wikimedia client closed');
      final operation = HttpOperation(kMetadataJsonWorkload);
      final uri = Uri.https(host, '/w/api.php', {
        ...query,
        'origin': '*',
        'format': 'json',
        'formatversion': '2',
      });
      final response = await readMetadataResponse(uri, operation, () async {
        if (_closed) throw StateError('Wikimedia client closed');
        _nextRequest = DateTime.now().add(requestInterval);
        final request = await operation.wait(_http.getUrl(uri));
        request.headers.set(
          HttpHeaders.userAgentHeader,
          'TVBro/1.0 (https://tvbro.online/support)',
        );
        return operation.wait(request.close());
      });
      final data = response.status == HttpStatus.ok
          ? _map(jsonDecode(utf8.decode(response.bytes)))
          : const {};
      final code = _map(data['error'])['code'];
      if (retry && (const {502, 503, 504}.contains(response.status) ||
          const {'readonly', 'maxlag', 'timeout', 'cirrussearch-too-busy-error'}
              .contains(code))) {
        await Future<void>.delayed(code == 'maxlag'
            ? const Duration(seconds: 5)
            : const Duration(seconds: 1));
        return send(retry: false);
      }
      if (response.status != HttpStatus.ok) {
        throw StateError('Wikimedia HTTP ${response.status}');
      }
      if (data['error'] != null) {
        if (code == 'ratelimited' || code == 'actionthrottledtext') {
          ProviderRequestGate.instance.recordResponse(uri, HttpStatus.tooManyRequests);
        }
        final reason = code is String && RegExp(r'^[a-z0-9_-]{1,48}$').hasMatch(code)
            ? code : 'unknown';
        throw StateError('Wikimedia API error: $reason');
      }
      return data;
    }
    final result = _queue.then((_) => send());
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  @override
  void close() {
    _closed = true;
    _lastWork = null;
    _lastIdentity = null;
    _http.close(force: true);
  }
}
