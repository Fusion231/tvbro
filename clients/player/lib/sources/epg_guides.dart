/// Merging the several XMLTV guides one source may carry into the single
/// programme stream `AppDatabase.replaceEpgStream` ingests.
///
/// A source has one guide by default — the provider's own. A user can add more
/// (a third-party XMLTV URL that covers what the provider's guide leaves blank),
/// and this is where they become one guide again.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import '../data/diagnostics_log.dart';
import '../data/epg_download_cache.dart';
import '../data/import_progress.dart';
import '../data/load_token.dart';
import '../data/net.dart';
import '../data/programme_spool.dart';
import 'source.dart';
import 'epg_mapping.dart';
import 'epg_matching.dart';
import 'xmltv.dart';

/// The most guides one source may carry, primary included.
///
/// Every guide needs a full parse and may need a full transfer on each refresh, against
/// a workload where one guide already measures in the hundreds of MB and ~10^6
/// programmes. The cap is a guard against a
/// configuration that quietly turns a ~6-hourly background refresh into
/// something a TV box can't finish, not a statement about what's useful — in
/// practice the provider's guide plus one or two top-ups is the whole use case.
const int kMaxEpgGuides = 4;

/// One guide feeding a source's EPG.
class EpgGuideFeed {
  EpgGuideFeed({required this.open, this.url, this.requiredForMapping = false});

  /// A failed explicitly chosen guide must retain the previous complete EPG;
  /// silently skipping it would erase precisely the schedule the user chose.
  final bool requiredForMapping;

  /// Opens the guide's programme stream. Called at most once, and only when the
  /// merge actually reaches this feed — a lazy factory rather than a live
  /// `Stream` so a secondary guide's download never starts until the guides
  /// before it are done, keeping one HTTP body in flight at a time.
  final Stream<List<Programme>> Function() open;

  /// Where the guide came from, for diagnostics only. Logged through
  /// [redactUrl] — an EPG URL routinely carries the provider's credentials in
  /// its query string, and the diagnostics log is user-exportable.
  final String? url;
}

/// An [EpgGuideFeed] over an XMLTV URL.
///
/// [download] or [cachedDownload] is the owning source's own fetch — each source has one
/// carrying its timeouts, credentials, `User-Agent` and byte-budget metrics, so
/// injecting it keeps this helper usable by M3U, Xtream and Stalker alike
/// without opening a second [HttpClient] or duplicating any of that setup.
/// A conditional download's receipt is committed only after the entire parser
/// stream completes, so malformed responses never displace a good cached body.
///
/// The guide goes **to disk, not to memory**: [download] streams the body into
/// a temporary file and the parser worker reads it back from there, inflating
/// gzip as it goes. Holding the whole compressed and then the whole
/// decompressed body is what used to cap guides at 128 MB — an "all countries"
/// guide (~192 MB compressed, ~1.7 GB decompressed) was ~1.9 GB of heap on a
/// 2 GiB TV box. Now its size costs disk while it is parsed and parse time,
/// and the file is deleted however the feed ends (done, failed or cancelled).
EpgGuideFeed xmltvGuideFeed({
  required String url,
  Future<void> Function(Uri uri, File destination)? download,
  Future<EpgDownloadReceipt> Function(Uri uri, File destination)?
  cachedDownload,
  required Map<String, List<String>> tvgIdToChannelIds,
  required Map<String, List<String>> nameToChannelIds,
  Map<String, List<String>> variants = const {},
  LoadToken? token,
  Directory? tempDirectory,
  String? guideId,
  String guideLabel = 'XMLTV guide',
  EpgMappingSession? mapping,
}) => EpgGuideFeed(
  url: url,
  requiredForMapping:
      guideId != null && (mapping?.requiresGuide(guideId) ?? false),
  open: () async* {
    final dir = await (tempDirectory ?? Directory.systemTemp).createTemp(
      'iptvs_guide_',
    );
    try {
      final file = File('${dir.path}/guide');
      EpgDownloadReceipt? receipt;
      try {
        if (cachedDownload != null) {
          receipt = await cachedDownload(Uri.parse(url), file);
        } else {
          await download!(Uri.parse(url), file);
        }
      } on HttpWorkloadException catch (error) {
        // What the user needs is the way out, not the number. Most publishers
        // of a combined guide also publish per-country files two orders of
        // magnitude smaller, and one of those is what a player wants.
        throw HttpWorkloadException(
          '${error.message}. Use a per-country or per-provider guide instead.',
          isSizeLimit: error.isSizeLimit,
        );
      }
      reportImportProgress(ImportProgressStage.processing);
      final aliasCoverage = <String, SplayTreeMap<int, int>>{};
      ProgrammeSpool? fallback;
      final primary = parseXmltvFileBatched(
        file,
        mapping == null || guideId == null
            ? tvgIdToChannelIds
            : mapping.indexFor(tvgIdToChannelIds, guideId),
        nameToChannelIds: mapping == null || guideId == null
            ? nameToChannelIds
            : mapping.indexFor(nameToChannelIds, guideId, names: true),
        token: token,
        onChannels: (channels) {
          if (guideId != null) {
            mapping?.addCatalogue(guideId, guideLabel, channels);
          }
        },
        aliases: variants.isEmpty
            ? null
            : (
                resolve: (channels) {
                  final index = providerAliasIndex(
                    variants,
                    tvgIdToChannelIds,
                    channels,
                  );
                  final aliases = mapping != null && guideId != null
                      ? mapping.indexFor(index, guideId, names: true)
                      : index;
                  for (final ids in aliases.values) {
                    for (final id in ids) {
                      aliasCoverage.putIfAbsent(id, SplayTreeMap.new);
                    }
                  }
                  return aliases;
                },
                receive: (spool) => fallback = spool,
              ),
      );
      if (variants.isEmpty) {
        yield* primary;
      } else {
        await for (final batch in primary) {
          for (final p in batch) {
            final ranges = aliasCoverage[p.channelId];
            if (ranges != null) _recordCoverage(ranges, p);
          }
          yield batch;
        }
      }
      // The worker saved aliases alongside the guide in this temporary directory.
      if (fallback != null) {
        await for (final batch in fallback!.read()) {
          if (token?.isCancelled ?? false) throw const LoadCancelledException();
          final extra = <Programme>[];
          for (final p in batch) {
            if (_recordCoverage(
              aliasCoverage[p.channelId]!,
              p,
              rejectOverlap: true,
            )) {
              extra.add(p);
            }
          }
          if (extra.isNotEmpty) yield extra;
        }
      }
      if (token?.isCancelled ?? false) throw const LoadCancelledException();
      try {
        await receipt?.commit();
      } on LoadCancelledException {
        rethrow;
      } catch (_) {
        DiagnosticsLog.instance.add(
          'http:epg',
          'body cache could not be saved',
        );
      }
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {
        // A temp file the OS will reap is not worth failing a guide over.
      }
    }
  },
);

