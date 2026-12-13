import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../data/diagnostics_log.dart';
import '../data/device_class.dart';
import '../data/net.dart';
import '../data/provider_stream_gate.dart';
import 'android_multiview_player.dart';
import 'buffer_preset.dart';
import 'mpv_options.dart';
import 'playback_backend.dart';
import 'player_screen.dart'
    show LiveReconnectBudget, kReconnectStallMs, reconnectMinGapMs;
import 'resource_counters.dart';
import '../sources/source.dart';

enum MultiViewOpenStatus {
  opened,
  duplicate,
  busy,
  rateLimited,
  accessDenied,
  providerRefused,
  timeout,
  interrupted,
  ended,
  failed,
  cancelled,
  closed,
}

class MultiViewOpenResult {
  const MultiViewOpenResult(this.status, {this.error});

  final MultiViewOpenStatus status;
  final String? error;

  bool get opened => status == MultiViewOpenStatus.opened;
}

@immutable
class MultiViewItem {
  const MultiViewItem.channel(Channel value) : channel = value, media = null;
  const MultiViewItem.media(MediaItem value) : channel = null, media = value;

  final Channel? channel;
  final MediaItem? media;

  String get id => channel?.id ?? media!.id;
  String get title => channel?.name ?? media!.title;
  ContentKind get kind => media?.kind ?? ContentKind.live;
}

/// Owns the two Flutter playback sessions used by local MultiView.
///
/// Opens are deliberately single-flight. An item's resolver may perform a
/// provider request, so repeated opens of the same slot are rate-limited even
/// after a refusal. Closing the controller invalidates any resolver still in
/// flight before it can create or open a player.
class MultiViewController extends ChangeNotifier {
  MultiViewController({
    required Future<StreamInfo> Function(Channel channel) resolve,
    Future<StreamInfo> Function(MediaItem item)? resolveMedia,
    required Future<bool> Function() hasAccess,
    ProviderStreamGate? providerStreamGate,
    this.confirmStreamLimit,
    Player Function()? createPlayer,
    VideoController Function(Player player)? createVideoController,
    Widget Function(Player player, VideoController controller)? buildVideo,
    DateTime Function()? now,
    this.bufferPreset = BufferPreset.normal,
    this.openTimeout = const Duration(seconds: 15),
  }) : _resolve = resolve,
       _resolveMedia = resolveMedia,
       _hasAccess = hasAccess,
       _providerStreamGate = providerStreamGate ?? ProviderStreamGate.instance,
       _createPlayer = createPlayer,
       _createVideoController =
           createVideoController ?? _createDefaultVideoController,
       _buildVideo = buildVideo,
       _now = now ?? DateTime.now;

  static const Duration openCooldown = Duration(seconds: 3);
  static const Duration restartCooldown = Duration(minutes: 1);
  static const Duration _endedRecoveryDelay = Duration(seconds: 2);
  static final _transportError = RegExp(
    r'^(?:tcp: (?:connection to \S+ failed: )?(?:connection reset by peer|connection timed out)\.?|Android live transport error \d+)$',
    caseSensitive: false,
  );
  static final _playbackUrl = RegExp(
    r'\b[a-z][a-z0-9+.-]*://\S+',
    caseSensitive: false,
  );

  final Future<StreamInfo> Function(Channel) _resolve;
  final Future<StreamInfo> Function(MediaItem)? _resolveMedia;
  final Future<bool> Function() _hasAccess;
  final ProviderStreamGate _providerStreamGate;
  final Future<bool> Function(int limit)? confirmStreamLimit;
  final Player Function()? _createPlayer;
  final VideoController Function(Player) _createVideoController;
  final Widget Function(Player, VideoController)? _buildVideo;
  final DateTime Function() _now;
  final BufferPreset bufferPreset;
  final Duration openTimeout;
  final List<Object> _owners = [Object(), Object()];
  final List<_MultiViewSession?> _sessions = [null, null];
  final List<MultiViewOpenStatus?> _errors = [null, null];
  final List<DateTime?> _providerRetryAt = [null, null];
  final List<Duration?> _resumeAt = [null, null];
  final List<DateTime?> _lastOpenAt = [null, null];
  final List<int> _requestIds = [0, 0];
  final Map<int, String> _androidFallbackItems = {};
  final Set<int> _closingSlots = {};
  final Set<Future<void>> _closeOperations = {};

