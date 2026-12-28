import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:path/path.dart' as p;

import '../data/app_database.dart';
import '../data/dvr_runtime.dart';
import '../data/library_repository.dart';
import '../data/parental_controls.dart';
import '../data/provider_request_gate.dart';
import '../data/provider_stream_gate.dart';
import '../data/source_identity_migration.dart';
import '../data/source_store.dart';
import '../data/supporter_access.dart';
import '../dvr/dvr_service.dart' show platformAvailableDiskBytes;
import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import 'vod_options.dart';
import 'vod_platform.dart';
import 'vod_playback.dart';
import 'vod_transfer.dart';

enum VodStatus { queued, downloading, waitingForWifi, paused, ready, failed }

String _key(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

class VodDownload {
  VodDownload({
    required this.id,
    required this.sourceId,
    required this.item,
    this.sourceIdentity,
    this.seriesTitle,
    this.status = VodStatus.queued,
    this.bytes = 0,
    this.total,
    this.error,
  });

  final String id;
  final String sourceId;
  final String? sourceIdentity;
  final MediaItem item;
  final String? seriesTitle;
  VodStatus status;
  int bytes;
  int? total;
  String? error;
  String? _file;

  String get title => [
    ?seriesTitle,
    if (item.seasonNumber != null && item.episodeNumber != null)
      tr('S{season}E{episode}', {
        'season': item.seasonNumber!,
        'episode': item.episodeNumber!,
      })
    else if (item.episodeNumber case final number?)
      '${tr('EPISODE')} $number'
    else if (item.seasonNumber case final number?)
      tr('Season {number}', {'number': number}),
    item.title,
  ].join(' · ');

  String get statusLabel => switch (status) {
    VodStatus.queued => tr('Queued'),
    VodStatus.downloading => tr('Downloading'),
    VodStatus.waitingForWifi => tr('Waiting for Wi-Fi'),
    VodStatus.paused => tr('Paused'),
    VodStatus.ready => tr('Ready to play'),
    VodStatus.failed => tr('Download failed'),
  };

  double? get progress =>
      total != null && total! > 0 ? (bytes / total!).clamp(0.0, 1.0) : null;
  int? get percent => total != null && total! > 0
      ? (bytes * 100 ~/ total!).clamp(0, 100)
      : null;
  String get amount => progress == null || status == VodStatus.ready
      ? formatVodBytes(bytes)
      : '${formatVodBytes(bytes)} / ${formatVodBytes(total!)}';

  static String _identity(String source, String? identity, MediaItem item) =>
      _key([source, identity, item.kind.name, item.parentId, item.id]);

  // Only persist catalog identifiers and display data. Resolve links afresh.
  Map<String, Object?> toJson() => {
    'source': sourceId,
    'identity': sourceIdentity,
    'kind': item.kind.name,
    'media': item.id,
    'parent': item.parentId,
    'title': item.title,
    'series': seriesTitle,
    'season': item.seasonNumber,
    'episode': item.episodeNumber,
    'status': status.name,
    'bytes': bytes,
    'total': total,
    'error': error,
    'file': _file,
  };

  factory VodDownload._read(Map<String, dynamic> data) {
    final source = data['source'] as String;
    final identity = data['identity'] as String?;
    final item = MediaItem(
      id: data['media'] as String,
      kind: ContentKind.values.byName(data['kind'] as String),
      title: data['title'] as String,
      parentId: data['parent'] as String?,
      seasonNumber: data['season'] as int?,
      episodeNumber: data['episode'] as int?,
    );
    return VodDownload(
      id: _identity(source, identity, item),
      sourceIdentity: identity,
      sourceId: source,
      item: item,
      seriesTitle: data['series'] as String?,
      bytes: data['bytes'] as int,
      total: data['total'] as int?,
      status: VodStatus.values.byName(data['status'] as String),
      error: data['error'] == 'Stop another stream and retry the download.'
          ? null
          : data['error'] as String?,
    ).._file = data['file'] as String?;
  }
}

class VodDownloads extends ChangeNotifier {
  VodDownloads({Stream<bool>? wifi, SupporterAccess? supporterAccess})
    : _wifiStream = wifi,
      supporterAccess = supporterAccess ?? SupporterAccess.instance;
  static final instance = VodDownloads();
  static bool get supported => Platform.isAndroid || Platform.isWindows;

  final Stream<bool>? _wifiStream;
  final SupporterAccess supporterAccess;
  late AppDatabase _db;
  late SourceStore _store;
  Directory? _directory;
  StreamSubscription<bool>? _subscription;
  bool _onWifi = false;
  bool _wifiOnly = false;
  final _files = <String, ({int expires, VodFileInfo info})>{};
  HttpClient? _inspection;
  int? _availableBytes;
  final _items = <String, VodDownload>{};
  final _completed = StreamController<VodDownload>.broadcast();
  final _playbackEnded = StreamController<VodDownload>.broadcast();
  VodDownload? _active;
  HttpClient? _client;
  Source? _resolving;
  Future<void>? _transfer;
  bool _protected = false;
  Future<void>? _operations;

  List<VodDownload> get items => _items.values.toList(growable: false);
  Stream<VodDownload> get completed => _completed.stream;
  Stream<VodDownload> get playbackEnded => _playbackEnded.stream;
  bool get wifiOnly => _wifiOnly;
  int? get availableBytes => _availableBytes;
  VodStatus get _pending =>
      _wifiOnly && !_onWifi ? VodStatus.waitingForWifi : VodStatus.queued;
  Directory _folder(VodDownload item) =>
      Directory(p.join(_directory!.path, item.id));

  Future<bool> _currentProfile() async =>
      _directory != null &&
      p.basename(_directory!.path) == _key(await recordingProfileId(_db));

  Future<bool> _canDownload() =>
      supporterAccess.allows(SupporterFeature.vodDownloads);

  Directory _profileDirectory(AppDatabase db, String? profileId) =>
      Directory(p.join(db.storageDirectory.path, 'vod', _key(profileId)));

  Future<void> removeProfile(AppDatabase db, String profileId) =>
      _serial(() async {
        final directory = _profileDirectory(db, profileId);
        if (_directory?.path == directory.path) await _detach();
        if (directory.existsSync()) await directory.delete(recursive: true);
      });

  // Serialize metadata and user actions, never hold the lock over a download.
  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _operations?.then((_) => action()) ?? Future<T>.sync(action);
    final tail = result.then<void>((_) {}, onError: (Object _) {});
    _operations = tail;
    unawaited(
      tail.then((_) {
        if (identical(_operations, tail)) _operations = null;
      }),
    );
    return result;
  }

  Future<void> initialize(AppDatabase db, SourceStore store) =>
      _serial(() async {
        _db = db;
        _store = store;
        final directory = _profileDirectory(db, await recordingProfileId(db));
        if (_directory?.path == directory.path) return;
        await _detach();
        await directory.create(recursive: true);
        final index = File(p.join(directory.path, 'downloads.json'));
        if (await index.exists()) {
          final data =
              jsonDecode(await index.readAsString()) as Map<String, dynamic>;
          _wifiOnly = data['wifiOnly'] as bool;
          if (data['files'] case final Map files) {
            final now = DateTime.now().millisecondsSinceEpoch;
            for (final entry in files.entries) {
              if (entry.value
                  case [int expiry, int? size, int? width, int? height]
                  when expiry > now) {
                _files[entry.key] = (
                  expires: expiry,
                  info: (bytes: size, width: width, height: height),
                );
              }
            }
          }
          for (final entry in data['items'] as List) {
            final job = VodDownload._read(entry as Map<String, dynamic>);
            if (job.status == VodStatus.ready) {
              if (!await _complete(
                Directory(p.join(directory.path, job.id)),
                job,
              )) {
                _missing(job);
              }
            } else if (job.status != VodStatus.paused &&
                job.status != VodStatus.failed) {
              job.status = _pending;
            }
            _items[job.id] = job;
          }
        }
        _directory = directory;
        onVodBackgroundTimeout = _backgroundExpired;
        onPauseVodDownload = (id) {
          final job = _active;
          if (job != null && job.id == id) {
            unawaited(pause(job).catchError((Object _) {}));
          }
        };
        _subscription = (_wifiStream ?? vodWifi).listen((connected) {
          if (_onWifi == connected) return;
          _onWifi = connected;
          if (_wifiOnly) {
            if (!connected) {
              cancelInspection();
              _cancelActive(VodStatus.waitingForWifi);
            }
            unawaited(_serial(_networkChanged));
          }
        });
        await refreshSpace();
        _advance();
      });

  Future<void> refreshSpace() async {
    final directory = _directory;
    if (directory == null) return;
    final space = await platformAvailableDiskBytes(directory);
    if (_directory != directory) return;
    _availableBytes = space;
    notifyListeners();
  }

  Future<void> _save() async {
    final file = File(p.join(_directory!.path, 'downloads.json'));
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      jsonEncode({
        'wifiOnly': _wifiOnly,
        'files': _files.map(
          (id, file) => MapEntry(id, [
            file.expires,
            file.info.bytes,
            file.info.width,
            file.info.height,
          ]),
        ),
        'items': items,
      }),
      flush: true,
    );
    await temp.rename(file.path);
  }

  VodDownload? forItem(LibraryRepository repo, MediaItem item) =>
      _items[VodDownload._identity(
        repo.source.id,
        sourceCacheIdentityForSource(repo.source),
        item,
      )];

  List<MediaItem> remaining(LibraryRepository repo, List<MediaItem> items) {
    final identity = sourceCacheIdentityForSource(repo.source);
    return items
        .where(
          (item) => !_items.containsKey(
            VodDownload._identity(repo.source.id, identity, item),
          ),
        )
        .toList();
  }

  void cancelInspection() {
    final client = _inspection;
    if (client == null) return;
    _inspection = null;
    client.close(force: true);
    ProviderStreamGate.instance.release(client);
  }

  Stream<List<VodOption>> options(
    LibraryRepository repo,
    List<List<MediaItem>> choices,
  ) async* {
    final directory = _directory;
    if (directory == null ||
        !identical(repo.db, _db) ||
        !await _canDownload() ||
        !await _currentProfile()) {
      throw StateError('Downloads unavailable');
    }
    final source = repo.source.id;
    final identity = sourceCacheIdentityForSource(repo.source);
    final files = <MediaItem, VodFileInfo>{};
    final pending = <String, MediaItem>{};
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final item in choices.expand((items) => items)) {
      final id = VodDownload._identity(source, identity, item);
      final cached = _files[id];
      if (cached != null && cached.expires > now) {
        files[item] = cached.info;
      } else {
        final info = vodMetadata(item);
        if (info.bytes == null || info.width == null || info.height == null) {
          pending[id] = item;
        }
      }
    }
    List<VodOption> snapshot() => [
      for (final items in choices) VodOption.estimate(items, files),
    ];
    yield snapshot();
    if (pending.isEmpty ||
        _pending != VodStatus.queued ||
        directory != _directory ||
        _active != null ||
        _inspection != null) {
      return;
    }
    final client = _inspection = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    final gate = ProviderStreamGate.instance;
    bool cancelled() =>
        _inspection != client ||
        _pending != VodStatus.queued ||
        _active != null;
    var changed = false;
    try {
      final config = (await _store.list())
          .where((e) => e.id == source)
          .firstOrNull;
      if (config == null ||
          sourceCacheIdentityForConfig(config) != identity ||
          directory != _directory ||
          cancelled()) {
        return;
      }
      for (final entry in pending.entries) {
        if (cancelled()) break;
        try {
          final stream = await repo.resolveMedia(entry.value);
          if (cancelled()) break;
          gate.reserve(stream, owner: client);
          final info = await probeVod(
            stream: stream,
            client: client,
            cancelled: cancelled,
          ).timeout(const Duration(seconds: 8));
          if (cancelled()) break;
          if (info.bytes == null && info.width == null) continue;
          files[entry.value] = info;
          if (_files.length >= 512) _files.remove(_files.keys.first);
          _files[entry.key] = (
            expires: now + const Duration(days: 1).inMilliseconds,
            info: info,
          );
          changed = true;
        } on ProviderStreamLimitReached {
          break;
        } on ProviderRequestBlocked {
          break;
        } on TimeoutException {
          break;
        } catch (_) {
          // A provider can allow a full download but refuse byte ranges.
          continue;
        } finally {
          gate.release(client);
        }
        yield snapshot();
      }
    } finally {
      if (_inspection == client) cancelInspection();
      if (changed) {
        await _serial(() async {
          if (_directory == directory) await _save();
        }).catchError((Object _) {});
      }
    }
  }

  Future<int> enqueue(
    LibraryRepository repo,
    List<MediaItem> items, {
    String? seriesTitle,
  }) => _serial(() async {
    if (!identical(repo.db, _db) ||
        !await _canDownload() ||
        !await _currentProfile()) {
      throw StateError('Downloads unavailable');
    }
    final source = repo.source.id;
    final identity = sourceCacheIdentityForSource(repo.source);
    final added = <String>[];
    for (final item in items) {
      if (item.kind != ContentKind.movie && item.kind != ContentKind.episode) {
        continue;
      }
      final id = VodDownload._identity(source, identity, item);
      if (_items.containsKey(id)) continue;
      _items[id] = VodDownload(
        id: id,
        sourceId: source,
        sourceIdentity: identity,
        item: item,
        seriesTitle: seriesTitle,
        status: _pending,
      );
      added.add(id);
    }
    if (added.isNotEmpty) {
      try {
        await _save();
      } catch (_) {
        for (final id in added) {
          _items.remove(id);
        }
        rethrow;
      }
      _advance();
      notifyListeners();
    }
    return added.length;
  });

  Future<void> setWifiOnly(bool value) => _serial(() async {
    if (!await _canDownload()) throw StateError('Downloads unavailable');
    final old = _wifiOnly;
    _wifiOnly = value;
    try {
      await _save();
    } catch (_) {
      _wifiOnly = old;
      rethrow;
    }
    await _networkChanged();
  });

  Future<void> _networkChanged() async {
    for (final job in _items.values) {
      if (job.status == VodStatus.queued ||
          job.status == VodStatus.waitingForWifi) {
        job.status = _pending;
      }
    }
    if (_pending == VodStatus.waitingForWifi) _cancelActive(_pending);
    if (_active != null && _client == null) {
      await _interrupt();
    }
    _advance();
    notifyListeners();
  }

  Future<void> pause(VodDownload job) => _serial(() async {
    if (!identical(_items[job.id], job) || job.status == VodStatus.ready) {
      return;
    }
    if (_active == job) await _interrupt();
    job.status = VodStatus.paused;
    try {
      await _save();
    } finally {
      _advance();
      notifyListeners();
    }
  });

  Future<void> resume(VodDownload job) => _serial(() async {
    if (!identical(_items[job.id], job) ||
        (job.status != VodStatus.paused && job.status != VodStatus.failed)) {
      return;
    }
    if (!await _canDownload()) throw StateError('Downloads unavailable');
    final old = job.status;
    final oldError = job.error;
    job.status = _pending;
    job.error = null;
    try {
      await _save();
    } catch (_) {
      job.status = old;
      job.error = oldError;
      rethrow;
    }
    _advance();
    notifyListeners();
  });

  Future<void> delete(VodDownload job) => _serial(() async {
    if (!identical(_items[job.id], job)) return;
    if (_active == job) {
      await _interrupt();
      job.status = VodStatus.paused;
    }
    _items.remove(job.id);
    try {
      await _save();
      final directory = _folder(job);
      if (await directory.exists()) await directory.delete(recursive: true);
    } catch (_) {
      _items[job.id] = job;
      await _save();
      rethrow;
    } finally {
      _advance();
      await refreshSpace();
    }
  });

  void notifyPlaybackEnded(VodDownload job) {
    if (identical(_items[job.id], job)) _playbackEnded.add(job);
  }

  Future<VodPlayback> playback(VodDownload job) => _serial(() async {
    if (!identical(_items[job.id], job) ||
        job.status != VodStatus.ready ||
        !await _currentProfile()) {
      throw StateError('Download unavailable');
    }
    final folder = _folder(job);
    if (!await _complete(folder, job)) {
      _missing(job);
      notifyListeners();
      await _save();
      throw const FileSystemException('Download unavailable');
    }
    return VodPlayback.open(folder, job._file!);
  });

  Future<({AppDatabase db, String sourceId, PlaybackPosition? resume})>
  watchState(VodDownload job) async {
    final matches = await _matchesSource(job);
    if (!await _currentProfile() || !identical(_items[job.id], job)) {
      throw StateError('Download unavailable');
    }
    // A replacement provider can reuse the original movie or episode IDs.
    final sourceId = matches
        ? job.sourceId
        : 'download:${p.basename(_directory!.path)}:${job.id}';
    final db = _db;
    final resume = await db.readPlaybackPosition(
      sourceId,
      job.item.kind,
      job.item.id,
    );
    return (db: db, sourceId: sourceId, resume: resume);
  }

  Future<bool> _complete(Directory folder, VodDownload job) async {
    final name = job._file;
    if (name == null || name != p.basename(name) || job.bytes <= 0) {
      return false;
    }
    try {
      if (name == 'index.m3u8') return await vodHlsComplete(folder);
      return await File(p.join(folder.path, name)).length() == job.bytes;
    } on FileSystemException {
      return false;
    }
  }

  void _missing(VodDownload job) {
    job.status = VodStatus.failed;
    job.error = 'The downloaded file is missing or incomplete.';
  }

  bool get _inBackground =>
      defaultTargetPlatform == TargetPlatform.android &&
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

  void _backgroundExpired() {
    _protected = false;
    _cancelActive(_pending);
    unawaited(_serial(_networkChanged));
  }

  Future<void> onForeground() => _serial(_networkChanged);

  void _advance() {
    if (_active != null || _directory == null) return;
    final job = _items.values
        .where((e) => e.status == VodStatus.queued)
        .firstOrNull;
    if (job == null || _pending != VodStatus.queued) {
      if (_protected) {
        _protected = false;
        unawaited(stopVodBackground().catchError((Object _) {}));
      }
      return;
    }
    // Android permits starting a new foreground service when the app is visible.
    if (!_protected && _inBackground) return;
    cancelInspection();
    _active = job;
    job.status = VodStatus.downloading;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    _client = client;
    _transfer = _download(job, client);
    unawaited(
      _transfer!.then(
        (_) => _serial(() async {
          if (_client != client) return;
          _active = null;
          _client = null;
          try {
            await _save();
          } catch (_) {
            job.status = VodStatus.failed;
            job.error = 'Could not save this download. Check free space.';
          }
          if (job.status == VodStatus.ready) _completed.add(job);
          _advance();
          await refreshSpace();
        }),
      ),
    );
  }

  Future<void> _download(VodDownload job, HttpClient client) async {
    bool cancelled() => _client != client;
    final gate = ProviderStreamGate.instance;
    try {
      // Restored and Wi-Fi queues can start long after the user's last action.
      final allowed = await _canDownload();
      if (cancelled()) return;
      if (!allowed) {
        job.status = VodStatus.paused;
        for (final item in _items.values) {
          if (item.status == VodStatus.queued) item.status = VodStatus.paused;
        }
        return;
      }
      if (!_protected) {
        await startVodBackground();
        _protected = true;
      }
      if (cancelled()) return;
      void notifyAndroid([int? rate]) {
        if (defaultTargetPlatform != TargetPlatform.android) return;
        final parental = ParentalControlService.instance;
        unawaited(
          updateVodBackground(
            id: job.id,
            title: parental.unavailable || parental.rules.enabled
                ? tr('Downloading')
                : job.title,
            amount: job.amount,
            percent: job.percent,
            bytesPerSecond: rate,
            remainingBytes: job.total == null ? null : job.total! - job.bytes,
          ),
        );
      }

      notifyAndroid();
      final directory = _folder(job);
      await directory.create(recursive: true);
      final stream = await _resolve(job, cancelled);
      if (cancelled()) return;
      gate.reserve(stream, owner: job, allowLimitExceeded: true);
      final transfer = Stopwatch()..start();
      int? firstBytes;
      var lastReport = -1000;
      final elapsed = Stopwatch()..start();
      final name = await downloadVod(
        stream: stream,
        directory: directory,
        client: client,
        cancelled: cancelled,
        freeBytes: () => platformAvailableDiskBytes(directory),
        progress: (bytes, total) {
          if (cancelled()) return;
          firstBytes ??= bytes;
          job.bytes = bytes;
          job.total = total;
          final ms = transfer.elapsedMilliseconds;
          if (ms - lastReport >= 1000) {
            lastReport = ms;
            notifyAndroid(
              ms >= 1000 ? (bytes - firstBytes!) * 1000 ~/ ms : null,
            );
          }
          if (elapsed.elapsedMilliseconds >= 250) {
            elapsed.reset();
            notifyListeners();
          }
        },
      );
      if (cancelled()) return;
      job._file = name;
      job.total = job.bytes;
      job.status = VodStatus.ready;
    } catch (error) {
      if (cancelled()) return;
      if (!_protected && _inBackground) {
        job.status = _pending;
        return;
      }
      job.status = VodStatus.failed;
      job.error = switch (error) {
        UnsupportedError() => 'This source does not support offline playback.',
        FileSystemException() =>
          'Could not save this download. Check free space.',
        _ => 'Download failed',
      };
    } finally {
      client.close(force: true);
      gate.release(job);
    }
  }

  Future<MediaItem?> _catalogItem(VodDownload job) async {
    final item = job.item;
    final cached = await _db.readMediaItemsByIds(job.sourceId, item.kind, [
      item.id,
      if (item.parentId != null) '${item.id}:${item.parentId}',
    ]);
    return cached
        .where((row) => row.id == item.id && row.parentId == item.parentId)
        .firstOrNull;
  }

  Future<bool> _matchesSource(VodDownload job) async {
    final sources = await _store.list();
    return sources.any(
      (s) =>
          s.id == job.sourceId &&
          sourceCacheIdentityForConfig(s) == job.sourceIdentity,
    );
  }

  // Restore artwork from the catalog without storing provider URLs in downloads.json.
  Future<MediaItem?> artworkFor(VodDownload job) async {
    if (!await _matchesSource(job) || !identical(_items[job.id], job)) {
      return null;
    }
    return _catalogItem(job);
  }

  Future<StreamInfo> _resolve(
    VodDownload job,
    bool Function() cancelled,
  ) async {
    if (!await _currentProfile() || cancelled()) {
      throw StateError('Profile changed');
    }
    final config = (await _store.list()).firstWhere(
      (s) =>
          s.id == job.sourceId &&
          sourceCacheIdentityForConfig(s) == job.sourceIdentity,
    );
    var item = job.item;
    if (item.extra.isEmpty) {
      item =
          await _catalogItem(job) ?? (throw StateError('Download unavailable'));
    }
    final revealed = await _db.revealMediaItem(item);
    if (cancelled()) throw StateError('Cancelled');
    final source = _resolving = config.build();
    try {
      await source.connect();
      if (cancelled()) throw StateError('Cancelled');
      return await source.resolveMedia(revealed);
    } finally {
      if (_resolving == source) {
        _resolving = null;
        await source.dispose();
      }
    }
  }

  void _cancelActive(VodStatus status) {
    if (_active?.status != VodStatus.downloading) return;
    _active!.status = status;
    _client?.close(force: true);
    _client = null;
    final source = _resolving;
    _resolving = null;
    if (source != null) unawaited(source.dispose());
  }

  Future<void> _interrupt() async {
    _cancelActive(VodStatus.paused);
    await _transfer;
    _active = null;
  }

  Future<void> _detach() async {
    cancelInspection();
    onVodBackgroundTimeout = null;
    onPauseVodDownload = null;
    await _subscription?.cancel();
    await _interrupt();
    if (_protected) {
      _protected = false;
      await stopVodBackground().catchError((Object _) {});
    }
    _directory = null;
    _items.clear();
    _onWifi = false;
    _wifiOnly = false;
    _files.clear();
    _availableBytes = null;
  }

  Future<void> close() => _serial(_detach);
}
