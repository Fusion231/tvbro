import '../data/library_repository.dart';
import '../sources/source.dart';

/// Provider order breaks ties when numbering is missing or duplicated.
List<MediaItem> orderPlaybackEpisodes(Iterable<MediaItem> episodes) {
  final result = episodes.toList();
  final order = {for (var i = 0; i < result.length; i++) result[i].id: i};
  final parentOrder = <String?, int>{};
  for (final item in result) {
    parentOrder.putIfAbsent(item.parentId, () => order[item.id]!);
  }
  int numbered(int? a, int? b) => a == null
      ? (b == null ? 0 : 1)
      : b == null
      ? -1
      : a.compareTo(b);
  result.sort((a, b) {
    final season = numbered(a.seasonNumber, b.seasonNumber);
    if (season != 0) return season;
    final parent = parentOrder[a.parentId]!.compareTo(parentOrder[b.parentId]!);
    if (parent != 0) return parent;
    final episode = numbered(a.episodeNumber, b.episodeNumber);
    return episode != 0 ? episode : order[a.id]!.compareTo(order[b.id]!);
  });
  return result;
}

MediaItem? adjacentPlaybackEpisode(
  List<MediaItem> episodes,
  String? currentId,
  int delta,
) {
  final current = episodes.indexWhere((episode) => episode.id == currentId);
  if (current < 0) return null;
  final next = current + delta;
  return next >= 0 && next < episodes.length ? episodes[next] : null;
}

bool prefetchPlaybackSeasons(Source source) =>
    source is! SourceCapabilityReporter ||
    (source as SourceCapabilityReporter)
        .sourceCapabilities
        .prefetchPlaybackSeasons;

Future<MediaLibrarySnapshot> _loadPlaybackChildren(
  LibraryRepository repo,
  ContentKind kind,
  MediaItem parent, {
  bool firstAvailable = false,
}) async {
  repo.loadToken = null;
  var snapshot = await repo.loadMedia(
    kind,
    parent: parent,
    enrichChildren: false,
  );
  while (snapshot.hasMore && (!firstAvailable || snapshot.items.isEmpty)) {
    final loadedPages = snapshot.loadedPages;
    repo.loadToken = null;
    snapshot = await repo.loadMoreMedia(
      kind,
      parent: parent,
      enrichChildren: false,
    );
    if (snapshot.loadedPages <= loadedPages) break;
  }
  return snapshot;
}

/// Load the playing series through the same provider-neutral cache as its
/// details screen. Stream URLs are deliberately resolved only after selection.
/// Keep provider/cached artwork, but never wait for external metadata lookups
/// for every season and episode before starting the selected stream.
Future<List<MediaItem>> loadPlaybackEpisodes(
  LibraryRepository repo,
  MediaItem current,
) async =>
    (await _loadPlaybackEpisodes(repo, current, lookAhead: false)).episodes;

typedef PlaybackEpisodeWindow = ({List<MediaItem> episodes, bool incomplete});

/// Keep the current season and the first available episode of its successor.
/// Paginated providers can prepare this after playback has already opened.
Future<PlaybackEpisodeWindow> loadPlaybackEpisodeWindow(
  LibraryRepository repo,
  MediaItem current,
) => _loadPlaybackEpisodes(repo, current, lookAhead: true);