  Future<void> _audioOperations = Future<void>.value();
  int? _audioSlot;
  int? _openingSlot;
  int? _openingRequestId;
  int _closingCount = 0;
  Timer? _recoveryTimer;
  DateTime? _lastRecoveryRequestAt;
  bool _closed = false;
  bool _disposed = false;

  bool get opening => _openingSlot != null;
  int? get audioSlot => _audioSlot;

  bool openingAt(int slot) => _openingSlot == slot;
  bool reconnectingAt(int slot) {
    final session = _sessionAt(slot);
    return session != null &&
        (session.recoveryDue != null || session.recovering);
  }

  bool bufferingAt(int slot) =>
      _sessionAt(slot)?.player.state.buffering ?? false;
  Player? playerAt(int slot) => _sessionAt(slot)?.player;

  Channel? channelAt(int slot) => _sessionAt(slot)?.item.channel;
  MultiViewItem? itemAt(int slot) {
    if (_sessionAt(slot)?.item case final item?) return item;
    if (channelAt(slot) case final channel?) {
      return MultiViewItem.channel(channel);
    }
    return null;
  }

  StreamInfo? streamAt(int slot) => _sessionAt(slot)?.stream;

  Widget? videoAt(int slot, {BoxFit fit = BoxFit.contain}) {
    final session = _sessionAt(slot);
    if (session == null) return null;
    if (session.player.platform case final AndroidMultiViewPlayer native) {
      return native.video(fit);
    }
    final buildVideo = _buildVideo;
    return buildVideo == null
        ? _buildDefaultVideo(session.player, session.videoController!, fit: fit)
        : buildVideo(session.player, session.videoController!);
  }

  /// Last startup failure or terminal playback status for the requested slot.
  MultiViewOpenStatus? errorAt(int slot) {
    _checkSlot(slot);
    return _errors[slot];
  }

  DateTime? providerRetryAt(int slot) => _providerRetryAt[slot];
  Duration? resumeAt(int slot) => _resumeAt[slot];

  /// Rechecks the injected entitlement source without resolving a channel.
  /// Call on resume or at a known entitlement expiry, not on a timer.
  Future<bool> hasActiveAccess() async {
    if (_closed) return false;
    try {
      return await _hasAccess();
    } on Object {
      return false;
    }
  }

  Future<MultiViewOpenResult> open(int slot, Channel channel) =>
      _open(slot, MultiViewItem.channel(channel), () => _resolve(channel));

  Future<MultiViewOpenResult> openMedia(
    int slot,
    MediaItem item, {
    Duration? resumeFrom,
    StreamInfo? stream,
  }) async {
    _checkSlot(slot);
    if (_closed) return const MultiViewOpenResult(MultiViewOpenStatus.closed);
    final resolveMedia = _resolveMedia;
    if ((resolveMedia == null && stream == null) ||
        (item.kind != ContentKind.movie && item.kind != ContentKind.episode)) {
      return const MultiViewOpenResult(
        MultiViewOpenStatus.failed,
        error: 'Select a playable movie or episode.',
      );
    }
    return _open(
      slot,
      MultiViewItem.media(item),
      () => stream == null ? resolveMedia!(item) : Future.value(stream),
      resumeFrom: resumeFrom,
    );
  }

