import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'source.dart';

/// Locally classified VOD from the same download as the live channel list.
class M3uMediaCatalog {
  final Map<ContentKind, List<MediaCategory>> categories;
  final Map<ContentKind, List<MediaItem>> roots;
  final Map<String, List<MediaItem>> children;

  const M3uMediaCatalog({
    this.categories = const {},
    this.roots = const {},
    this.children = const {},
  });
}

final _m3uEpisodePatterns = [
  (
    pattern: RegExp(r'\bS(\d{1,3})[\s._-]*E(\d{1,4})\b', caseSensitive: false),
    needsVodHint: false,
  ),
  (
    pattern: RegExp(r'\b(\d{1,3})x(\d{1,4})\b', caseSensitive: false),
    needsVodHint: true,
  ),
  (
    pattern: RegExp(
      r'\b(?:Season|Sezon)\s*(\d{1,3})[\s._-]*(?:Episode|Ep\.?|Odcinek|Odc\.?)\s*(\d{1,4})\b',
      caseSensitive: false,
    ),
    needsVodHint: false,
  ),
];
final _m3uMovieExtension = RegExp(
  r'\.(?:mkv|mp4|m4v|avi|mov|wmv|webm|mpg|mpeg|flv)$',
  caseSensitive: false,
);
final _seriesTrailingSeparator = RegExp(r'[\s._\-|:]+$');
final _seriesWhitespace = RegExp(r'\s+');

String _seriesId(String group, String title) {
  final normalized = title.toLowerCase().replaceAll(_seriesWhitespace, ' ');
  return 'm3u-series:${sha256.convert(utf8.encode(jsonEncode([group, normalized])))}';
}

/// Collects series keys across batches before reusing unambiguous old keys.
class M3uSeriesIdentities {
  final _current = <String>{};
  final _legacyBySeries = <String, String?>{};
  final _seriesByLegacy = <String, String?>{};

  void _record(String id, String? legacyId) {
    _current.add(id);
    if (legacyId == null || legacyId == id) return;
    if (_legacyBySeries.putIfAbsent(id, () => legacyId) != legacyId) {
      _legacyBySeries[id] = null;
    }
    if (_seriesByLegacy.putIfAbsent(legacyId, () => id) != id) {
      _seriesByLegacy[legacyId] = null;
    }
  }

  late final _replacements = {
    for (final MapEntry(key: id, value: legacyId) in _legacyBySeries.entries)
      if (legacyId != null &&
          _seriesByLegacy[legacyId] == id &&
          !_current.contains(legacyId))
        id: legacyId,
  };

  /// Resolves a series or season after all batches have been parsed.
  String resolve(String id) {
    if (_replacements.isEmpty) return id;
    final separator = id.indexOf(':season:');
    if (separator == -1) return _replacements[id] ?? id;
    final root = _replacements[id.substring(0, separator)];
    return root == null ? id : '$root${id.substring(separator)}';
  }

  bool get hasReplacements => _replacements.isNotEmpty;

  void keepFavorite(String id) => _replacements.remove(id);
}

/// Strong provider hints win over filename guesses. Genre/category names
/// alone cannot turn a movie-themed live TV channel into a movie.
class M3uMediaBuilder {
  M3uMediaBuilder(this.seriesIdentities);

  final M3uSeriesIdentities seriesIdentities;
  final _movies = <String, MediaItem>{};
  final _series = <String, MediaItem>{};
  final _seasons = <String, Map<int, MediaItem>>{};
  final _episodes = <String, Map<String, MediaItem>>{};
  final _categories = <ContentKind, Map<String, MediaCategory>>{};

