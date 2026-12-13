import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute, kIsWeb, visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:crypto/crypto.dart';

import '../data/load_token.dart';
import '../data/diagnostics_log.dart';
import '../data/epg_download_cache.dart';
import '../data/net.dart';
import '../data/secret_locator_vault.dart' show hasSealedLocator;
import 'epg_guides.dart';
import 'epg_matching.dart';
import 'epg_mapping.dart';
import 'expiry.dart';
import 'm3u_catalog.dart';
import 'source.dart';
import 'source_identity.dart';
import 'xtream_source.dart';

/// Only provider-supplied HTTP playback options are accepted from a playlist.
Map<String, String> m3uPlaybackHeaders(Channel channel, String? userAgent) {
  final headers = <String, String>{};
  void add(String name, String? value) {
    if (value != null && value.isNotEmpty &&
        !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
      headers[name] = value;
    }
  }
  add('User-Agent', channel.extra['streamUserAgent'] as String? ?? userAgent);
  add('Referer', channel.extra['streamReferer'] as String?);
  return headers;
}

/// Live and VOD catalogs backed by one extended M3U/M3U8 playlist (URL).
///
/// Stream URLs are static, so resolving needs no network. EPG comes from an
/// XMLTV guide — either an explicit [epgUrl] or the playlist's own
/// `url-tvg`/`x-tvg-url`/`tvg-url` header attributes. Credentialed `get.php` links without
/// either use the provider's sibling `xmltv.php` endpoint.
class M3uSource
    implements
        Source,
        BatchedEpgSource,
        MappedEpgSource,
        SelectedChannelEpgSource,
        CatchupSource,
        SourceCapabilityReporter,
        ProviderStreamSource,
        FullMediaCatalogSource,
        SharedCatalogSource,
        RefreshableSource {
  final String sourceId;
  final String playlistUrl;
  final String? epgUrl;

  /// Extra XMLTV guides layered *under* [epgUrl]/`url-tvg`, in priority order.
  /// [mergeEpgGuides] lets them fill missing channels, gaps around the current
  /// time, and extend a higher-priority schedule after its last programme.
  final List<String> extraEpgUrls;
  final Duration epgOffset;

  final String? userAgent;
  @override
  final epgMapping = EpgMappingSession();
  final String? catchupTimezone;
  final int? catchupOffsetMinutes;
  final int? catchupMaxDays;
  final int? maximumStreams;

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..autoUncompress = false;

  List<Channel>? _channels;
  List<Category>? _categories;
  M3uMediaCatalog? _media;
  Object? _catalogKey;
  Future<void>? _catalogPreparation;
  Future<void>? _parseFuture;
  LoadToken? _parseToken;
  int _parseGeneration = 0;
  bool _disposed = false;
  String? _headerEpgUrl;
  Uri? _effectivePlaylistUri;
  XtreamSource? _xtreamApi;
  bool _headerKnown = false;
  CatchupCapability _catchupCapability = CatchupCapability.unsupported;

  M3uSource({
    required this.sourceId,
    required this.playlistUrl,
    this.epgUrl,
    this.extraEpgUrls = const [],
    this.epgOffset = Duration.zero,
    this.userAgent,
    this.catchupTimezone,
    this.catchupOffsetMinutes,
    this.catchupMaxDays,
    this.maximumStreams,
    this.displayName,
  });

  /// User-assigned label (from SourceConfig); preferred over the derived name.
  final String? displayName;

  @override
  String get id => sourceId;

  @override
  ProviderStreamAccount get streamAccount => ProviderStreamAccount(
    id: providerStreamAccountId(playlistUrl),
    maximumStreams: maximumStreams ?? 1,
  );

  @override
  String get name => displayName?.trim().isNotEmpty == true
      ? displayName!.trim()
      : 'M3U · ${Uri.tryParse(playlistUrl)?.host ?? 'playlist'}';

  @override
  CatchupCapability get catchupCapability => _catchupCapability;

  String? get _defaultEpgUrl {
    return _inferEpgUrl(_effectivePlaylistUri) ??
        _inferEpgUrl(Uri.tryParse(playlistUrl));
  }

  String? _inferEpgUrl(Uri? uri) {
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        !uri.path.endsWith('/get.php')) {
      return null;
    }
    final username = uri.queryParameters['username'];
    final password = uri.queryParameters['password'];
    if (username == null ||
        username.isEmpty ||
        password == null ||
        password.isEmpty) {
      return null;
    }
    // These playlist links share their credentials with the sibling XMLTV
    // endpoint. Keep the source M3U and never probe the player API.
    return uri
        .resolve('xmltv.php')
        .replace(
          userInfo: '',
          queryParameters: {'username': username, 'password': password},
          fragment: '',
        )
        .toString();
  }

  List<String> get _headerEpgUrls {
    final raw = _headerEpgUrl;
    final base = _effectivePlaylistUri ?? Uri.tryParse(playlistUrl);
    if (raw == null || base == null) return const [];
    final urls = <String>{};
    for (final value in raw.split(RegExp(r'[\s,]+'))) {
      if (value.isEmpty) continue;
      final relative = Uri.tryParse(value);
      if (relative == null) continue;
      final uri = base.resolveUri(relative);
      if ((uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
        continue;
      }
      urls.add(uri.toString());
      if (urls.length == kMaxEpgGuides) break;
    }
    return urls.toList(growable: false);
  }

  @override
  SourceCapabilities get sourceCapabilities => SourceCapabilities(
    epg:
        (epgUrl?.isNotEmpty == true ||
            extraEpgUrls.any((url) => url.isNotEmpty) ||
            _headerEpgUrls.isNotEmpty ||
            _defaultEpgUrl != null)
        ? CapabilityAvailability.supported
        : (!_headerKnown
              ? CapabilityAvailability.unknown
              : CapabilityAvailability.unavailable),
    catchup: !_headerKnown
        ? CapabilityAvailability.unknown
        : (_catchupCapability.supported
              ? CapabilityAvailability.supported
              : CapabilityAvailability.unavailable),
    resolution: ResolutionCapability.playlistDefined,
    prefetchPlaybackSeasons: false,
  );

  @override
  Future<void> connect() async {} // nothing to authenticate

  @override
  Future<List<Category>> categories() async {
    await _ensureParsed();
    return _categories!;
  }

  @override
  Future<List<Channel>> channels({String? categoryId}) async {
    await _ensureParsed();
    if (categoryId == null) return _channels!;
    return _channels!.where((c) => c.categoryId == categoryId).toList();
  }

  @override
  Future<StreamInfo> resolve(Channel channel) async {
    assert(
      !hasSealedLocator(channel.extra),
      'sealed locator reached M3uSource.resolve — reveal it in '
      'LibraryRepository first',
    );
    final url = channel.extra['url']?.toString();
    if (url == null || url.isEmpty) {
      throw StateError('Channel "${channel.name}" has no stream URL');
    }
    return StreamInfo(
      url: url,
      headers: m3uPlaybackHeaders(channel, userAgent),
      providerAccount: streamAccount,
    );
  }

  @override
  Future<StreamInfo> resolveArchive(
    Channel channel,
    Programme programme,
  ) async {
    assert(
      !hasSealedLocator(channel.extra),
      'sealed locator reached M3uSource.resolveArchive — reveal it in '
      'LibraryRepository first',
    );
    final template =
        channel.extra['catchupSource']?.toString() ??
        catchupCapability.template;
    if (template == null || template.isEmpty) {
      throw UnsupportedError('M3U channel does not advertise catch-up');
    }
    // Archive templates use the provider's timestamps before the guide shift.
    final shift = (channel.extra['tvgShiftSeconds'] as int? ?? 0) + epgOffset.inSeconds;
    final start = programme.start.millisecondsSinceEpoch ~/ 1000 - shift;
    final end = programme.stop.millisecondsSinceEpoch ~/ 1000 - shift;
    final url = template
        .replaceAll('{start}', '$start')
        .replaceAll('{end}', '$end')
        .replaceAll('%START%', '$start')
        .replaceAll('%END%', '$end');
    return StreamInfo(
      url: url,
      headers: m3uPlaybackHeaders(channel, userAgent),
      isLive: false,
      providerAccount: streamAccount,
    );
  }

  /// Unbatched fallback, kept for [Source]'s contract. Drains the same merged
  /// feed [epgBatched] builds, so the two can't diverge in matching or merge
  /// order — only in whether the result is held in memory at once.
  @override
  Future<List<Programme>> epg(List<Channel> channels) async {
    final batches = epgBatched(channels);
    if (batches == null) return const [];
    final out = <Programme>[];
    await for (final batch in batches) {
      out.addAll(batch);
    }
    return out;
  }

  @override
  Stream<List<Programme>>? epgBatched(
    List<Channel> channels, {
    LoadToken? token,
  }) {
    if (epgUrl?.isNotEmpty != true && !_headerKnown) {
      return _discoverEpg(channels, token);
    }
    final feeds = _guideFeeds(channels, token);
    return feeds.isEmpty ? null : mergeEpgGuides(feeds, token: token, timeOffset: epgOffset);
  }

  Stream<List<Programme>> _discoverEpg(
    List<Channel> channels,
    LoadToken? token,
  ) async* {
    // A new source can receive its channels from SQLite without parsing the
    // playlist. Discover its header in the background EPG stage rather than
    // interpreting an unknown header as a successful empty guide.
    if (_disposed || (token?.isCancelled ?? false)) {
      throw const LoadCancelledException();
    }
    await _restoreGuideHeader();
    while (!_headerKnown) {
      if (_disposed || (token?.isCancelled ?? false)) {
        throw const LoadCancelledException();
      }
      final generation = _parseGeneration;
      try {
        await _ensureParsed();
      } on LoadCancelledException {
        // A daily catalog refresh replaces the playlist parse, but does not
        // supersede this guide refresh. Join its replacement to obtain the URL.
        if (_disposed ||
            (token?.isCancelled ?? false) ||
            generation == _parseGeneration) {
          rethrow;
        }
      }
    }
    if (_disposed || (token?.isCancelled ?? false)) {
      throw const LoadCancelledException();
    }
    yield* mergeEpgGuides(_guideFeeds(channels, token), token: token, timeOffset: epgOffset);
  }

  /// The guides this source should ingest, in priority order: the playlist's
  /// own (explicit [epgUrl] or its header guides) first, then [extraEpgUrls].
  ///
  /// Empty when there is no guide URL or no provider channels. A nonempty
  /// playlist without usable ids/names still parses its guide: unmatched
  /// declarations supply the catalogue for explicit user mappings.
  List<EpgGuideFeed> _guideFeeds(List<Channel> channels, LoadToken? token) {
    if (channels.isEmpty) return const [];
    final headerUrls = _headerEpgUrls;
    final inferred = _defaultEpgUrl;
    final primaryOrigin = epgUrl?.isNotEmpty == true
        ? 'explicit'
        : headerUrls.isNotEmpty
        ? 'playlist_header'
        : inferred != null
        ? 'inferred_get_php'
        : 'none';
    final primaryUrls = <String>{
      if (epgUrl?.isNotEmpty == true)
        epgUrl!
      else if (headerUrls.isNotEmpty)
        ...headerUrls
      else
        ?inferred,
    };
    final urls = <String>{
      ...primaryUrls,
      for (final url in extraEpgUrls)
        if (url.isNotEmpty) url,
    }.take(kMaxEpgGuides).toList();
    DiagnosticsLog.instance.add(
      'epg',
      'm3u primary_origin=$primaryOrigin guides=${urls.length}',
    );
    epgMapping.validateGuides(
      urls.take(kMaxEpgGuides).map((url) => epgGuideId(id, url)),
    );
    if (urls.isEmpty) return const [];
    final tvgIds = buildTvgIdIndex(channels);
    final aliases = buildTvgNameIndex(channels);
    final variants = primaryUrls.isEmpty
        ? const <String, List<String>>{}
        : providerVariants(channels, tvgIds);
    final primaryNames = primaryUrls.isEmpty
        ? const <String, List<String>>{}
        : buildPrimaryEpgNameIndex(channels, explicitNames: aliases);
    final names = urls.any((url) => !primaryUrls.contains(url))
        ? buildChannelNameIndex(channels, explicitNames: aliases)
        : const <String, List<String>>{};
    final shifts = <String, Duration>{};
    for (final channel in channels) {
      final seconds = channel.extra['tvgShiftSeconds'];
      if (seconds is int && seconds != 0) {
        shifts[channel.id] = Duration(seconds: seconds);
      }
    }

    Programme shiftProgramme(Programme programme) {
      final shift = shifts[programme.channelId];
      if (shift == null) return programme;
      return Programme(
        channelId: programme.channelId,
        start: programme.start.add(shift),
        stop: programme.stop.add(shift),
        title: programme.title,
        description: programme.description,
      );
    }

    EpgGuideFeed shiftGuide(EpgGuideFeed guide) => shifts.isEmpty
        ? guide
        : EpgGuideFeed(
            url: guide.url,
            requiredForMapping: guide.requiredForMapping,
            open: () => guide.open().map(
              (batch) => batch.map(shiftProgramme).toList(),
            ),
          );

    return [
      for (var i = 0; i < urls.length && i < kMaxEpgGuides; i++)
        shiftGuide(
          xmltvGuideFeed(
            url: urls[i],
            cachedDownload: (uri, file) =>
                _downloadToFile(uri, file, token: token),
            tvgIdToChannelIds: tvgIds,
            variants: primaryUrls.contains(urls[i]) ? variants : const {},
            nameToChannelIds: primaryUrls.contains(urls[i])
                ? primaryNames
                : names,
            token: token,
            guideId: epgGuideId(id, urls[i]),
            guideLabel: primaryUrls.contains(urls[i])
                ? 'Playlist guide'
                : 'XMLTV guide ${i + 1}',
            mapping: epgMapping,
          ),
        ),
    ];
  }

  @override
  Future<List<MediaCategory>> mediaCategories(ContentKind kind) async {
    await _ensureParsed();
    return _media!.categories[kind] ?? const [];
  }

  Future<M3uMediaCatalog> mediaCatalog() async {
    await _ensureParsed();
    return _media ?? (throw const LoadCancelledException());
  }

  @override
  Future<List<MediaItem>> mediaItems(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    int? maxPages,
  }) async {
    await _ensureParsed();
    final items = parent == null
        ? _media!.roots[kind] ?? const <MediaItem>[]
        : _media!.children[parent.id] ?? const <MediaItem>[];
    return items.where((item) =>
      item.kind == kind && (categoryId == null || item.categoryId == categoryId),
    ).toList();
  }

  @override
  Future<List<MediaItem>> allMediaItems(ContentKind kind, {LoadToken? token}) async {
    if (token?.isCancelled ?? false) throw const LoadCancelledException();
    final items = await mediaItems(kind);
    if (token?.isCancelled ?? false) throw const LoadCancelledException();
    return items;
  }

  @override
  Future<MediaPage> mediaItemsPage(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    int page = 1,
  }) async {
    const pageSize = 100;
    final items = await mediaItems(kind, categoryId: categoryId, parent: parent);
    final totalPages = (items.length + pageSize - 1) ~/ pageSize;
    final start = (page - 1) * pageSize;
    return MediaPage(
      items: start < 0 || start >= items.length
          ? const []
          : items.skip(start).take(pageSize).toList(),
      page: page,
      totalPages: totalPages < 1 ? 1 : totalPages,
    );
  }

  @override
  Future<List<MediaItem>> searchMedia(
    ContentKind kind,
    String query, {
    String? categoryId,
  }) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final items = await mediaItems(kind, categoryId: categoryId);
    return items.where((item) => item.title.toLowerCase().contains(q)).toList();
  }

  @override
  Future<MediaItem> mediaDetails(MediaItem item) async {
    if (item.kind != ContentKind.movie || _disposed) return item;
    final link = _panelStream(item.extra['url'], 'movie');
    if (link == null) return item;
    final (source, id) = link;
    final request = item.copyWith(id: id);
    final details = await source.mediaDetails(request);
    return identical(request, details) ? item : details.copyWith(id: item.id);
  }

  @override
  Future<List<Programme>> epgForSelectedChannel(Channel channel) async {
    if (_disposed || !epgMapping.allowsPortalChannel(channel.id)) return const [];
    final link = _panelStream(channel.extra['url'], 'live');
    if (link == null) return const [];
    final (source, id) = link;
    final rows = await source.epgForSelectedChannel(Channel(id: id, name: channel.name));
    final shift = Duration(seconds: channel.extra['tvgShiftSeconds'] as int? ?? 0);
    return [
      for (final row in rows)
        Programme(channelId: channel.id, start: row.start.add(shift), stop: row.stop.add(shift),
          title: row.title, description: row.description),
    ];
  }

  (XtreamSource, String)? _panelStream(Object? url, String kind) {
    final playlist = Uri.tryParse(playlistUrl);
    final stream = Uri.tryParse(url?.toString() ?? '');
    if (playlist == null ||
        stream == null ||
        (playlist.scheme != 'http' && playlist.scheme != 'https') ||
        !playlist.path.endsWith('/get.php') ||
        stream.userInfo.isNotEmpty ||
        stream.scheme != playlist.scheme ||
        stream.host != playlist.host ||
        stream.port != playlist.port) {
      return null;
    }
    final credentials = xtreamCredentialsFromUrl(playlist);
    if (credentials == null) return null;
    final prefix = playlist.pathSegments.length - 1;
    final parts = stream.pathSegments;
    final int usernameIndex;
    if (parts.length == prefix + 4 && parts[prefix] == kind) {
      usernameIndex = prefix + 1;
    } else if (kind == 'live' && parts.length == prefix + 3) {
      usernameIndex = prefix;
    } else {
      return null;
    }
    if (parts[usernameIndex] != credentials.username ||
        parts[usernameIndex + 1] != credentials.password) {
      return null;
    }
    for (var index = 0; index < prefix; index++) {
      if (parts[index] != playlist.pathSegments[index]) return null;
    }
    final providerId = RegExp(
      r'^([1-9]\d*)(?:\.[a-z0-9]+)?$',
      caseSensitive: false,
    ).firstMatch(parts.last)?[1];
    if (providerId == null) return null;
    final source = _xtreamApi ??= XtreamSource(
      sourceId: sourceId,
      host: playlist.resolve('.').replace(userInfo: '').toString(),
      username: credentials.username,
      password: credentials.password,
      retryMediaDetails: false,
      epgOffset: epgOffset,
    );
    return (source, providerId);
  }

  @override
  Future<StreamInfo> resolveMedia(MediaItem item) async {
    if (item.kind != ContentKind.movie && item.kind != ContentKind.episode) {
      throw UnsupportedError('This M3U item is not playable');
    }
    assert(!hasSealedLocator(item.extra), 'Reveal the M3U media locator before playback');
    final url = item.extra['url'] as String?;
    if (url == null || url.isEmpty) throw StateError('M3U item has no stream URL');
    return StreamInfo(
      url: url,
      isLive: false,
      headers: m3uPlaybackHeaders(Channel(id: item.id, name: item.title, extra: item.extra), userAgent),
      providerAccount: streamAccount,
    );
  }

  @override
  Future<void> prepareCatalog(Object refreshKey, {required bool refresh}) {
    if (identical(_catalogKey, refreshKey) && _catalogPreparation != null) {
      return _catalogPreparation!;
    }
    if (refresh) invalidate();
    _catalogKey = refreshKey;
    return _catalogPreparation = _ensureParsed();
  }

  /// Read only metadata in the configured playlist URL. Access to an M3U
  /// does not imply access to player_api.php; probing it can reject the account.
  /// Users can explicitly upgrade to Xtream in source settings when supported.
  @override
  Future<SubscriptionExpiry> subscriptionExpiry() async =>
      subscriptionExpiryFromPlaylistUrl(playlistUrl);

  @override
  Future<void> dispose() async {
    _disposed = true;
    _parseToken?.cancel();
    _parseGeneration++;
    _parseFuture = null;
    _catalogKey = null;
    _catalogPreparation = null;
    _media = null;
    _http.close(force: true);
    await _xtreamApi?.dispose();
  }

  // ── parsing ────────────────────────────────────────────────────────────

  // Small playlists parse fast enough inline; isolate spawn overhead would
  // dominate. Mirrors XtreamSource's `_isolateJsonThreshold`.
  static const _isolateM3uThreshold = 256 * 1024;

  @override
  void invalidate() {
    _parseToken?.cancel();
    // Drop everything _ensureParsed memoizes so a forced reload re-downloads
    // and re-parses the playlist — otherwise a stale channel list, header EPG
    // url, and catch-up capability would survive "Reload source".
    _parseGeneration++;
    _parseFuture = null;
    _channels = null;
    _categories = null;
    _media = null;
    _catalogKey = null;
    _catalogPreparation = null;
    _headerEpgUrl = null;
    _effectivePlaylistUri = null;
    _headerKnown = false;
    _catchupCapability = CatchupCapability.unsupported;
  }

  Future<void> _ensureParsed() async {
    if (_disposed) throw const LoadCancelledException();
    if (_channels != null && _media != null) return;
    final pending = _parseFuture;
    if (pending != null) return pending;
    final token = LoadToken();
    _parseToken = token;
    final future = _parse(_parseGeneration, token);
    _parseFuture = future;
    try {
      await future;
    } finally {
      if (identical(_parseFuture, future)) {
        _parseFuture = null;
        _parseToken = null;
      }
    }
  }

  Future<void> _parse(int generation, LoadToken token) async {
    var effectiveUri = Uri.parse(playlistUrl);
    Future<T> download<T extends Object>(
      Future<T> Function(HttpOperation, HttpClientResponse) read,
    ) => _download<T>(
      effectiveUri,
      kPlaylistWorkload,
      generation: generation,
      token: token,
      onResponseUri: (uri) => effectiveUri = uri,
      read: read,
    );
    final M3uParsed parsed;
    if (kIsWeb) {
      parsed = await download((operation, response) async {
        final parser = _M3uPlaylistParser();
        await for (final line in operation.readPlaylistLines(response)) {
          if (token.isCancelled) throw const LoadCancelledException();
          parser.addLine(line);
        }
        parser.finish();
        return parser.takeBatch(preserveSeriesIds: true);
      });
    } else {
      final bytes = await download(
        (operation, response) => operation.readBytes(response),
      );
      // Keep large decodes and parses off the Flutter UI isolate.
      parsed = bytes.length < _isolateM3uThreshold
          ? _parseM3uBytes(bytes)
          : await compute(_parseM3uBytes, bytes);
    }
    if (_disposed || generation != _parseGeneration) {
      throw const LoadCancelledException();
    }
    _channels = parsed.channels;
    _categories = parsed.categories;
    _media = parsed.media;
    await _rememberHeader(
      parsed.headerEpgUrl,
      parsed.catchupCapability,
      parsed.rejectedRows,
      effectiveUri,
    );
  }

  Future<void> readCatalog(
    LoadToken token,
    Future<void> Function(Stream<M3uParsed>) consume, {
    bool limitBodyBytes = true,
  }) async {
    final uri = Uri.parse(playlistUrl);
    final generation = _parseGeneration;
    var effectiveUri = uri;
    final operation = HttpOperation(
      kStreamingM3uWorkload,
      onReadMetrics: (m) => DiagnosticsLog.instance.add(
        'http:playlist',
        'compressed_bytes=${m.compressedBytes} decoded_bytes=${m.decodedBytes}',
      ),
    );
    final parser = _M3uPlaylistParser();
    void checkCancellation() {
      if (token.isCancelled || _disposed || generation != _parseGeneration) {
        throw const LoadCancelledException();
      }
    }

    Stream<M3uParsed> batches(HttpClientResponse response) async* {
      var batchCharacters = 0;
      await for (final line in operation.readPlaylistLines(
        response,
        limitBodyBytes: limitBodyBytes,
      )) {
        checkCancellation();
        parser.addLine(line);
        batchCharacters += line.length;
        if (parser.batchLength == 500 ||
            (parser.batchLength > 0 && batchCharacters >= 1024 * 1024)) {
          yield parser.takeBatch();
          batchCharacters = 0;
        }
      }
      parser.finish();
      if (parser.batchLength != 0) yield parser.takeBatch();
    }

    Future<void>? reading;
    try {
      for (var attempt = 1; ; attempt++) {
        final complete = await providerHttpGet<bool>(
          uri,
          client: _http,
          operation: operation,
          token: token,
          headers: {HttpHeaders.userAgentHeader: ?userAgent},
          onResponseUri: (redirected) => effectiveUri = redirected,
          checkCancellation: checkCancellation,
          readResponse: (response) async {
            if (response.statusCode == HttpStatus.ok) {
              await (reading = consume(batches(response)));
              return true;
            }
            await response.take(0).drain<void>();
            if (attempt == 1 && isTransientHttpStatus(response.statusCode)) {
              return false;
            }
            throw StateError(
              'HTTP ${response.statusCode} fetching ${redactUrl(uri)}',
            );
          },
        );
        if (complete) break;
        await operation.wait(
          Future<void>.delayed(const Duration(milliseconds: 600)),
        );
      }
    } catch (_) {
      // Timeout and cancellation abort the socket before the consumer finishes.
      await reading?.catchError((Object _) {});
      rethrow;
    }
    checkCancellation();
    await _rememberHeader(
      parser.headerEpgUrl,
      parser.capability,
      parser.rejectedRows,
      effectiveUri,
    );
  }

  Future<void> _rememberHeader(
    String? header,
    CatchupCapability parsedCapability,
    int rejectedRows,
    Uri effectiveUri,
  ) async {
    _headerEpgUrl = header;
    _effectivePlaylistUri = effectiveUri;
    _headerKnown = true;
    _catchupCapability = parsedCapability.supported
        ? CatchupCapability(
            mode: parsedCapability.mode,
            timezone: catchupTimezone ?? parsedCapability.timezone,
            fixedOffsetMinutes: catchupOffsetMinutes,
            maxArchiveWindow: catchupMaxDays == null
                ? parsedCapability.maxArchiveWindow
                : Duration(days: catchupMaxDays!),
            startFormat: parsedCapability.startFormat,
            endFormat: parsedCapability.endFormat,
            template: parsedCapability.template,
          )
        : parsedCapability;
    DiagnosticsLog.instance.add('parse:m3u', 'rejected_rows=$rejectedRows');
    try {
      await const FlutterSecureStorage().write(
        key: _guideHeaderKey,
        value: jsonEncode({
          'schemaVersion': 2,
          'url': _headerEpgUrl,
          'effectivePlaylistUri': effectiveUri.toString(),
          'at': DateTime.now().toIso8601String(),
        }),
      );
    } catch (_) {
      // Optional device-local metadata; channels remain usable without it.
    }
  }

  String get _guideHeaderKey => 'm3u_guide_header_${sha256.convert(utf8.encode(
    jsonEncode([playlistUrl, userAgent]),
  ))}';

  Future<bool> canRefreshGuideWithoutPlaylist() async {
    if (epgUrl?.isNotEmpty == true) return true;
    await _restoreGuideHeader();
    return _headerKnown;
  }

  Future<void> _restoreGuideHeader() async {
    if (_headerKnown) return;
    final generation = _parseGeneration;
    try {
      final raw = await const FlutterSecureStorage().read(key: _guideHeaderKey);
      if (_disposed || _headerKnown || generation != _parseGeneration) return;
      if (raw == null) return;
      final value = jsonDecode(raw) as Map;
      // Earlier parsers could miss a header, and never saved its redirect base.
      if (value['schemaVersion'] != 2) return;
      final at = DateTime.parse(value['at'] as String);
      final age = DateTime.now().difference(at);
      if (age.isNegative || age >= const Duration(hours: 24)) return;
      final url = value['url'];
      if (url != null && url is! String) return;
      final savedBase = value['effectivePlaylistUri'];
      if (savedBase is! String) return;
      final base = Uri.tryParse(savedBase);
      if (base == null ||
          (base.scheme != 'http' && base.scheme != 'https') ||
          base.host.isEmpty) {
        return;
      }
      _headerEpgUrl = url as String?;
      _effectivePlaylistUri = base;
      _headerKnown = true;
    } catch (_) {
      // Fall back to discovering the header from the playlist.
    }
  }

  Future<T> _download<T extends Object>(
    Uri uri,
    HttpWorkloadPolicy policy, {
    required int generation,
    required LoadToken token,
    required Future<T> Function(HttpOperation, HttpClientResponse) read,
    void Function(Uri)? onResponseUri,
  }) async {
    final operation = HttpOperation(
      policy,
      onReadMetrics: (m) => DiagnosticsLog.instance.add(
        'http:${policy.name}',
        'compressed_bytes=${m.compressedBytes} decoded_bytes=${m.decodedBytes}',
      ),
    );
    for (var attempt = 1; ; attempt++) {
      try {
        final result = await providerHttpGet<T?>(
          uri,
          client: _http,
          operation: operation,
          token: token,
          headers: {HttpHeaders.userAgentHeader: ?userAgent},
          onResponseUri: onResponseUri,
          checkCancellation: () {
            if (_disposed || generation != _parseGeneration) {
              throw const LoadCancelledException();
            }
          },
          readResponse: (resp) async {
            if (resp.statusCode == HttpStatus.ok) {
              return read(operation, resp);
            }
            await operation.wait(resp.take(0).drain<void>());
            if (attempt >= 2 || !isTransientHttpStatus(resp.statusCode)) {
              throw StateError(
                'HTTP ${resp.statusCode} fetching ${redactUrl(uri)}',
              );
            }
            DiagnosticsLog.instance.add(
              'http:${policy.name}',
              'retrying HTTP ${resp.statusCode} attempt=2 url=${redactUrl(uri)}',
            );
            return null;
          },
        );
        if (result != null) return result;
      } catch (error) {
        if (_disposed || generation != _parseGeneration) {
          throw const LoadCancelledException();
        }
        if (attempt >= 2 || !isTransientNetworkError(error)) rethrow;
      }
      await operation.wait(
        Future<void>.delayed(const Duration(milliseconds: 600)),
      );
    }
  }

  /// Streams [uri]'s body into [destination] without holding it in memory —
  /// the XMLTV path, whose guides can run to hundreds of MB.
  Future<EpgDownloadReceipt> _downloadToFile(
    Uri uri,
    File destination, {
    LoadToken? token,
  }) => const EpgDownloadCache().fetch(
    sourceId: id,
    uri: uri,
    client: _http,
    destination: destination,
    headers: {HttpHeaders.userAgentHeader: ?userAgent},
    token: token,
  );
}