  Future<MultiViewOpenResult> _open(
    int slot,
    MultiViewItem item,
    Future<StreamInfo> Function() resolveStream, {
    Duration? resumeFrom,
  }) async {
    _checkSlot(slot);
    if (_closed) return const MultiViewOpenResult(MultiViewOpenStatus.closed);
    if (_openingSlot != null || _closingCount > 0) {
      return const MultiViewOpenResult(MultiViewOpenStatus.busy);
    }
    if (_sessions.any(
      (session) =>
          session?.item.kind == item.kind && session?.item.id == item.id,
    )) {
      return const MultiViewOpenResult(MultiViewOpenStatus.duplicate);
    }
    final now = _now();
    final lastOpen = _lastOpenAt[slot];
    if (lastOpen != null &&
        !now.isBefore(lastOpen) &&
        now.difference(lastOpen) < openCooldown) {
      return const MultiViewOpenResult(MultiViewOpenStatus.rateLimited);
    }

    final requestId = ++_requestIds[slot];
    _lastOpenAt[slot] = now;
    _openingSlot = slot;
    _openingRequestId = requestId;
    _errors[slot] = null;
    _providerRetryAt[slot] = null;
    _resumeAt[slot] = null;
    _notify();
    var reserved = false;
    var keepOpeningUntilResolve = false;
    _MultiViewSession? session;
    Player? pendingPlayer;
    var countedPlayer = false;
    try {
      if (!await hasActiveAccess()) {
        return const MultiViewOpenResult(
          MultiViewOpenStatus.accessDenied,
          error: 'Supporter access is required.',
        );
      }
      if (!_isCurrent(slot, requestId)) {
        return const MultiViewOpenResult(MultiViewOpenStatus.cancelled);
      }

      final previous = _sessions[slot];
      if (previous != null) {
        await _closeSession(slot, previous, keepError: true);
      }
      if (!_isCurrent(slot, requestId)) {
        return const MultiViewOpenResult(MultiViewOpenStatus.cancelled);
      }

      final resolveFuture = resolveStream();
      StreamInfo stream;
      try {
        stream = await resolveFuture.timeout(openTimeout);
      } on TimeoutException {
        _providerStreamGate.release(_owners[slot]);
        reserved = false;
        _holdOpeningUntil(resolveFuture, slot, requestId);
        keepOpeningUntilResolve = true;
        rethrow;
      }
      if (!_isCurrent(slot, requestId) || _closingCount > 0) {
        _providerStreamGate.release(_owners[slot]);
        return const MultiViewOpenResult(MultiViewOpenStatus.cancelled);
      }

      _checkProviderCooldown(stream);
      // A replacement on the same account reuses its previous allowance.
      final confirm = confirmStreamLimit;
      try {
        _providerStreamGate.reserve(
          stream,
          owner: _owners[slot],
          allowLimitExceeded: confirm == null ||
              previous?.stream.providerAccount?.id == stream.providerAccount?.id,
        );
      } on ProviderStreamLimitReached catch (error) {
        if (confirm == null) rethrow;
        final proceed = await confirm(error.limit);
        if (!proceed || !_isCurrent(slot, requestId)) {
          if (_isCurrent(slot, requestId)) _lastOpenAt[slot] = null;
          return const MultiViewOpenResult(MultiViewOpenStatus.cancelled);
        }
        _checkProviderCooldown(stream);
        _providerStreamGate.reserve(stream, owner: _owners[slot], allowLimitExceeded: true);
      }
      reserved = stream.providerAccount != null;

      final native =
          _createPlayer == null &&
          Platform.isAndroid &&
          isTelevision &&
          _androidFallbackItems[slot] != item.id;
      final player = pendingPlayer = native
          ? Player(
              platformPlayer: AndroidMultiViewPlayer(
                bufferPreset,
                stream,
                live: item.kind == ContentKind.live,
              ),
            )
          : (_createPlayer ?? _createDefaultPlayer)();
      if (!native) {
        ResourceCounters.incMediaKitPlayers();
        countedPlayer = true;
      }
      final videoController = native ? null : _createVideoController(player);
      session = _MultiViewSession(
        slot: slot,
        item: item,
        stream: stream,
        player: player,
        videoController: videoController,
      );
      _sessions[slot] = session;
      _listenForPlayback(session);
      if (native) _notify();

      if (player.platform is NativePlayer) {
        await applyMpvOptions(player.platform as NativePlayer, {
          if (item.kind == ContentKind.live) ...{
            ...kLiveMpvOptions,
            ...mpvBufferOptions(bufferPreset),
            'cache-pause-wait': mpvRebufferSeconds(bufferPreset).toString(),
          } else ...{
            'ytdl': 'no',
            'stream-lavf-o': kLiveMpvOptions['stream-lavf-o']!,
            'demuxer-lavf-o': kProviderMpvDemuxerOptions,
            'cache-on-disk': 'no',
            'demuxer-max-back-bytes': isLowRamDevice ? '8MiB' : '48MiB',
            'network-timeout': '15',
          },
          if (isLowRamDevice) 'hls-bitrate': '4000000',
          ...embeddedVideoOptionsForPlatform(),
        }).timeout(openTimeout);
      }
      if (!_isCurrent(slot, requestId) ||
          !identical(_sessions[slot], session)) {
        return const MultiViewOpenResult(MultiViewOpenStatus.cancelled);
      }

      final otherSlot = 1 - slot;
      final startsAudible =
          _audioSlot == slot ||
          (_audioSlot == null && _sessions[otherSlot] == null);
      await player.setVolume(startsAudible ? 100 : 0).timeout(openTimeout);
      if (!_isCurrent(slot, requestId) ||
          !identical(_sessions[slot], session)) {
        return const MultiViewOpenResult(MultiViewOpenStatus.cancelled);
      }

      _listenForCompletion(session);
      final playerOpen = _openPlayer(session, resumeFrom: resumeFrom);
      try {
        await playerOpen.timeout(openTimeout);
      } on TimeoutException {
        _holdOpeningUntil(playerOpen, slot, requestId);
        keepOpeningUntilResolve = true;
        rethrow;
      }
      if (session.failureStatus case final failure?) {
        return MultiViewOpenResult(failure, error: _errorMessage(failure));
      }
      if (!_isCurrent(slot, requestId) ||
          !identical(_sessions[slot], session)) {
        return const MultiViewOpenResult(MultiViewOpenStatus.cancelled);
      }
      if (startsAudible) _audioSlot = slot;
      _notify();
      return const MultiViewOpenResult(MultiViewOpenStatus.opened);
    } on TimeoutException {
      if (session != null) {
        await _failSession(slot, session, MultiViewOpenStatus.timeout);
      }
      return const MultiViewOpenResult(
        MultiViewOpenStatus.timeout,
        error: 'The channel took too long to open.',
      );
    } on ProviderRequestBlocked catch (error) {
      _rememberProviderRetry(slot, error);
      if (session != null) {
        await _failSession(slot, session, MultiViewOpenStatus.providerRefused);
      }
      return MultiViewOpenResult(
        MultiViewOpenStatus.providerRefused,
        error: error.toString(),
      );
    } on Object {
      if (session != null) {
        await _failSession(slot, session, MultiViewOpenStatus.failed);
      }
      return const MultiViewOpenResult(
        MultiViewOpenStatus.failed,
        error: 'The channel could not be opened.',
      );
    } finally {
      if (session == null && pendingPlayer != null) {
        await _disposeUntrackedPlayer(pendingPlayer, counted: countedPlayer);
      }
      if (session == null && reserved) {
        _providerStreamGate.release(_owners[slot]);
      }
      if (!keepOpeningUntilResolve &&
          _openingSlot == slot &&
          _openingRequestId == requestId) {
        _openingSlot = null;
        _openingRequestId = null;
        _notify();
      }
    }
  }

