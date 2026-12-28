import '../sources/source.dart';
import 'source_hint_parser.dart';

class MediaCastMember {
  final String name;
  final String? role;
  final String? photoUrl;
  final List<String> photoFallbackUrls;

  const MediaCastMember({
    required this.name,
    this.role,
    this.photoUrl,
    this.photoFallbackUrls = const [],
  });
}

/// Displayable details from provider data and already cached external metadata.
class MediaInfo {
  final List<MediaCastMember> cast;
  final List<String> directors;
  final List<String> creators;
  final List<String> writers;
  final List<String> producers;
  final List<String> awards;
  final String? airDate;
  final List<String> guestCast;
  final List<String> crew;
  final List<String> genres;
  final List<String> countries;
  final String? originalTitle;
  final String? releaseDate;
  final int? durationSeconds;

  const MediaInfo._({
    required this.cast,
    required this.directors,
    required this.creators,
    required this.writers,
    required this.producers,
    required this.awards,
    this.airDate,
    required this.guestCast,
    required this.crew,
    required this.genres,
    required this.countries,
    this.originalTitle,
    this.releaseDate,
    this.durationSeconds,
  });

  factory MediaInfo.fromItem(MediaItem item, {Duration? playbackDuration}) {
    final fields = _fields(item.extra).toList();
    final metadata = item.extra['metadata'];
    final wikimedia = metadata is Map ? metadata['wikimedia'] : null;
    final tvdb = metadata is Map ? metadata['tvdb'] : null;
    final wikiPhotos = wikimedia is Map ? wikimedia['cast_photos'] : null;
    final cast = <String, String>{};
    final roles = <String, List<String>>{};
    final photos = <String, Set<String>>{};
    for (final map in fields) {
      if (identical(map, wikimedia) && cast.isNotEmpty) continue;
      final credits = map['credits'];
      for (final value in [
        map['cast'],
        map['actors'],
        if (credits is Map) credits['cast'],
        if (identical(map, tvdb) && map['characters'] is List)
          _tvdbCast(map['characters'] as List),
      ]) {
        for (final member in _cast(value)) {
          final key = member.name.toLowerCase();
          cast.putIfAbsent(key, () => member.name);
          final photoUrl = member.photoUrl;
          (photos[key] ??= {}).addAll([?photoUrl, ...member.photoFallbackUrls]);
          final knownRoles = roles.putIfAbsent(key, () => []);
          final role = member.role;
          if (role != null &&
              !knownRoles.any(
                (value) => value.toLowerCase() == role.toLowerCase(),
              )) {
            knownRoles.add(role);
          }
        }
      }
    }
    if (wikiPhotos is Map) {
      for (final entry in photos.entries) {
        final portrait = _commonsPortrait(wikiPhotos[entry.key]);
        if (portrait != null) entry.value.add(portrait);
      }
    }
    final movie = item.kind == ContentKind.movie;
    final minimum = movie ? 5 * 60 : 1;
    final itemDuration = item.durationSeconds;
    final playedSeconds = movie ? playbackDuration?.inSeconds : null;
    return MediaInfo._(
      cast: [
        for (final entry in cast.entries)
          MediaCastMember(
            name: entry.value,
            role: roles[entry.key]!.isEmpty
                ? null
                : roles[entry.key]!.join(', '),
            photoUrl: photos[entry.key]!.firstOrNull,
            photoFallbackUrls: photos[entry.key]!.skip(1).toList(),
          ),
      ],
      directors: _firstList(fields, (map) sync* {
        yield* _names(map['director']);
        yield* _names(map['directors']);
        final credits = map['credits'];
        final crew = credits is Map ? credits['crew'] : null;
        if (crew is List) {
          for (final member in crew.whereType<Map>()) {
            if (_text(member['job'])?.toLowerCase() == 'director') {
              yield* _names(member);
            }
          }
        }
      }),
      creators: _firstList(fields, (map) sync* {
        yield* _names(map['created_by']);
        yield* _names(map['creator']);
        yield* _names(map['creators']);
      }),
      writers: _firstList(fields, (map) => _names(map['writers'])),
      producers: _firstList(fields, (map) => _names(map['producers'])),
      awards: _firstList(fields, (map) sync* {
        final awards = map['awards_won'];
        if (awards is List) {
          for (final award in awards) {
            if (_text(award) case final name?) yield name;
          }
        }
      }),
      airDate: item.kind == ContentKind.episode
          ? _firstText(fields, const ['airdate', 'air_date', 'aired',
              'releasedate', 'release_date', 'releaseDate'])
          : null,
      guestCast: _firstList(fields, (map) sync* {
        for (final member in _cast(map['guest_cast'])) {
          yield member.role == null ? member.name : '${member.name} (${member.role})';
        }
      }),
      crew: _firstList(fields, (map) sync* {
        final crew = map['episode_crew'];
        if (crew is List) {
          for (final member in crew.whereType<Map>()) {
            final name = _text(member['name']);
            final job = _text(member['job']);
            if (name != null) yield job == null ? name : '$name ($job)';
          }
        }
      }),
      genres: _firstList(fields, (map) sync* {
        yield* _names(map['genre']);
        yield* _names(map['genres']);
      }),
      countries: _firstList(fields, _countries),
      originalTitle: _firstText(fields, const [
        'original_title',
        'original_name',
        'o_name',
      ]),
      releaseDate: _firstText(fields, const [
        'releasedate',
        'release_date',
        'releaseDate',
        'first_air_date',
        'released',
      ]),
      durationSeconds: playedSeconds != null && playedSeconds > 0
          ? playedSeconds
          : (item.kind == ContentKind.episode
              ? episodeClockDuration(item.extra)
              : null) ??
          _firstDuration(fields, minimum: minimum) ??
          (itemDuration != null && itemDuration >= minimum
              ? itemDuration
              : null) ??
          (movie && metadata is Map
              ? _firstDuration([
                  for (final provider in const ['tmdb', 'tvdb', 'wikimedia'])
                    if (metadata[provider] case final Map payload) payload,
                ])
              : null),
    );
  }
}