/// Result of parsing a playlist, sent back from the parse isolate.
class M3uParsed {
  final List<Channel> channels;
  final List<Category> categories;
  final String? headerEpgUrl;
  final CatchupCapability catchupCapability;
  final int rejectedRows;
  final M3uMediaCatalog media;
  final M3uSeriesIdentities? seriesIdentities;
  const M3uParsed(
    this.channels,
    this.categories,
    this.headerEpgUrl, [
    this.catchupCapability = CatchupCapability.unsupported,
    this.rejectedRows = 0,
    this.media = const M3uMediaCatalog(),
    this.seriesIdentities,
  ]);
}

/// Isolate entrypoint: decodes [bytes] and parses the playlist. Kept top-level
/// and pure so it can run under [compute] (no access to instance state).
M3uParsed _parseM3uBytes(Uint8List bytes) =>
    parseM3uPlaylist(utf8.decode(bytes, allowMalformed: true));

/// Parses an extended M3U playlist. Public only for tests — production code
/// goes through [M3uSource], which runs this on a background isolate.
@visibleForTesting
M3uParsed parseM3uPlaylist(String content) {
  final parser = _M3uPlaylistParser();
  for (final line in const LineSplitter().convert(content)) {
    parser.addLine(line);
  }
  parser.finish();
  return parser.takeBatch(preserveSeriesIds: true);
}