  /// Serializes audio handoff: mute every session before enabling one.
  Future<void> selectAudio(int slot) {
    _checkSlot(slot);
    if (_closed || _closingSlots.contains(slot) || _sessions[slot] == null) {
      return Future<void>.value();
    }
    final operation = _audioOperations.then((_) => _selectAudio(slot));
    _audioOperations = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> closeSlot(int slot) async {
    _checkSlot(slot);
    if (_closed) return;
    _requestIds[slot]++;
    _errors[slot] = null;
    _providerRetryAt[slot] = null;
    _resumeAt[slot] = null;
    final session = _sessions[slot];
    if (session == null) {
      if (!_closingSlots.contains(slot)) {
        _providerStreamGate.release(_owners[slot]);
      }
      _notify();
      return;
    }
    await _closeSession(slot, session, keepError: false);
  }

  /// Stops and disposes every owned session, also cancelling pending resolves.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _recoveryTimer?.cancel();
    _requestIds[0]++;
    _requestIds[1]++;
    _openingSlot = null;
    _openingRequestId = null;
    _audioSlot = null;
    final sessions = List<_MultiViewSession?>.of(_sessions);
    _sessions[0] = null;
    _sessions[1] = null;
    _errors[0] = null;
    _errors[1] = null;
    for (var slot = 0; slot < 2; slot++) {
      if (sessions[slot] == null && !_closingSlots.contains(slot)) {
        _providerStreamGate.release(_owners[slot]);
      }
    }
    _notify();
    final closing = List<Future<void>>.of(_closeOperations);
    await Future.wait([
      ...closing,
      for (final session in sessions)
        if (session != null) _disposeSession(session),
    ]);
  }

  /// Bounds the library's wait. An unfinished close still owns its transports.
  Future<bool> closeForLibraryReturn() async {
    try {
      await close().timeout(const Duration(seconds: 1));
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_closed) unawaited(close());
    super.dispose();
  }

  Future<void> _selectAudio(int slot) async {
    if (_closed) return;
    final target = _sessions[slot];
    if (target == null || _closingSlots.contains(slot)) return;
    if (_audioSlot == slot) return;
    try {
      for (final session in _sessions) {
        if (session != null) await session.player.setVolume(0);
      }
      if (_closed || !identical(_sessions[slot], target)) return;
      await target.player.setVolume(100);
      if (_closed || !identical(_sessions[slot], target)) return;
      _audioSlot = slot;
      _notify();
    } catch (_) {
      _audioSlot = null;
      _notify();
      rethrow;
    }
  }