// Coalesce contiguous airings so a typical schedule uses one range per channel.
bool _recordCoverage(
  SplayTreeMap<int, int> ranges,
  Programme programme, {
  bool rejectOverlap = false,
}) {
  var start = programme.start.microsecondsSinceEpoch;
  var stop = programme.stop.microsecondsSinceEpoch;
  if (rejectOverlap) {
    final previous = ranges.lastKeyBefore(stop);
    if (previous != null && ranges[previous]! > start) return false;
  }
  final before = ranges.lastKeyBefore(start);
  if (before != null && ranges[before]! >= start) start = before;
  final previousStop = ranges[start];
  if (previousStop != null && previousStop > stop) stop = previousStop;
  var next = ranges.firstKeyAfter(start);
  while (next != null && next <= stop) {
    final end = ranges.remove(next)!;
    if (end > stop) stop = end;
    next = ranges.firstKeyAfter(next);
  }
  ranges[start] = stop;
  return true;
}

void _recordStop(Map<String, DateTime> stops, Programme p) {
  final previous = stops[p.channelId];
  if (previous == null || p.stop.isAfter(previous)) stops[p.channelId] = p.stop;
}

bool _overlaps(Map<String, DateTime> stops, Programme p) {
  final end = stops[p.channelId];
  return end != null && p.start.isBefore(end);
}

typedef _GuideCoverage = ({DateTime? lastStop, DateTime? nextStart, bool current});