  bool add(
    Channel entry, {
    String? mediaType,
    bool media = false,
    bool radio = false,
  }) {
    if (radio) return false;
    final explicit = mediaType?.trim().toLowerCase();
    if (explicit == 'live' || explicit == 'radio') return false;
    final uri = Uri.tryParse(entry.extra['url'] as String? ?? '');
    final parts = uri?.pathSegments ?? const <String>[];
    final pathKind = parts.isEmpty ? '' : parts.first.toLowerCase();
    late final videoFile = _m3uMovieExtension.hasMatch(uri?.path ?? '');
    late final hasVodHint =
        media ||
        pathKind == 'series' ||
        explicit == 'series' ||
        explicit == 'episode' ||
        videoFile;
    RegExpMatch? episode;
    for (final (:pattern, :needsVodHint) in _m3uEpisodePatterns) {
      final match = pattern.firstMatch(entry.name);
      if (match == null) continue;
      // A terminal 1x02 marker is stronger than live shorthand such as 24x7.
      final terminalEpisode = match.start > 0 &&
          match.end == entry.name.length &&
          match[2]!.length >= 2;
      if (needsVodHint && !terminalEpisode && !hasVodHint) continue;
      episode = match;
      break;
    }
    final ContentKind kind;
    if (explicit == 'series' || explicit == 'episode') {
      kind = ContentKind.episode;
    } else if (explicit == 'movie' || explicit == 'vod') {
      kind = ContentKind.movie;
    } else if (media) {
      kind = episode != null || pathKind == 'series'
          ? ContentKind.episode
          : ContentKind.movie;
    } else if (pathKind == 'live') {
      return false;
    } else if (pathKind == 'series') {
      kind = ContentKind.episode;
    } else if (const {'movie', 'movies', 'vod'}.contains(pathKind)) {
      kind = ContentKind.movie;
    } else if (episode != null) {
      kind = ContentKind.episode;
    } else if (videoFile) {
      kind = ContentKind.movie;
    } else {
      return false;
    }

    final group = entry.categoryId ?? 'Uncategorized';
    final rootKind = kind == ContentKind.movie ? kind : ContentKind.series;
    (_categories[rootKind] ??= {}).putIfAbsent(
      group,
      () => MediaCategory(id: group, title: group, kind: rootKind),
    );
    if (kind == ContentKind.movie) {
      _movies.putIfAbsent(
        entry.id,
        () => MediaItem(
          id: entry.id,
          title: entry.name,
          kind: ContentKind.movie,
          categoryId: group,
          poster: entry.logo,
          extra: entry.extra,
        ),
      );
      return true;
    }

    final prefix = episode == null
        ? entry.name
        : entry.name.substring(0, episode.start);
    final title = prefix.replaceFirst(_seriesTrailingSeparator, '').trim();
    final seriesTitle = title.isEmpty ? entry.name : title;
    // Keep language, year and provider category: removing them merges unrelated
    // remakes, dubbed versions or groups. The digest never exposes locators.
    final seriesId = _seriesId(group, seriesTitle);
    // Older parsers treated the first comma after the last quote as metadata.
    final lastQuote = entry.name.lastIndexOf('"');
    final legacyComma = lastQuote == -1
        ? -1
        : entry.name.indexOf(',', lastQuote);
    String? legacyId;
    if (legacyComma != -1 && legacyComma < prefix.length) {
      final legacyTitle = prefix
          .substring(legacyComma + 1)
          .replaceFirst(_seriesTrailingSeparator, '')
          .trim();
      final legacyName = legacyTitle.isEmpty
          ? entry.name.substring(legacyComma + 1).trim()
          : legacyTitle;
      if (legacyName.isNotEmpty) legacyId = _seriesId(group, legacyName);
    }
    seriesIdentities._record(seriesId, legacyId);
    final seasonNumber = episode == null ? 1 : int.parse(episode.group(1)!);
    final episodeNumber = episode == null ? null : int.parse(episode.group(2)!);
    final seasonId = '$seriesId:season:$seasonNumber';
    _series.putIfAbsent(
      seriesId,
      () => MediaItem(
        id: seriesId,
        title: seriesTitle,
        kind: ContentKind.series,
        categoryId: group,
        poster: entry.logo,
      ),
    );
    (_seasons[seriesId] ??= {}).putIfAbsent(
      seasonNumber,
      () => MediaItem(
        id: seasonId,
        title: 'Season $seasonNumber',
        kind: ContentKind.season,
        parentId: seriesId,
        categoryId: group,
        poster: entry.logo,
        seasonNumber: seasonNumber,
      ),
    );
    (_episodes[seasonId] ??= {}).putIfAbsent(
      entry.id,
      () => MediaItem(
        id: entry.id,
        title: entry.name,
        kind: ContentKind.episode,
        parentId: seasonId,
        categoryId: group,
        poster: entry.logo,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        extra: {...entry.extra}..remove('catchupSource'),
      ),
    );
    return true;
  }

  M3uMediaCatalog build({bool preserveSeriesIds = false}) {
    String resolve(String id) =>
        preserveSeriesIds ? seriesIdentities.resolve(id) : id;
    List<MediaItem> items(Iterable<MediaItem> rows) {
      if (!preserveSeriesIds) return rows.toList();
      return rows.map((row) {
        final id = resolve(row.id);
        final parent = row.parentId;
        final parentId = parent == null ? null : resolve(parent);
        return id == row.id && parentId == parent
            ? row
            : row.copyWith(id: id, parentId: parentId);
      }).toList();
    }

    final children = <String, List<MediaItem>>{};
    for (final entry in _seasons.entries) {
      children[resolve(entry.key)] = items(entry.value.values)
        ..sort((a, b) => a.seasonNumber!.compareTo(b.seasonNumber!));
    }
    for (final entry in _episodes.entries) {
      children[resolve(entry.key)] = items(entry.value.values)
        ..sort((a, b) {
          final order = (a.episodeNumber ?? 0).compareTo(b.episodeNumber ?? 0);
          return order != 0 ? order : a.id.compareTo(b.id);
        });
    }
    return M3uMediaCatalog(
      categories: _categories.map(
        (kind, rows) => MapEntry(kind, rows.values.toList()),
      ),
      roots: {
        ContentKind.movie: _movies.values.toList(),
        ContentKind.series: items(_series.values),
      },
      children: children,
    );
  }
}