  Future<void> _closeSession(
    int slot,
    _MultiViewSession session, {
    required bool keepError,
  }) {
    if (!identical(_sessions[slot], session)) return Future<void>.value();
    _closingSlots.add(slot);
    _closingCount++;
    _sessions[slot] = null;
    if (!keepError) _errors[slot] = null;
    final wasAudio = _audioSlot == slot;
    if (wasAudio) _audioSlot = null;
    if (session.videoController != null) _notify();
    final operation = _finishCloseSession(slot, session, wasAudio);
    _closeOperations.add(operation);
    unawaited(
      operation.then((_) {
        _closeOperations.remove(operation);
      }),
    );
    return operation;
  }

  Future<void> _finishCloseSession(
    int slot,
    _MultiViewSession session,
    bool wasAudio,
  ) async {
    try {
      await _audioOperations;
      await _disposeSession(session);
      final other = 1 - slot;
      if (wasAudio && !_closed && _sessions[other] != null) {
        try {
          await selectAudio(other);
        } catch (_) {
          // A failed volume handoff keeps the surviving stream muted.
        }
      }
    } finally {
      _closingSlots.remove(slot);
      _closingCount--;
      _notify();
    }
  }

  Future<void> _failSession(
    int slot,
    _MultiViewSession session,
    MultiViewOpenStatus status,
  ) async {
    if (session.failureStatus != null) return;
    session.failureStatus = status;
    if (identical(_sessions[slot], session)) {
      if (session.item.media != null &&
          status != MultiViewOpenStatus.ended &&
          session.player.state.position > Duration.zero) {
        _resumeAt[slot] = session.player.state.position;
      }
      DiagnosticsLog.instance.addAndPrint(
        'multiview',
        'pane=${slot + 1} playback stopped, status=${status.name}',
      );
      _errors[slot] = status;
      await _closeSession(slot, session, keepError: true);
    } else {
      await _disposeSession(session);
    }
  }

  void _listenForPlayback(_MultiViewSession session) {
    session.bufferingSubscription = session.player.stream.buffering
        .distinct()
        .listen((buffering) {
          if (!identical(_sessions[session.slot], session)) return;
          if (session.item.kind == ContentKind.live) {
            _watchLiveBuffer(session, buffering);
          }
          _notify();
        });
    if (session.item.kind == ContentKind.live) {
      session.positionSubscription = session.player.stream.position.listen((
        position,
      ) {
        final state = session.player.state;
        session.reconnectBudget.observe(
          nowMs: _now().millisecondsSinceEpoch,
          positionMs: position.inMilliseconds,
          healthy:
              state.playing &&
              !state.buffering &&
              !session.atEnd &&
              !session.recovering &&
              session.recoveryDue == null,
        );
      });
    }
    session.errorSubscription = session.player.stream.error.listen((message) {
      if (session.player.platform is AndroidMultiViewPlayer &&
          message == 'Unsupported Android video') {
        _androidFallbackItems[session.slot] = session.item.id;
      }
      // libmpv reports a bad audio packet or frame here and can keep decoding.
      if (message == 'Error decoding audio.') return;
      // libmpv reports a failed live seek as a pair of diagnostic messages.
      if (session.item.kind == ContentKind.live &&
          (message == 'Cannot seek in this stream.' ||
              message == "You can force it with '--force-seekable=yes'.")) {
        return;
      }
      final refusal =
          session.player.platform is AndroidMultiViewPlayer &&
              message == 'HTTP error 503'
          ? 503
          : providerHttpRefusalStatus(message);
      if (refusal == null &&
          session.item.kind == ContentKind.live &&
          _transportError.hasMatch(message)) {
        _onPlaybackEndSignal(
          session,
          true,
          reason: message.startsWith('Android') ? message : 'transport error',
        );
        return;
      }
      final status = refusal != null
          ? MultiViewOpenStatus.providerRefused
          : session.item.kind == ContentKind.live
          ? _streamEndStatus(session)
          : MultiViewOpenStatus.failed;
      if (refusal != null) {
        _recordProviderRefusal(session, refusal);
      } else {
        final detail = message.replaceAll(_playbackUrl, '[URL]');
        DiagnosticsLog.instance.addAndPrint(
          'multiview',
          'pane=${session.slot + 1} terminal player error: $detail',
        );
      }
      unawaited(_failSession(session.slot, session, status).catchError((_) {}));
    });
    session.logSubscription = session.player.stream.log.listen((entry) {
      if (entry.level != 'warn' && entry.level != 'error') return;
      final status = providerHttpRefusalStatus(entry.text);
      if (status == null) return;
      _recordProviderRefusal(session, status);
      unawaited(
        _failSession(
          session.slot,
          session,
          MultiViewOpenStatus.providerRefused,
        ).catchError((_) {}),
      );
    });
  }