Future<PlaybackEpisodeWindow> _loadPlaybackEpisodes(
  LibraryRepository repo,
  MediaItem current, {
  required bool lookAhead,
}) async {
  if (current.kind != ContentKind.episode) {
    return (episodes: const <MediaItem>[], incomplete: false);
  }
  final episodes = <String, MediaItem>{};
  final parentId = current.parentId;
  if (parentId == null) return (episodes: [current], incomplete: false);
  final parents = await repo.db.readMediaItemsByIds(
    repo.source.id,
    ContentKind.season,
    [parentId],
  );
  if (parents.isEmpty) {
    final cached = await repo.db.readMediaItems(
      repo.source.id,
      ContentKind.episode,
      parentId: parentId,
    );
    return (
      episodes: orderPlaybackEpisodes([
        ...cached,
        if (!cached.any((episode) => episode.id == current.id)) current,
      ]),
      incomplete: false,
    );
  }
  final currentSeason = parents.first;
  var seasons = <MediaItem>[currentSeason];
  var currentComplete = false;
  var incomplete = false;
  String? seriesArtwork;
  String? seriesCategory;
  final seriesId = currentSeason.parentId;
  if (seriesId != null) {
    final series = await repo.db.readMediaItemsByIds(
      repo.source.id,
      ContentKind.series,
      [seriesId],
    );
    if (series.isNotEmpty) {
      seriesCategory = series.first.categoryId;
      seriesArtwork = [
        series.first.backdrop,
        series.first.poster,
      ].whereType<String>().where((url) => url.isNotEmpty).firstOrNull;
      if (lookAhead || prefetchPlaybackSeasons(repo.source)) {
        try {
          final snapshot = await _loadPlaybackChildren(
            repo,
            ContentKind.season,
            series.first,
          );
          incomplete = snapshot.hasMore;
          if (!lookAhead ||
              snapshot.items.any((season) => season.id == currentSeason.id)) {
            seasons = orderPlaybackEpisodes([
              ...snapshot.items,
              if (!snapshot.items.any(
                (season) => season.id == currentSeason.id,
              ))
                currentSeason,
            ]);
          }
        } catch (_) {
          // A failed season refresh must not prevent playing the chosen episode.
          incomplete = true;
        }
      }
    }
  }
  for (final season in lookAhead ? [currentSeason] : seasons) {
    try {
      final snapshot = await _loadPlaybackChildren(
        repo,
        ContentKind.episode,
        season,
      );
      if (season.id == currentSeason.id) currentComplete = !snapshot.hasMore;
      for (final episode in snapshot.items) {
        episodes[episode.id] = episode.copyWith(
          seasonNumber: episode.seasonNumber ?? season.seasonNumber,
        );
      }
    } catch (_) {
      // Keep cached siblings when the provider cannot return a season.
      incomplete = true;
      final cached = await repo.db.readMediaItems(
        repo.source.id,
        ContentKind.episode,
        parentId: season.id,
      );
      for (final episode in cached) {
        episodes[episode.id] = episode.copyWith(
          seasonNumber: episode.seasonNumber ?? season.seasonNumber,
        );
      }
    }
  }
  episodes.putIfAbsent(
    current.id,
    () => current.copyWith(
      seasonNumber: current.seasonNumber ?? currentSeason.seasonNumber,
    ),
  );
  if (lookAhead && currentComplete && !incomplete) {
    final currentIndex = seasons.indexWhere(
      (season) => season.id == currentSeason.id,
    );
    for (final season in seasons.skip(currentIndex + 1)) {
      try {
        final snapshot = await _loadPlaybackChildren(
          repo,
          ContentKind.episode,
          season,
          firstAvailable: true,
        );
        final first = orderPlaybackEpisodes(snapshot.items).firstOrNull;
        if (first != null) {
          episodes.putIfAbsent(
            first.id,
            () => first.copyWith(
              seasonNumber: first.seasonNumber ?? season.seasonNumber,
            ),
          );
          break;
        }
        if (snapshot.hasMore) {
          incomplete = true;
          break;
        }
      } catch (_) {
        // A failed request does not establish that the season is empty.
        incomplete = true;
        break;
      }
    }
  }
  final result = orderPlaybackEpisodes(episodes.values);
  return (
    episodes: [
      for (final episode in result)
        episode.copyWith(
          categoryId: episode.categoryId ?? seriesCategory,
          backdrop:
              episode.poster?.isNotEmpty != true &&
                  episode.backdrop?.isNotEmpty != true
              ? seriesArtwork
              : episode.backdrop,
        ),
    ],
    incomplete: incomplete || !currentComplete,
  );
}
