import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../data/app_database.dart';
import '../data/device_class.dart';
import '../data/library_repository.dart';
import '../data/recently_watched_store.dart';
import '../l10n/app_localizations.dart';
import '../player/episode_navigation.dart';
import '../sources/source.dart';
import '../theme.dart';
import '../widgets/app_appearance.dart';
import '../widgets/focusable_card.dart';
import '../widgets/image_utils.dart';
import 'library_home_view.dart' show homeTileGap;

typedef _RecentItem = ({
  Object item,
  String? seriesId,
  MediaItem? series,
  PlaybackPosition? position,
});

class RecentlyWatchedView extends StatefulWidget {
  final LibraryRepository repo;
  final RecentlyWatchedStore store;
  final bool Function(Channel) channelAllowed;
  final bool Function(MediaItem) mediaAllowed;
  final ValueChanged<Channel> onPlayChannel;
  final ValueChanged<MediaItem> onPlayMedia;
  final ValueChanged<MediaItem> onContinueSeries;

  const RecentlyWatchedView({
    super.key,
    required this.repo,
    required this.store,
    required this.channelAllowed,
    required this.mediaAllowed,
    required this.onPlayChannel,
    required this.onPlayMedia,
    required this.onContinueSeries,
  });

  @override
  State<RecentlyWatchedView> createState() => _RecentlyWatchedViewState();
}

class _RecentlyWatchedViewState extends State<RecentlyWatchedView> {
  late Future<List<_RecentItem>> _items;
  final _continuations = <String, Future<MediaItem?>>{};

  @override
  void initState() {
    super.initState();
    _items = _load();
    widget.store.addListener(_reload);
  }