  void _listenForCompletion(_MultiViewSession session) {
    session.completedSubscription = session.player.stream.completed.listen((
      completed,
    ) {
      _onPlaybackEndSignal(session, completed, reason: 'completed');
    });
  }

  void _onPlaybackEndSignal(
    _MultiViewSession session,
    bool completed, {
    required String reason,
  }) {
    if (session.preparingRecovery || session.atEnd == completed) return;
    session.atEnd = completed;
    if (completed) {
      unawaited(_onPlaybackEnd(session, reason: reason).catchError((_) {}));
    }
  }

  MultiViewOpenStatus _streamEndStatus(_MultiViewSession session) =>
      session.lastRecoveryAt != null ||
          session.player.state.position > Duration.zero
      ? MultiViewOpenStatus.interrupted
      : MultiViewOpenStatus.failed;

  Future<void> _onPlaybackEnd(
    _MultiViewSession session, {
    required String reason,
  }) async {
    final slot = session.slot;
    if (_closed ||
        !identical(_sessions[slot], session) ||
        session.failureStatus != null) {
      return;
    }

    if (session.item.kind == ContentKind.live) {
      _queueRecovery(session, reason, _endedRecoveryDelay);
    } else {
      await _failSession(
        slot,
        session,
        _streamEndStatus(session) == MultiViewOpenStatus.failed
            ? MultiViewOpenStatus.failed
            : MultiViewOpenStatus.ended,
      );
    }
  }

  void _watchLiveBuffer(_MultiViewSession session, bool buffering) {
    session.stallTimer?.cancel();
    if (session.preparingRecovery) return;
    if (!buffering) {
      if (session.recoveryReason == 'buffering') session.recoveryDue = null;
      return;
    }
    session.reconnectBudget.interrupt();
    if (session.recoveryDue != null || session.atEnd) return;
    session.stallTimer = Timer(
      const Duration(milliseconds: kReconnectStallMs),
      () => _queueRecovery(session, 'buffering', Duration.zero),
    );
  }

  void _queueRecovery(
    _MultiViewSession session,
    String reason,
    Duration delay,
  ) {
    if (_closed ||
        !identical(_sessions[session.slot], session) ||
        session.failureStatus != null ||
        session.recoveryDue != null) {
      return;
    }
    session.stallTimer?.cancel();
    session.reconnectBudget.interrupt();
    session.recoveryReason = reason;
    session.recoveryDue = _now().add(
      session.reconnectBudget.canRetry ? delay : restartCooldown,
    );
    _notify();
  }

  void _scheduleRecovery() {
    _recoveryTimer?.cancel();
    if (_closed || opening || _closingCount > 0) return;
    DateTime? next;
    _MultiViewSession? candidate;
    for (final session in _sessions.whereType<_MultiViewSession>()) {
      var due = session.recoveryDue;
      if (due == null) continue;
      for (final limit in [
        _lastOpenAt[session.slot]?.add(openCooldown),
        _lastRecoveryRequestAt?.add(openCooldown),
        session.lastRecoveryAt?.add(
          Duration(
            milliseconds: reconnectMinGapMs(
              priorAttempts: session.reconnectBudget.attempts,
              force: false,
            ),
          ),
        ),
      ]) {
        if (limit != null && limit.isAfter(due!)) due = limit;
      }
      if (next == null || due!.isBefore(next)) {
        next = due;
        candidate = session;
      }
    }
    if (next == null || candidate == null) return;
    final session = candidate;
    _recoveryTimer = Timer(
      next.difference(_now()),
      () => unawaited(_recoverLive(session)),
    );
  }

