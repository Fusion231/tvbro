import '../player/channel_variants.dart';
import '../sources/source.dart';
import 'app_database.dart';
import 'source_hint_parser.dart';

final _fullHd = RegExp(r'\bfull[ .-]*hd\b', caseSensitive: false);
final _ultraHd = RegExp(r'\bultra[ .-]*hd\b', caseSensitive: false);
final _dimensions = RegExp(
  r'^\d{3,4}\s*[x×]\s*(\d{3,4})$',
  caseSensitive: false,
);
final _edges = RegExp(r'^[\s|:.-]+|[\s|:.-]+$');
final _year = RegExp(r'\b(?:19|20)\d{2}\b');

String _markers(String text) => text
    .replaceAll('_', ' ')
    .replaceAll(_fullHd, 'FHD')
    .replaceAll(_ultraHd, 'UHD');

String _rawTitle(MediaItem item) => providerSourceTitle(item) ?? item.title;

String? movieQualityLabel(MediaItem item) {
  for (final tag in [
    item.extra['resolution'],
    item.extra['quality'],
    _rawTitle(item),
  ]) {
    if (tag is! String) continue;
    final height = _dimensions.firstMatch(tag.trim())?[1];
    final label = switch (channelResolution(
      height == null ? _markers(tag) : '${height}p',
    )) {
      4320 => '8K',
      2160 => '4K',
      1440 => 'QHD',
      1080 => 'FHD',
      720 => 'HD',
      576 || 480 => 'SD',
      _ => null,
    };
    if (label != null) return label;
  }
  return null;
}

String? _title(MediaItem item) {
  final title = channelVariantIdentity(_markers(_rawTitle(item)))
      .replaceAll(_edges, '');
  return title.isEmpty || title == 'untitled' ? null : title;
}

String? _knownId(Object? value) {
  final id = value?.toString().trim();
  return const {
        '',
        '0',
        'null',
        'n/a',
        'unknown',
        '-',
      }.contains(id?.toLowerCase())
      ? null
      : id;
}

String? _id(MediaItem item) {
  final details = item.extra['details'];
  final info = details is Map ? details['info'] : null;
  // The generic providerId can be replaced when metadata is enriched.
  for (final fields in [
    item.extra,
    if (info is Map) info,
    if (details is Map) details,
  ]) {
    for (final key in const [
      'tmdb',
      'tmdb_id',
      'tmdbId',
      'imdb_id',
      'kinopoisk_id',
    ]) {
      final id = _knownId(fields[key]);
      if (id != null) return id;
    }
  }
  return _knownId(item.providerId);
}

bool sameMovieVersionGroup(MediaItem a, MediaItem b) {
  if (a.kind != ContentKind.movie || b.kind != ContentKind.movie) return false;
  final title = _title(a);
  if (title == null || title != _title(b)) return false;
  final yearA = _year.firstMatch(a.year ?? '')?[0];
  final yearB = _year.firstMatch(b.year ?? '')?[0];
  if (yearA != null && yearB != null && yearA != yearB) return false;
  for (final key in const [
    'sourceId',
    'source_id',
    'edition',
    'audio',
    'audio_codec',
    'audio_language',
    'audio_lang',
    'language',
    'lang',
    'subtitle_language',
    'subtitles',
  ]) {
    if (a.extra[key] != b.extra[key]) return false;
  }
  final idA = _id(a);
  final idB = _id(b);
  if (idA != null && idB != null) return idA == idB;
  return movieQualityLabel(a) != null || movieQualityLabel(b) != null;
}

List<MediaItem> groupMovieVersions(List<MediaItem> items) {
  final byTitle = <String, List<List<MediaItem>>>{};
  final result = <MediaItem>[];
  for (final item in items) {
    final title = item.kind == ContentKind.movie ? _title(item) : null;
    if (title != null) {
      final groups = byTitle[title] ??= [];
      // An unknown year or ID must not bridge two different known movies.
      final match = groups
          .where(
            (group) =>
                group.every((other) => sameMovieVersionGroup(item, other)),
          )
          .firstOrNull;
      if (match != null) {
        match.add(item);
        continue;
      }
      groups.add([item]);
    }
    result.add(item);
  }
  return result;
}

Future<List<MediaItem>> movieVersions(
  AppDatabase db,
  String sourceId,
  MediaItem selected, {
  bool Function(MediaItem)? visible,
}) async {
  final versions = [selected];
  if (selected.kind != ContentKind.movie) return versions;
  final title = _title(selected);
  if (title == null) return versions;
  final candidates = await db.readMovieCandidates(sourceId, title);
  for (final item in candidates) {
    if (item.id != selected.id &&
        (visible == null || visible(item)) &&
        versions.every((other) => sameMovieVersionGroup(item, other))) {
      versions.add(item);
    }
  }
  return versions;
}