class _M3uPlaylistParser {
  var channels = <Channel>[];
  var categoryTitles = <String>{};
  final seriesIdentities = M3uSeriesIdentities();
  late var mediaBuilder = M3uMediaBuilder(seriesIdentities);
  String? headerEpgUrl;
  CatchupCapability capability = CatchupCapability.unsupported;

  String? _name, _group, _logo, _tvgId, _tvgName;
  String? mediaType;
  var isMedia = false, isRadio = false;
  String? entryUserAgent, entryReferer;
  String? headerCatchupSource;
  var headerCatchupDays = 0;
  var headerTvgShiftSeconds = 0;
  String? catchupSource;
  var catchupDays = 0;
  var tvgShiftSeconds = 0;
  var rejectedRows = 0;
  var hasPlaylistMarker = false;
  var batchLength = 0;
  var _acceptedRows = 0;
  var _liveCount = 0;

  void addLine(String raw) {
    final trimmed = raw.trim();
    final line = trimmed.startsWith('\uFEFF') ? trimmed.substring(1) : trimmed;
    if (line.isEmpty) return;

    if (line.startsWith('#EXTM3U')) {
      hasPlaylistMarker = true;
      headerEpgUrl = _headerEpgAttribute(line);
      headerTvgShiftSeconds = _shiftInSeconds(_attr(line, 'tvg-shift')) ?? 0;
      final catchup = _attr(line, 'catchup')?.toLowerCase();
      final days = int.tryParse(_attr(line, 'catchup-days') ?? '');
      headerCatchupSource = _attr(line, 'catchup-source');
      headerCatchupDays = days ?? 0;
      if (headerCatchupSource != null && catchup != 'none') {
        capability = CatchupCapability(
          mode: CatchupUrlMode.m3uTemplate,
          maxArchiveWindow: days == null ? null : Duration(days: days),
          template: headerCatchupSource,
        );
      }
      return;
    }
    if (line.startsWith('#EXTINF')) {
      hasPlaylistMarker = true;
      if (_name != null) {
        rejectedRows++;
        entryUserAgent = entryReferer = null;
      }
      _tvgId = _attr(line, 'tvg-id');
      _tvgName = _attr(line, 'tvg-name')?.trim();
      tvgShiftSeconds =
          _shiftInSeconds(_attr(line, 'tvg-shift')) ?? headerTvgShiftSeconds;
      _logo = _attr(line, 'tvg-logo');
      _group = _attr(line, 'group-title');
      _name = _entryTitle(line);
      mediaType =
          _attr(line, 'stream-type') ??
          _attr(line, 'media-type') ??
          _attr(line, 'type');
      isMedia =
          _attr(line, 'media')?.toLowerCase() == 'true' ||
          _attr(line, 'media-dir') != null ||
          _attr(line, 'media-size') != null;
      isRadio = _attr(line, 'radio')?.toLowerCase() == 'true';
      final entryMode = _attr(line, 'catchup')?.toLowerCase();
      catchupSource = entryMode == 'none'
          ? null
          : (_attr(line, 'catchup-source') ?? headerCatchupSource);
      catchupDays =
          int.tryParse(_attr(line, 'catchup-days') ?? '') ?? headerCatchupDays;
      if (catchupSource != null) {
        final window = catchupDays > 0 ? Duration(days: catchupDays) : null;
        if (!capability.supported ||
            (window != null &&
                (capability.maxArchiveWindow == null ||
                    window > capability.maxArchiveWindow!))) {
          capability = CatchupCapability(
            mode: CatchupUrlMode.m3uTemplate,
            maxArchiveWindow: window,
            template: catchupSource,
          );
        }
      }
      return;
    }
    if (line.startsWith('#EXTGRP:')) {
      if (_name != null && (_group?.isNotEmpty != true)) {
        _group = line.substring(8).trim();
      }
      return;
    }
    if (line.startsWith('#EXT-X-PLAYLIST-TYPE:')) {
      if (_name != null && line.substring(21).trim().toUpperCase() == 'VOD') {
        isMedia = true;
      }
      return;
    }
    if (line.startsWith('#EXTVLCOPT:')) {
      final option = line.substring('#EXTVLCOPT:'.length);
      final separator = option.indexOf('=');
      if (separator > 0) {
        final key = option.substring(0, separator).trim().toLowerCase();
        final value = option.substring(separator + 1).trim();
        if (value.isNotEmpty && !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
          if (key == 'http-user-agent') entryUserAgent = value;
          if (key == 'http-referrer' || key == 'http-referer') {
            entryReferer = value;
          }
        }
      }
      return;
    }
    if (line.startsWith('#')) return;

    // A URL line completes the pending channel.
    if (_name != null) {
      final group = _group;
      final g = (group == null || group.isEmpty) ? 'Uncategorized' : group;
      final entry = Channel(
        // The stream URL is the only per-entry unique key. tvg-id must NOT
        // be the id: playlists commonly reuse one tvg-id across quality
        // variants (HD/FHD/4K of the same channel), and the SQLite cache's
        // (source_id, id) primary key would silently drop all but one.
        // The XMLTV mapping attributes stay in extra.
        id: stableM3uChannelId(line),
        name: _name!,
        number: _liveCount + 1,
        logo: _logo?.isNotEmpty == true ? _logo : null,
        categoryId: g,
        archiveDays: catchupSource == null
            ? 0
            : (catchupDays > 0 ? catchupDays : kDefaultArchiveDays),
        extra: {
          'url': line,
          'streamUserAgent': ?entryUserAgent,
          'streamReferer': ?entryReferer,
          if (_tvgId != null && _tvgId!.isNotEmpty) 'tvgId': _tvgId,
          if (_tvgName?.isNotEmpty == true) 'tvgName': _tvgName,
          if (tvgShiftSeconds != 0) 'tvgShiftSeconds': tvgShiftSeconds,
          ...?catchupSource == null
              ? null
              : <String, dynamic>{'catchupSource': catchupSource},
        },
      );
      if (!mediaBuilder.add(
        entry,
        mediaType: mediaType,
        media: isMedia,
        radio: isRadio,
      )) {
        categoryTitles.add(g);
        channels.add(entry);
        _liveCount++;
      }
      batchLength++;
      _acceptedRows++;
      _name = _group = _logo = _tvgId = _tvgName = catchupSource = null;
      entryUserAgent = entryReferer = null;
      catchupDays = 0;
    }
  }