  Future<void> _recoverLive(_MultiViewSession session) async {
    final slot = session.slot;
    if (_closed ||
        opening ||
        _closingCount > 0 ||
        !identical(_sessions[slot], session) ||
        session.recoveryDue == null) {
      return;
    }
    final reason = session.recoveryReason!;
    session.recoveryDue = null;
    final rapidAttempt = session.reconnectBudget.recordAttempt();
    final now = _now();
    session.lastRecoveryAt = now;
    _lastRecoveryRequestAt = now;
    session.recovering = true;
    session.preparingRecovery = true;
    final requestId = ++_requestIds[slot];
    var pendingTimeout = false;
    var stopped = false;
    _openingSlot = slot;
    _openingRequestId = requestId;
    _lastOpenAt[slot] = now;
    _notify();
    Future<T> wait<T>(Future<T> operation) async {
      try {
        return await operation.timeout(openTimeout);
      } on TimeoutException {
        _holdOpeningUntil(operation, slot, requestId);
        pendingTimeout = true;
        rethrow;
      }
    }

    try {
      _checkProviderCooldown(session.stream);
      if (!await hasActiveAccess()) {
        await _failSession(slot, session, MultiViewOpenStatus.accessDenied);
        return;
      }
      if (!_isCurrent(slot, requestId)) return;
      DiagnosticsLog.instance.addAndPrint(
        'multiview',
        'pane=${slot + 1} live recovery '
            '${rapidAttempt ? 'attempt=${session.reconnectBudget.attempts}' : 'after cooldown'} kind=$reason',
      );
      await wait(session.player.stop());
      stopped = true;
      if (!_isCurrent(slot, requestId)) return;
      _lastRecoveryRequestAt = _now();
      final stream = await wait(_resolve(session.item.channel!));
      if (!_isCurrent(slot, requestId)) return;
      _checkProviderCooldown(stream);
      _providerStreamGate.reserve(
        stream,
        owner: _owners[slot],
        allowLimitExceeded: true,
      );
      session.stream = stream;
      if (session.player.platform case final AndroidMultiViewPlayer native) {
        native.source = stream;
      }
      session.atEnd = false;
      session.preparingRecovery = false;
      session.lastRecoveryAt = _lastRecoveryRequestAt = _now();
      await wait(_openPlayer(session));
      if (identical(_sessions[slot], session) &&
          session.player.state.buffering) {
        _watchLiveBuffer(session, true);
      }
    } on ProviderRequestBlocked catch (error) {
      _rememberProviderRetry(slot, error);
      await _failSession(slot, session, MultiViewOpenStatus.providerRefused);
    } on Object catch (error) {
      if (!identical(_sessions[slot], session)) return;
      final refusal = providerHttpRefusalStatus(error);
      if (refusal != null) {
        _recordProviderRefusal(session, refusal);
        await _failSession(slot, session, MultiViewOpenStatus.providerRefused);
      } else if (pendingTimeout || !stopped) {
        await _failSession(slot, session, MultiViewOpenStatus.interrupted);
      } else {
        _queueRecovery(session, 'reload failed', Duration.zero);
      }
    } finally {
      session.recovering = false;
      session.preparingRecovery = false;
      if (!pendingTimeout &&
          _openingSlot == slot &&
          _openingRequestId == requestId) {
        _openingSlot = null;
        _openingRequestId = null;
        _notify();
      }
    }
  }

  void _checkProviderCooldown(StreamInfo stream) {
    final uri = Uri.tryParse(stream.url);
    if (uri != null && uri.host.isNotEmpty) {
      ProviderRequestGate.instance.check(uri);
    }
  }

  Future<void> _openPlayer(_MultiViewSession session, {Duration? resumeFrom}) =>
      session.player.open(
        Media(
          session.stream.url,
          httpHeaders: session.stream.headers.isEmpty
              ? null
              : session.stream.headers,
          start: resumeFrom != null && resumeFrom > Duration.zero
              ? resumeFrom
              : null,
        ),
      );

  void _recordProviderRefusal(_MultiViewSession session, int status) {
    final uri = Uri.tryParse(session.stream.url);
    if (uri != null && uri.host.isNotEmpty) {
      ProviderRequestGate.instance.recordResponse(uri, status);
      if (status == HttpStatus.tooManyRequests ||
          status == HttpStatus.serviceUnavailable) {
        try {
          ProviderRequestGate.instance.check(uri);
        } on ProviderRequestBlocked catch (error) {
          _rememberProviderRetry(session.slot, error);
        }
      }
    }
  }

  void _rememberProviderRetry(int slot, ProviderRequestBlocked error) {
    if (error.status == HttpStatus.tooManyRequests ||
        error.status == HttpStatus.serviceUnavailable) {
      _providerRetryAt[slot] = error.retryAt;
    }
  }

  Future<void> _disposeSession(_MultiViewSession session) {
    final current = session.disposal;
    if (current != null) return current;
    return session.disposal = _performDisposeSession(session);
  }