/// Keeps the preferred guide. A later guide can fill a gap around the current
/// time or extend a schedule beyond its end. Only completed guides provide
/// coverage, since batches can arrive out of chronological order.
///
/// Failure policy turns on **whether the failing guide had already yielded**.
///
/// A guide that fails before yielding anything — refused, 404, unreadable gzip
/// — has written nothing, so it is logged and skipped and the merge goes on.
/// That is the case the whole feature turns on: the *provider's* guide being
/// the broken one is the usual reason a user adds a top-up, and a policy that
/// failed the refresh there would block exactly the configuration being asked
/// for.
///
/// A guide that fails **mid-feed** is not survivable and rethrows. Its batches
/// are already inside the caller's transaction and cannot be taken back, so
/// completing normally would commit a *truncated* guide as a whole one:
/// `replaceEpgStream` would drop the previous guide and advance
/// `epg_synced_at`, so a network drop 80% through a large guide would cost the
/// user the complete one they had, with no retry for the whole refresh
/// interval. Throwing rolls the transaction back and keeps the last good guide.
///
/// If every guide fails without yielding, the last error is rethrown for the
/// same reason: a normally-completed empty stream reads as a successful *empty*
/// guide, which would clear the cache over a transient blip.
///
/// [LoadCancelledException] always propagates — cancellation is not a guide
/// failure, and swallowing it would commit a half-fed guide as if it were
/// complete.
Stream<List<Programme>> mergeEpgGuides(
  List<EpgGuideFeed> guides, {
  LoadToken? token,
  Duration timeOffset = Duration.zero,
}) async* {
  final now = DateTime.now().subtract(timeOffset);
  List<Programme> shifted(List<Programme> batch) => timeOffset == Duration.zero
      ? batch
      : [for (final p in batch) Programme(
          channelId: p.channelId, start: p.start.add(timeOffset),
          stop: p.stop.add(timeOffset), title: p.title, description: p.description,
        )];
  final coverage = <String, _GuideCoverage>{};
  final stops = <String, DateTime>{};
  var failures = 0;
  Object? lastError;
  StackTrace? lastStack;
  for (var i = 0; i < guides.length; i++) {
    final guide = guides[i];
    final where = guide.url == null
        ? 'guide ${i + 1}'
        : 'guide ${i + 1} (${redactUrl(guide.url!)})';
    final fromThisGuide = <String, _GuideCoverage>{};
    final stopsFromThisGuide = <String, DateTime>{};
    void remember(Programme programme) {
      _recordStop(stopsFromThisGuide, programme);
      final id = programme.channelId;
      final previous = fromThisGuide[id] ?? coverage[id];
      if (previous?.current == true) return;
      final last = previous?.lastStop;
      final next = previous?.nextStart;
      if (!programme.stop.isAfter(now)) {
        if (last == null || programme.stop.isAfter(last)) {
          fromThisGuide[id] = (lastStop: programme.stop, nextStart: next, current: false);
        }
      } else if (programme.start.isAfter(now)) {
        if (next == null || programme.start.isBefore(next)) {
          fromThisGuide[id] = (lastStop: last, nextStart: programme.start, current: false);
        }
      } else {
        fromThisGuide[id] = (lastStop: last, nextStart: next, current: true);
      }
    }
    var kept = 0;
    var dropped = 0;
    var yielded = false;
    try {
      await for (final batch in guide.open()) {
        if (token?.isCancelled ?? false) throw const LoadCancelledException();
        // The first guide has no earlier programmes to check for overlap.
        if (i == 0) {
          if (guides.length > 1) {
            for (final p in batch) {
              remember(p);
            }
          }
          kept += batch.length;
          yielded = true;
          yield shifted(batch);
          continue;
        }
        final out = <Programme>[];
        for (final p in batch) {
          final previous = coverage[p.channelId];
          if (_overlaps(stops, p) && previous != null &&
              (previous.current ||
                  !p.stop.isAfter(now) ||
                  previous.lastStop?.isAfter(p.start) == true ||
                  previous.nextStart?.isBefore(p.stop) == true)) {
            dropped++;
            continue;
          }
          remember(p);
          out.add(p);
        }
        kept += out.length;
        // A batch filtered down to nothing is not yielded: every batch costs
        // the consumer a round trip through `replaceEpgStream`'s insert loop
        // and, upstream, one ack to the parser isolate.
        if (out.isNotEmpty) {
          yielded = true;
          yield shifted(out);
        }
      }
    } on LoadCancelledException {
      rethrow;
    } catch (error, stack) {
      // Already partly written — see the failure policy above. Nothing can undo
      // the batches this guide has fed into the caller's transaction, so the
      // only correct move is to fail the whole refresh and let it roll back.
      if (yielded || guide.requiredForMapping) {
        Error.throwWithStackTrace(error, stack);
      }
      failures++;
      lastError = error;
      lastStack = stack;
      DiagnosticsLog.instance.add(
        'epg',
        '$where failed, continuing without it: ${redactText('$error')}',
      );
      continue;
    }
    coverage.addAll(fromThisGuide);
    for (final entry in stopsFromThisGuide.entries) {
      final previous = stops[entry.key];
      if (previous == null || entry.value.isAfter(previous)) {
        stops[entry.key] = entry.value;
      }
    }
    if (i > 0 || guides.length > 1) {
      DiagnosticsLog.instance.add(
        'epg',
        '$where contributed $kept programmes across '
            '${stopsFromThisGuide.length} channels'
            '${dropped > 0 ? ' ($dropped skipped, already covered)' : ''}',
      );
    }
  }
  if (guides.isNotEmpty && failures == guides.length) {
    // Nothing was yielded, so rethrowing here is what keeps the cached guide:
    // completing normally would look like a source that simply has no EPG.
    Error.throwWithStackTrace(lastError!, lastStack!);
  }
}