  static int? _shiftInSeconds(String? raw) {
    final value = double.tryParse(raw ?? '');
    if (value == null || !value.isFinite || value.abs() > 86400) return null;
    if (value.abs() <= 12) return (value * 3600).round();
    // OTT playlists can also express longer numeric values in seconds.
    return value == value.roundToDouble() ? value.toInt() : null;
  }

  void finish() {
    if (!hasPlaylistMarker) {
      throw const FormatException('Invalid M3U playlist response');
    }
    if (_name != null) rejectedRows++;
    if (rejectedRows != 0 && _acceptedRows == 0) {
      throw const FormatException('Incomplete M3U playlist entry');
    }
  }

  M3uParsed takeBatch({bool preserveSeriesIds = false}) {
    final batch = M3uParsed(
      channels,
      categoryTitles
          .map((title) => Category(id: title, title: title))
          .toList(),
      headerEpgUrl,
      capability,
      rejectedRows,
      mediaBuilder.build(preserveSeriesIds: preserveSeriesIds),
      preserveSeriesIds ? null : seriesIdentities,
    );
    channels = <Channel>[];
    categoryTitles.clear();
    mediaBuilder = M3uMediaBuilder(seriesIdentities);
    batchLength = 0;
    return batch;
  }
}

final _attributePatterns = <String, RegExp>{};