Iterable<String> _countries(Map map) sync* {
  final structured = [
    ..._names(map['production_countries']),
    ..._names(map['origin_country']),
  ].where((name) => !isMediaLanguageName(name)).toList();
  if (structured.isNotEmpty) {
    yield* structured;
    return;
  }
  final names = [..._names(map['country']), ..._names(map['countries'])];
  // Eesti names the country as well as Estonian in some provider language lists.
  final languagesOnly =
      names.any(isMediaLanguageName) &&
      names.every(
        (name) => isMediaLanguageName(name) || name.toLowerCase() == 'eesti',
      );
  if (!languagesOnly) yield* names.where((name) => !isMediaLanguageName(name));
}

List<Map<String, dynamic>> _tvdbCast(List characters) => [
  for (final person in characters.whereType<Map>())
    if (person['peopleType'] == 'Actor')
      {
        'name': person['personName'],
        'character': person['name'],
        'photo_url': person['personImgURL'],
        'image': person['image'],
      },
];

// Deliberately inspect only known containers, never episode lists or other maps.
Iterable<Map> _fields(Map<String, dynamic> extra) sync* {
  final details = extra['details'];
  if (details is Map) {
    final info = details['info'];
    if (info is Map) yield info;
    yield details;
  }
  yield extra;
  final metadata = extra['metadata'];
  if (metadata is Map) {
    for (final provider in const ['tmdb', 'tvdb', 'tvmaze', 'wikimedia']) {
      final payload = metadata[provider];
      if (payload is Map) yield payload;
    }
  }
}

String? _text(Object? value) {
  if (value is! String) return null;
  final text = value.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (const {
        '',
        '-',
        '--',
        '0',
        'null',
        'none',
        'n/a',
        'unknown',
      }.contains(text.toLowerCase()) ||
      text.startsWith('{') ||
      text.startsWith('[')) {
    return null;
  }
  return text;
}

