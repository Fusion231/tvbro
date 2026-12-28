import '../data/library_repository.dart';
import '../data/load_token.dart';
import '../sources/demo_source.dart';
import '../sources/source.dart';
import '../sources/xtream_source.dart';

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

void _checkPlaybackCancellation(LoadToken? token) {
  if (token?.isCancelled == true) throw const LoadCancelledException();
}

Future<MediaLibrarySnapshot> _loadPlaybackChildren(
  LibraryRepository repo,
  ContentKind kind,
  MediaItem parent, {
  bool firstAvailable = false,
  LoadToken? token,
}) async {
  Future<MediaLibrarySnapshot> request(
    Future<MediaLibrarySnapshot> Function() start,
  ) {
    _checkPlaybackCancellation(token);
    final previous = repo.loadToken;
    repo.loadToken = token;
    try {
      return start();
    } finally {
      // The repository captures the token synchronously at each entry point.
      repo.loadToken = previous?.isCancelled == true ? null : previous;
    }
  }

  var snapshot = await request(
    () => repo.loadMedia(kind, parent: parent, enrichChildren: false),
  );
  while (snapshot.hasMore && (!firstAvailable || snapshot.items.isEmpty)) {
    final loadedPages = snapshot.loadedPages;
    snapshot = await request(
      () => repo.loadMoreMedia(kind, parent: parent, enrichChildren: false),
    );
    if (snapshot.loadedPages <= loadedPages) break;
  }
  _checkPlaybackCancellation(token);
  return snapshot;
}

/// Load the playing series through the same provider-neutral cache as its
/// details screen. Stream URLs are deliberately resolved only after selection.
/// Keep provider/cached artwork, but never wait for external metadata lookups
/// for every season and episode before starting the selected stream.
Future<List<MediaItem>> loadPlaybackEpisodes(
  LibraryRepository repo,
  MediaItem current, {
  LoadToken? token,
  void Function(String)? onSeriesTitle,
}) async => (await _loadPlaybackEpisodes(
  repo,
  current,
  lookAhead: false,
  onSeriesTitle: onSeriesTitle,
  token: token,
)).episodes;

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
  void Function(String)? onSeriesTitle,
  LoadToken? token,
}) async {
  _checkPlaybackCancellation(token);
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
  _checkPlaybackCancellation(token);
  if (parents.isEmpty) {
    final cached = await repo.db.readMediaItems(
      repo.source.id,
      ContentKind.episode,
      parentId: parentId,
    );
    _checkPlaybackCancellation(token);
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
    _checkPlaybackCancellation(token);
    if (series.isNotEmpty) {
      seriesCategory = series.first.categoryId;
      onSeriesTitle?.call(series.first.title);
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
            token: token,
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
          _checkPlaybackCancellation(token);
          // A failed season refresh must not prevent playing the chosen episode.
          incomplete = true;
        }
      }
    }
  }
  Future<({List<MediaItem> items, bool complete, bool failed})> loadEpisodes(
    MediaItem season,
  ) async {
    try {
      final snapshot = await _loadPlaybackChildren(
        repo,
        ContentKind.episode,
        season,
        token: token,
      );
      return (items: snapshot.items, complete: !snapshot.hasMore, failed: false);
    } catch (_) {
      _checkPlaybackCancellation(token);
      // Keep cached siblings when the provider cannot return a season.
      final cached = await repo.db.readMediaItems(
        repo.source.id,
        ContentKind.episode,
        parentId: season.id,
      );
      return (items: cached, complete: false, failed: true);
    }
  }

  // Xtream episode pages use the season's existing payload. Demo is local too.
  final source = repo.source;
  final batchSize = source is XtreamSource || source is DemoSource ? 2 : 1;
  final playbackSeasons = lookAhead ? [currentSeason] : seasons;
  for (var index = 0; index < playbackSeasons.length; index += batchSize) {
    _checkPlaybackCancellation(token);
    final batch = playbackSeasons.skip(index).take(batchSize);
    final loaded = await Future.wait(batch.map(loadEpisodes));
    for (var offset = 0; offset < loaded.length; offset++) {
      final season = playbackSeasons[index + offset];
      final result = loaded[offset];
      if (season.id == currentSeason.id) currentComplete = result.complete;
      if (result.failed) incomplete = true;
      for (final episode in result.items) {
        episodes[episode.id] = episode.copyWith(
          seasonNumber: episode.seasonNumber ?? season.seasonNumber,
        );
      }
    }
  }
  _checkPlaybackCancellation(token);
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
          token: token,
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
        _checkPlaybackCancellation(token);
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