String? _attr(String line, String key) => _attributePatterns
    .putIfAbsent(key, () => RegExp('$key="([^"]*)"'))
    .firstMatch(line)
    ?.group(1);

String? _headerEpgAttribute(String line) {
  final matches = RegExp(
    r'''(?:^|\s)(url-tvg|x-tvg-url|tvg-url)\s*=\s*(?:"([^"]*)"|'([^']*)')(?=\s|$)''',
    caseSensitive: false,
  ).allMatches(line).toList();
  final values = <String>{};
  for (final key in const ['url-tvg', 'x-tvg-url', 'tvg-url']) {
    for (final match in matches) {
      if (match[1]!.toLowerCase() != key) continue;
      final value = (match[2] ?? match[3]!).trim();
      if (value.isNotEmpty) values.add(value);
    }
  }
  return values.isEmpty ? null : values.join(',');
}

// A comma inside metadata is data. Quotes after the delimiter belong to the title.
final _entryField = RegExp(
  r'''=\s*(?:".*?"|'.*?')(?=\s*,|\s+[\w-]+\s*=|\s*$)|,''',
);
final _embeddedGroup = RegExp(r'\sgroup-title="', caseSensitive: false);

String _entryTitle(String extinf) {
  for (final field in _entryField.allMatches(extinf)) {
    if (extinf[field.start] != ',') continue;
    // Some exports embed a second copy of the metadata in tvg-name.
    if (extinf.indexOf(_embeddedGroup, field.end) < 0) {
      return extinf.substring(field.end).trim();
    }
  }
  return '';
}