  Future<void> _performDisposeSession(_MultiViewSession session) async {
    session.stallTimer?.cancel();
    try {
      try {
        await session.errorSubscription?.cancel();
      } catch (_) {
        // Continue closing the engine even if a listener cannot cancel.
      }
      try {
        await session.positionSubscription?.cancel();
      } catch (_) {
        // Continue closing the engine even if a listener cannot cancel.
      }
      try {
        await session.completedSubscription?.cancel();
      } catch (_) {
        // Continue closing the engine even if a listener cannot cancel.
      }
      try {
        await session.bufferingSubscription?.cancel();
      } catch (_) {
        // Continue closing the engine even if a listener cannot cancel.
      }
      try {
        await session.logSubscription?.cancel();
      } catch (_) {
        // Continue closing the engine even if a listener cannot cancel.
      }
      try {
        await session.player.stop();
      } catch (_) {
        // Disposal still releases the player and its provider reservation.
      }
      try {
        await session.player.dispose();
      } catch (_) {
        // A failed native dispose must not leak the quota reservation.
      }
    } finally {
      if (session.videoController != null)
        ResourceCounters.decMediaKitPlayers();
      _providerStreamGate.release(_owners[session.slot]);
    }
  }

  Future<void> _disposeUntrackedPlayer(
    Player player, {
    required bool counted,
  }) async {
    try {
      try {
        await player.stop();
      } catch (_) {
        // Still attempt final disposal after a stop failure.
      }
      try {
        await player.dispose();
      } catch (_) {
        // The player is no longer reachable after its failed construction.
      }
    } finally {
      if (counted) ResourceCounters.decMediaKitPlayers();
    }
  }

  void _holdOpeningUntil<T>(Future<T> operation, int slot, int requestId) {
    _requestIds[slot]++;
    unawaited(
      operation
          .then<void>((_) {}, onError: (Object _, StackTrace _) {})
          .whenComplete(() {
            if (_openingSlot == slot && _openingRequestId == requestId) {
              _openingSlot = null;
              _openingRequestId = null;
              _notify();
            }
          }),
    );
  }

  bool _isCurrent(int slot, int requestId) =>
      !_closed && !_disposed && _requestIds[slot] == requestId;

  _MultiViewSession? _sessionAt(int slot) {
    _checkSlot(slot);
    return _sessions[slot];
  }

  void _checkSlot(int slot) {
    if (slot != 0 && slot != 1) {
      throw RangeError.range(slot, 0, 1, 'slot');
    }
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
    _scheduleRecovery();
  }

  String _errorMessage(MultiViewOpenStatus status) => switch (status) {
    MultiViewOpenStatus.providerRefused => 'The provider refused this stream.',
    MultiViewOpenStatus.timeout => 'The channel took too long to open.',
    MultiViewOpenStatus.interrupted => 'The live stream was interrupted.',
    MultiViewOpenStatus.ended => 'Playback ended.',
    MultiViewOpenStatus.accessDenied => 'Supporter access is required.',
    _ => 'The channel could not be opened.',
  };

  static Player _createDefaultPlayer() => PlaybackBackend.createPlayer(
    configuration: PlayerConfiguration(
      bufferSize: (isLowRamDevice ? 16 : 32) * 1024 * 1024,
      logLevel: MPVLogLevel.warn,
      iosManageAudioSession: false,
    ),
  );

  // The Android default uses software on emulators and keeps hardware fallback.
  static VideoController _createDefaultVideoController(Player player) =>
      VideoController(player);

  static Widget _buildDefaultVideo(
    Player player,
    VideoController controller, {
    required BoxFit fit,
  }) =>
      PlaybackBackend.buildVideo(player, fit: fit) ??
      Video(controller: controller, controls: NoVideoControls, fit: fit);
}

class _MultiViewSession {
  _MultiViewSession({
    required this.slot,
    required this.item,
    required this.stream,
    required this.player,
    required this.videoController,
  });

  final int slot;
  final MultiViewItem item;
  StreamInfo stream;
  final Player player;
  final VideoController? videoController;
  StreamSubscription<String>? errorSubscription;
  StreamSubscription<bool>? completedSubscription;
  StreamSubscription<bool>? bufferingSubscription;
  StreamSubscription<Duration>? positionSubscription;
  StreamSubscription<PlayerLog>? logSubscription;
  bool atEnd = false;
  bool recovering = false;
  bool preparingRecovery = false;
  final reconnectBudget = LiveReconnectBudget();
  Timer? stallTimer;
  DateTime? recoveryDue;
  String? recoveryReason;
  DateTime? lastRecoveryAt;
  MultiViewOpenStatus? failureStatus;
  Future<void>? disposal;
}