Iterable<String> _names(Object? value) sync* {
  if (value is List) {
    for (final entry in value) {
      yield* _names(entry);
    }
  } else if (value is Map) {
    final name = _text(value['name']) ?? _text(value['iso_3166_1']);
    if (name != null && !RegExp(r'^\d+$').hasMatch(name)) yield name;
  } else {
    if (value is! String || _text(value) == null) return;
    for (final part in value.split(RegExp(r'[,;/\n]'))) {
      final name = _text(part);
      if (name != null && !RegExp(r'^\d+$').hasMatch(name)) yield name;
    }
  }
}

Iterable<MediaCastMember> _cast(Object? value) sync* {
  if (value is List) {
    for (final entry in value) {
      yield* _cast(entry);
    }
  } else if (value is Map) {
    final name = _text(value['name']);
    if (name != null && !RegExp(r'^\d+$').hasMatch(name)) {
      final photos = _castPhotos(value).toList();
      yield MediaCastMember(
        name: name,
        role: _text(value['character']),
        photoUrl: photos.firstOrNull,
        photoFallbackUrls: photos.skip(1).toList(),
      );
    }
  } else {
    for (final name in _names(value)) {
      yield MediaCastMember(name: name);
    }
  }
}

Iterable<String> _castPhotos(Map member) sync* {
  for (final key in const ['profile_path', 'photo_url', 'image']) {
    final value = _text(member[key]);
    if (value == null) continue;
    if (key == 'profile_path' &&
        value.startsWith('/') &&
        !value.startsWith('//')) {
      yield 'https://image.tmdb.org/t/p/w185$value';
      continue;
    }
    final uri = Uri.tryParse(value);
    if (uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty) {
      yield value;
    }
  }
}

String? _commonsPortrait(Object? credit) {
  if (credit is! Map) return null;
  final photo = _text(credit['photo_url']);
  final uri = Uri.tryParse(photo ?? '');
  return uri?.scheme == 'https' &&
          const {
            'thumb.wikimedia.org',
            'upload.wikimedia.org',
          }.contains(uri?.host)
      ? photo
      : null;
}

List<String> _firstList(List<Map> fields, Iterable<String> Function(Map) read) {
  for (final map in fields) {
    final seen = <String>{};
    final values = [
      for (final name in read(map))
        if (seen.add(name.toLowerCase())) name,
    ];
    if (values.isNotEmpty) return values;
  }
  return const [];
}

String? _firstText(List<Map> fields, List<String> keys) {
  for (final map in fields) {
    for (final key in keys) {
      final value = _text(map[key]);
      if (value != null) return value;
    }
  }
  return null;
}

int? _firstDuration(List<Map> fields, {int minimum = 1}) {
  int? shortDuration;
  for (final map in fields) {
    // Some IPTV panels put a minute count in duration_secs beside a full clock.
    final clock = parseMediaClockDuration(map['duration']);
    if (clock != null &&
        (clock >= minimum || clock == _duration(map['duration_secs']))) {
      return clock;
    }
    for (final key in const ['duration_secs', 'duration_seconds', 'duration']) {
      final seconds = _duration(map[key]);
      if (seconds != null && seconds >= minimum) return seconds;
      shortDuration ??= seconds;
    }
    final runtime = _duration(map['runtime'], minutes: true);
    if (runtime != null && runtime >= minimum) return runtime;
    final episodes = map['episode_run_time'];
    if (episodes is List) {
      for (final value in episodes) {
        final seconds = _duration(value, minutes: true);
        if (seconds != null && seconds >= minimum) return seconds;
      }
    }
  }
  return shortDuration;
}

int? _duration(Object? value, {bool minutes = false}) {
  final text = value is num ? value.toString() : _text(value);
  if (text == null) return null;
  final numeric = num.tryParse(text);
  if (numeric != null && numeric.isFinite) {
    final seconds = (numeric * (minutes ? 60 : 1)).round();
    return seconds > 0 ? seconds : null;
  }
  return minutes ? null : parseMediaClockDuration(text);
}