  @override
  void didUpdateWidget(covariant RecentlyWatchedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store || oldWidget.repo != widget.repo) {
      oldWidget.store.removeListener(_reload);
      widget.store.addListener(_reload);
      _continuations.clear();
      _items = _load();
    }
  }

  void _reload() {
    setState(() {
      _continuations.clear();
      _items = _load();
    });
  }

  Future<List<_RecentItem>> _load() async {
    final repo = widget.repo;
    final entries = await widget.store.read(repo.source.id);
    // Existing VOD resume points populate the rail on the first upgraded run.
    final positions = await repo.db.readRecentPositions(repo.source.id);
    final combined = [...entries];
    for (final position in positions) {
      if (!combined.any(
        (e) => e.kind == position.kind && e.itemId == position.itemId,
      )) {
        combined.add((
          kind: position.kind,
          itemId: position.itemId,
          watchedAt: position.updatedAt,
        ));
      }
    }
    combined.sort((a, b) => b.watchedAt.compareTo(a.watchedAt));
    final ids = <ContentKind, List<String>>{};
    for (final entry in combined) {
      (ids[entry.kind] ??= []).add(entry.itemId);
    }
    final byId = <(ContentKind, String), Object>{};
    for (final MapEntry(key: kind, value: keys) in ids.entries) {
      if (kind == ContentKind.live) {
        for (final channel in await repo.db.readChannelsByIds(
          repo.source.id,
          keys,
        )) {
          byId[(kind, channel.id)] = channel;
        }
      } else {
        for (final item in await repo.db.readMediaItemsByIds(
          repo.source.id,
          kind,
          keys,
        )) {
          byId[(kind, item.id)] = item;
        }
      }
    }
    final items = [
      for (final entry in combined) ?byId[(entry.kind, entry.itemId)],
    ];
    final episodeParents = {
      for (final item in items.whereType<MediaItem>())
        if (item.kind == ContentKind.episode && item.parentId != null)
          item.id: item.parentId!,
    };
    final seasons = await repo.db.readMediaItemsByIds(
      repo.source.id,
      ContentKind.season,
      episodeParents.values.toSet().toList(),
    );
    final seasonSeries = {
      for (final season in seasons) season.id: season.parentId,
    };
    final seriesIds = episodeParents.map(
      (episodeId, parentId) =>
          MapEntry(episodeId, seasonSeries[parentId] ?? parentId),
    );
    final seriesItems = await repo.db.readMediaItemsByIds(
      repo.source.id,
      ContentKind.series,
      seriesIds.values.toSet().toList(),
    );
    final seriesById = {for (final series in seriesItems) series.id: series};
    final episodePositions = episodeParents.isEmpty
        ? const <String, PlaybackPosition>{}
        : await repo.db.readEpisodePlaybackPositions(
            repo.source.id,
            episodeParents.keys.toList(),
          );
    final resume = {
      for (final p in positions)
        if (p.progress > 0 && !p.isFinished) (p.kind, p.itemId): p,
    };
    return [
      for (final item in items)
        if (item is MediaItem)
          (
            item: item,
            seriesId: item.kind == ContentKind.episode
                ? seriesIds[item.id]
                : null,
            series: item.kind == ContentKind.episode
                ? seriesById[seriesIds[item.id]]
                : null,
            position: resume[(item.kind, item.id)] ??
                (item.kind == ContentKind.episode ? episodePositions[item.id] : null),
          )
        else
          (item: item, seriesId: null, series: null, position: null),
    ];
  }

  @override
  void dispose() {
    widget.store.removeListener(_reload);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        tr('Recently watched'),
        style: TextStyle(
          color: AppColors.textHi,
          fontSize: isTelevision
              ? (MediaQuery.sizeOf(context).width * .0196).clamp(16, 38)
              : 20,
          height: isTelevision ? 1.2 : null,
          fontWeight: FontWeight.w700,
        ),
      ),
      SizedBox(
        height: isTelevision
            ? (MediaQuery.sizeOf(context).width * .0146 - 6).clamp(4, 22)
            : 12,
      ),
      FutureBuilder<List<_RecentItem>>(
        future: _items,
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: snapshot.hasError
                  ? Text(tr('Could not load recently watched.'))
                  : const LinearProgressIndicator(),
            );
          }
          final seenSeries = <String>{};
          final items = <_RecentItem>[];
          for (final entry in snapshot.data!) {
            final allowed = switch (entry.item) {
              Channel channel => widget.channelAllowed(channel),
              MediaItem media => widget.mediaAllowed(media),
              _ => false,
            };
            if (!allowed) continue;
            if (entry.series case final series?
                when !widget.mediaAllowed(series)) {
              continue;
            }
            if (entry.seriesId case final id? when !seenSeries.add(id)) {
              continue;
            }
            items.add(entry);
            if (items.length == RecentlyWatchedStore.limit) break;
          }
          if (items.isEmpty) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Text(
                tr(
                  'Your recently watched TV, movies and series will appear here.',
                ),
                style: const TextStyle(color: AppColors.textLo),
              ),
            );
          }
          final scale = MediaQuery.textScalerOf(context);
          if (isTelevision) {
            return LayoutBuilder(
              builder: (context, constraints) {
                final gap = homeTileGap(MediaQuery.sizeOf(context).width);
                final width = (constraints.maxWidth - 4 * gap) / 5;
                final height = (width - 2 * kFocusableCardBorderWidth) * 9 / 16;
                final title = (width * .083).clamp(12.0, 28.0);
                final detail = (width * .068).clamp(10.0, 23.0);
                return SizedBox(
                  height:
                      height +
                      2 *
                          (kFocusableCardVerticalPadding +
                              kFocusableCardBorderWidth) +
                      scale.scale(title) * 1.3 +
                      scale.scale(detail) * 1.4 +
                      gap +
                      3,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    scrollCacheExtent: ScrollCacheExtent.pixels(width * 2),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => SizedBox(width: gap),
                    itemBuilder: (context, index) => SizedBox(
                      width: width,
                      child: _card(
                        context,
                        items[index],
                        scale,
                        height,
                        titleSize: title,
                        detailSize: detail,
                        gap: gap,
                      ),
                    ),
                  ),
                );
              },
            );
          }
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: SizedBox(
                      width: 156,
                      child: _card(context, item, scale, 90),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ],
  );

  Widget _card(BuildContext context, _RecentItem entry, TextScaler scale, double artworkHeight, {
    double titleSize = 13, double detailSize = 11, double gap = 12,
  }) {
    if (entry.item case final MediaItem episode
        when entry.position?.isFinished == true) {
      return FutureBuilder<MediaItem?>(
        future: _continuations.putIfAbsent(episode.id, () async {
          try {
            final window = await loadPlaybackEpisodeWindow(
              widget.repo,
              episode,
            );
            return adjacentPlaybackEpisode(window.episodes, episode.id, 1);
          } catch (_) {
            return null;
          }
        }),
        builder: (context, snapshot) {
          final next = snapshot.data;
          return _mediaCard(
            context,
            entry,
            scale,
            artworkHeight,
            titleSize: titleSize, detailSize: detailSize, gap: gap,
            loadingContinuation:
                snapshot.connectionState != ConnectionState.done,
            continuation: next != null && widget.mediaAllowed(next)
                ? next
                : null,
          );
        },
      );
    }
    return _mediaCard(context, entry, scale, artworkHeight,
        titleSize: titleSize, detailSize: detailSize, gap: gap);
  }

  Widget _mediaCard(
    BuildContext context,
    _RecentItem entry,
    TextScaler scale,
    double artworkHeight, {
    MediaItem? continuation,
    bool loadingContinuation = false,
    double titleSize = 13,
    double detailSize = 11,
    double gap = 12,
  }) {
    final item = entry.item;
    final channel = item is Channel ? item : null;
    final media = item is MediaItem ? item : null;
    final title = channel?.name ?? entry.series?.title ?? media!.title;
    final artwork = isTelevision
        ? channel?.logo ??
              media?.backdrop ??
              entry.series?.backdrop ??
              media?.poster ??
              entry.series?.poster
        : channel?.logo ?? entry.series?.poster ?? media?.poster;
    final label = channel != null
        ? tr('TV')
        : media!.kind == ContentKind.movie
        ? tr('Movies')
        : tr('Series');
    final fallbackSubtitle = loadingContinuation
        ? tr('Loading')
        : continuation != null
        ? tr('Continue watching {episode}', {
            'episode': _episodeLabel(continuation),
          })
        : entry.series == null
        ? label
        : entry.position != null && !entry.position!.isFinished
        ? tr('Resume {episode}', {'episode': _episodeLabel(media!)})
        : media!.title;
    final icon = channel != null
        ? Icons.live_tv_rounded
        : media!.kind == ContentKind.movie
        ? Icons.movie_outlined
        : Icons.video_library_outlined;
    final fallback = ColoredBox(
      color: AppAppearance.raised,
      child: Center(child: Icon(icon, size: 32, color: AppColors.textLo)),
    );
    final resume = isTelevision && entry.position?.isFinished == false ? entry.position : null;
    final remaining = resume == null ? null : resume.duration - resume.position;
    final details = [
      if (isTelevision && channel != null) tr('Live'),
      if (isTelevision &&
          media?.seasonNumber != null &&
          media?.episodeNumber != null)
        tr('S{season}E{episode}', {
          'season': media!.seasonNumber.toString().padLeft(2, '0'),
          'episode': media.episodeNumber.toString().padLeft(2, '0'),
        }),
      if (remaining != null)
        remaining.inMinutes < 1
            ? tr('Less than a min left')
            : tr('{minutes} min left', {'minutes': remaining.inMinutes}),
    ];
    final subtitle = details.isNotEmpty && !loadingContinuation && continuation == null
        ? details.join(' · ')
        : fallbackSubtitle;
    final image = artwork == null || artwork.isEmpty
        ? fallback
        : CachedNetworkImage(
            imageUrl: artwork,
            fit: channel != null ? BoxFit.contain : BoxFit.cover,
            memCacheWidth: imageCacheSize(
              context,
              isTelevision ? artworkHeight * 16 / 9 : 140,
            ),
            placeholder: (_, _) => fallback,
            errorWidget: (_, _, _) => fallback,
          );
    return FocusableCard(
      key: ValueKey(
        'recent-${channel != null ? 'live' : media!.kind.name}-${channel?.id ?? media!.id}',
      ),
      centerOnFocus: false,
      enabled: !loadingContinuation,
      semanticsLabel: entry.series == null && continuation == null && details.isEmpty
          ? '$label: $title'
          : '$label: $title, $subtitle',
      onTap: () {
        if (channel != null) {
          widget.onPlayChannel(channel);
        } else if (continuation != null && widget.mediaAllowed(continuation)) {
          widget.onContinueSeries(continuation);
        } else {
          widget.onPlayMedia(media!);
        }
      },
      child: Padding(
        padding: isTelevision ? EdgeInsets.zero : const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                height: artworkHeight,
                width: double.infinity,
                child: resume == null
                    ? image
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          image,
                          Positioned(
                            left: gap / 2,
                            right: gap / 2,
                            bottom: gap / 2,
                            child: LinearProgressIndicator(
                              value: resume.progress,
                              color: const Color(0xFFFF475C),
                              backgroundColor: Colors.white38,
                              minHeight: (gap * .22).clamp(3, 6),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
            SizedBox(height: isTelevision ? gap * .5 : 8),
            SizedBox(
              height: isTelevision ? null : scale.scale(13) * 2.6,
              width: double.infinity,
              child: Text(
                title,
                maxLines: isTelevision ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: titleSize,
                  fontWeight: isTelevision ? FontWeight.w600 : null,
                  height: 1.3,
                  color: AppColors.textHi,
                ),
              ),
            ),
            SizedBox(height: isTelevision ? 2 : 4),
            Row(
              children: [
                if (isTelevision && channel != null) ...[
                  Icon(
                    Icons.circle,
                    size: detailSize * .55,
                    color: const Color(0xFFFF475C),
                  ),
                  SizedBox(width: detailSize * .4),
                ],
                Flexible(
                  child: Text(
                    subtitle,
                    maxLines: continuation == null ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: detailSize,
                      height: isTelevision ? 1.4 : null,
                      color: AppColors.textLo,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _episodeLabel(MediaItem episode) =>
      episode.seasonNumber != null && episode.episodeNumber != null
      ? tr('S{season}E{episode}', {
          'season': episode.seasonNumber!,
          'episode': episode.episodeNumber!,
        })
      : episode.title;
}
