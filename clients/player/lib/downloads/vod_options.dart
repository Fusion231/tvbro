import '../data/movie_versions.dart';
import '../sources/source.dart';
import 'vod_transfer.dart';

class VodOption {
  const VodOption({
    required this.items,
    this.quality,
    this.bytes,
    this.knownCount = 0,
  });

  final List<MediaItem> items;
  final String? quality;
  final int? bytes;
  final int knownCount;

  factory VodOption.estimate(
    List<MediaItem> items,
    Map<MediaItem, VodFileInfo> files,
  ) {
    var total = 0;
    var known = 0;
    final qualities = <String?>{};
    for (final item in items) {
      final file = files[item];
      final metadata = vodMetadata(item);
      final bytes = file?.bytes ?? metadata.bytes;
      if (bytes != null && bytes > 0 && bytes <= 0x7fffffffffffffff - total) {
        total += bytes;
        known++;
      }
      final dimensions = file?.width != null && file?.height != null
          ? file!
          : metadata;
      final width = dimensions.width;
      final height = dimensions.height;
      qualities.add(
        width != null && height != null
            ? '$width × $height'
            : movieQualityLabel(item),
      );
    }
    return VodOption(
      items: items,
      quality: qualities.contains(null) ? null : qualities.join(' / '),
      bytes: known > 0 ? total : null,
      knownCount: known,
    );
  }
}

VodFileInfo vodMetadata(MediaItem item) {
  int? positive(Object? raw) {
    final value = int.tryParse('$raw');
    return value != null && value > 0 ? value : null;
  }

  final details = item.extra['details'];
  final info = details is Map ? details['info'] : item.extra['info'];
  final fields = info is Map ? info : item.extra;
  final video = fields['video'];
  return (
    bytes: positive(
      fields['file_size'] ?? fields['filesize'] ?? item.extra['file_size'],
    ),
    width: video is Map ? positive(video['width']) : null,
    height: video is Map ? positive(video['height']) : null,
  );
}

String? _episodeQuality(MediaItem item) {
  final info = vodMetadata(item);
  if (info.width != null && info.height != null) {
    return '${info.width}×${info.height}';
  }
  return movieQualityLabel(item);
}

bool alternateEpisode(MediaItem a, MediaItem b) {
  if (a.episodeNumber == null ||
      a.episodeNumber != b.episodeNumber ||
      a.parentId != b.parentId ||
      a.seasonNumber != b.seasonNumber ||
      _episodeQuality(a) == _episodeQuality(b)) {
    return false;
  }
  MediaItem edition(MediaItem item) => item.copyWith(
    kind: ContentKind.movie,
    extra: {...item.extra, 'resolution': _episodeQuality(item)},
  );
  return sameMovieVersionGroup(edition(a), edition(b));
}

/// Keep every episode in order. Only replace an episode when a matching
/// edition exists for that number, never invent a rendition or drop a special.
List<List<MediaItem>> seasonVersions(
  List<MediaItem> items, {
  Set<MediaItem>? remaining,
}) {
  final groups = <List<MediaItem>>[];
  final byNumber = <int, List<MediaItem>>{};
  for (final item in items) {
    final number = item.episodeNumber;
    final group = byNumber[number];
    if (group != null &&
        group.every((other) => alternateEpisode(other, item))) {
      group.add(item);
    } else {
      final next = [item];
      if (number != null) byNumber[number] = next;
      groups.add(next);
    }
  }
  if (remaining != null) {
    groups.removeWhere((group) => !group.every(remaining.contains));
  }
  if (groups.isEmpty) return [];
  final labels = {
    for (final group in groups)
      if (group.length > 1) ...group.map(_episodeQuality),
  };
  if (labels.isEmpty) return [groups.map((g) => g.single).toList()];
  return [
    for (final label in labels)
      [
        for (final group in groups)
          group.firstWhere(
            (e) => _episodeQuality(e) == label,
            orElse: () => group.first,
          ),
      ],
  ];
}
