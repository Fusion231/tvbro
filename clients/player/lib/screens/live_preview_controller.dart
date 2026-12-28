import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show Factory, visibleForTesting;
import 'package:flutter/gestures.dart' show OneSequenceGestureRecognizer;
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../data/diagnostics_log.dart';
import '../data/library_repository.dart';
import '../data/net.dart';
import '../data/provider_stream_gate.dart';
import '../l10n/app_localizations.dart';
import '../player/channel_owner.dart';
import '../player/buffer_preset.dart';
import '../player/mpv_options.dart';
import '../player/mpv_http_response.dart';
import '../player/playback_backend.dart';
import '../player/playback_error.dart';
import '../player/playback_preferences.dart';
import '../player/player_screen.dart'
    show
        IosAudioSessionClaim,
        IosAudioSessionClient,
        LiveReconnectBudget,
        checkPlaybackProviderRequest,
        playbackProviderRejectionStatus,
        recordPlaybackProviderRejection,
        reconnectMinGapMs;
import '../player/resource_counters.dart';
import '../sources/source.dart';

/// Whether a `completed: true` from the embedded preview engine is *this*
/// controller's to recover from.
///
/// Pulled out of [LivePreviewController] and made pure so the case that matters
/// can be pinned without a libmpv engine (which is unavailable on a Windows dev
/// box, and skips 22 of 23 tests in `channel_list_focus_test.dart` when it is —
/// see docs/development.md).
///
/// [adoptedByFullscreen] is the one that was missing. On the embedded seamless
/// handoff the fullscreen route is built with `existingPlayer: _preview.player`
/// — one engine, two watchdogs — so a single clean live EOF ran both
/// recoveries: `PlayerScreen._reconnectLive` re-resolved and reopened the
/// player, and this one re-resolved and reopened it again, finishing with
/// `setVolume(muted ? 0 : 100)` against the *preview's* remembered mute. Any
/// hover-started (muted) preview therefore came back from a reconnect silent,
/// with the mute button reading muted — and a single-connection provider saw
/// two overlapping `create_link` calls where one reconnect was intended.
bool previewOwnsEofRecovery({
  required bool completed,
  required bool disposed,
  required bool nativeActive,
  required bool pausedByApp,
  required bool adoptedByFullscreen,
  required bool loading,
  required String? previewChannelId,
  required String? activeChannelId,
}) {
  // media_kit reports `completed: false` too (a stop, a fresh open); only the
  // rising edge is an EOF.
  if (!completed) return false;
  // Not ours to answer: no controller left, the native shared engine is
  // playing (Android reconnects in Kotlin), or the app paused us around a
  // handoff and this EOF is a consequence of that.
  if (disposed || nativeActive || pausedByApp) return false;
  // Fullscreen is driving this very player and carries its own live watchdog.
  if (adoptedByFullscreen) return false;
  // Not (or no longer) previewing this channel — including mid-`start()`
  // resolves, where `loading` is true — so there is nothing to recover.
  if (activeChannelId == null || previewChannelId != activeChannelId) {
    return false;
  }
  return !loading;
}

/// media_kit starts with video disabled until a VideoController is ready.
/// Attach it before opening a stream, even while the preview widget is loading.
/// A custom backend owns its output initialization and needs no VideoController.
@visibleForTesting
Future<bool> openEmbeddedPreview({
  required VideoController? controller,
  required bool Function() isCurrent,
  required Future<void> Function() open,
}) async {
  // VideoController initializes after a frame; registering its callback alone
  // does not schedule one when the provider resolve finished between frames.
  WidgetsBinding.instance.ensureVisualUpdate();
  if (controller != null) {
    await controller.platform.future.timeout(const Duration(seconds: 10));
  }
  if (!isCurrent()) return false;
  await open();
  return isCurrent();
}

/// Owns the live split-pane/phone **preview** player and its state — which
/// channel is previewing, its resolved [StreamInfo], and loading/error — as a
/// [ChangeNotifier] so the screen rebuilds via a listener.
///
/// Two playback paths, chosen per channel:
///
/// - **Android (default)**: the *shared native ExoPlayer engine* (Kotlin
///   `SharedEngine`), rendering into a platform view. This is what makes the
///   preview → fullscreen handoff seamless: the fullscreen Activity *adopts*
///   the running engine (only the video surface moves — audio, decoder and
///   buffer carry over) instead of reloading the stream, and it's also the
///   cheapest decode path for weak TV boxes (MediaCodec straight into a
///   `SurfaceView` the system compositor consumes directly — no mpv, and no GL
///   texture copy; see [_NativePreviewView] for why that surface type is
///   load-bearing rather than incidental).
/// - **Fallback / other platforms**: the embedded media_kit [Player] +
///   [VideoController] texture. On Android this covers streams the native
///   engine can't decode (chiefly Dolby Vision P5 on non-DV hardware — mpv
///   software-reshapes those), remembered per channel in
///   [_nativeUnsupportedIds].
///
/// Fullscreen playback, the phone preview sheet, and focus handling stay in
/// the screen (they need navigation/context/focus); they drive the preview
/// through [start]/[stop]/[pause]/[play] and read these fields.
class LivePreviewController extends ChangeNotifier {
  final LibraryRepository repo;
  Object _providerStreamOwner = Object();
  Object get providerStreamOwner => _providerStreamOwner;
  Future<void>? _pendingTeardown;

  /// Surfaces a preview-resolution failure (the screen shows a snackbar).
  final void Function(String message)? onError;
  final Future<bool> Function(ProviderStreamLimitReached limit)? onStreamLimit;
  String? _approvedProviderAccountId;

  LivePreviewController({required this.repo, this.onError, this.onStreamLimit}) {
    if (Platform.isAndroid) {
      // Last-created controller wins the channel — there's one live preview at
      // a time, and a new source's screen replaces the old controller.
      _previewToken = _previewOwner.claim(_handleNativeCall);
    }
  }

  static const MethodChannel _nativeChannel = MethodChannel(
    'iptvs/native_preview',
  );
  // Arbitrates the static channel's handler across successive controllers
  // (a new source's screen replacing the old one) so a superseded
  // controller's dispose can never clear a newer controller's handler. See
  // [ChannelHandlerOwner].
  static final ChannelHandlerOwner _previewOwner = ChannelHandlerOwner(
    _nativeChannel,
  );
  int? _previewToken;

  /// The preview's claim on the process-wide iOS audio session.
  ///
  /// The preview is always the embedded media_kit/libmpv engine on iOS (the
  /// shared-engine native path is Android-only), and since
  /// `iosManageAudioSession: false` mpv no longer activates `AVAudioSession`
  /// itself — so without this claim the preview is simply **silent**.
  ///
  /// Its release discipline is deliberately *stricter* than the fullscreen
  /// player's: [stop] and [dispose] release it, and because the app-pause
  /// lifecycle observer in `channel_list_screen.dart` stops the preview, the
  /// pause release rides that existing path rather than a second observer. That
  /// asymmetry — preview releases on `AppLifecycleState.paused`, `PlayerScreen`
  /// does not — is the load-bearing half of `UIBackgroundModes = [audio]`: the
  /// fullscreen player *should* keep playing behind the launcher, a muted
  /// preview must not keep decoding and holding a (single-connection) provider
  /// connection. See docs/ios.md "Other work required".
  ///
  /// Uses its own client id, so it can coexist with the fullscreen player's
  /// claim through an adopted handoff without either one deactivating the
  /// session under the other. No-op off iOS.
  final IosAudioSessionClaim _audioSession = IosAudioSessionClaim(
    IosAudioSessionClient.livePreview,
  );

  /// Channels whose video the native engine can't decode (e.g. Dolby Vision
  /// P5 on non-DV hardware) — they preview via media_kit for this session.
  ///
  /// Keyed by `(sourceId, channelId)` rather than the channel id alone. The
  /// cross-source Favorites view can preview two providers' channels that
  /// happen to share an id — the very case `GlobalFavoriteChannel.globalId`
  /// exists for — and an id-keyed memo would push a perfectly decodable channel
  /// onto the fallback path because an unrelated one elsewhere failed.
  final Set<(String, String)> _nativeUnsupportedIds = <(String, String)>{};

  /// True while the native shared engine (not media_kit) owns the preview.
  bool nativeActive = false;

  /// Current mute state (native volume isn't readable back, so track it here).
  bool muted = true;

  bool get isMuted => muted;

  Player? _player;
  Player get player => _player ??= _createPlayer();

  /// True once the embedded media_kit player exists (it's created lazily, and
  /// never at all while the native path serves every preview).
  bool get hasEmbeddedPlayer => _player != null;

  VideoController? _controller;
  // Force hardware decode for the preview via the controller config — the only
  // place `hwdec` sticks (media_kit sets it at controller creation, overriding
  // setProperty). On a weak TV box the default `auto-safe` silently drops to
  // software decode, playing 4K HEVC in slow-motion at ~100% CPU. Android-only;
  // other platforms keep media_kit's default.
  VideoController? get controller {
    final currentPlayer = player;
    if (PlaybackBackend.usesCustomSurface(currentPlayer)) return null;
    return _controller ??= VideoController(
      currentPlayer,
      configuration: Platform.isAndroid
          ? const VideoControllerConfiguration(hwdec: kAndroidPreviewHwdec)
          : const VideoControllerConfiguration(),
    );
  }

  StreamSubscription<VideoParams>? _hwdecProbe;
  Future<MpvHttpResponseMonitor?>? _httpResponsesReady;
  MpvHttpResponseMonitor? _httpResponses;
  Object? _httpAttachment;
  bool _loggedHwdec = false;

  Player _createPlayer() {
    final player = PlaybackBackend.createPlayer(
      configuration: const PlayerConfiguration(
        logLevel: MPVLogLevel.warn,
        // iOS: mpv's `ao_audiounit` driver unconditionally calls
        // `AVAudioSession.setActive:` on init/dispose, and the session is
        // process-wide — a preview engine starting or stopping would clobber
        // the fullscreen AVPlayer engine's background audio and lock-screen
        // controls. The upstream opt-out **defaults to true**, so it has to be
        // set at both PlayerConfiguration sites (here and
        // `_PlayerScreenState._createPlayer`); missing either reintroduces the
        // bug the media_kit git pin exists to fix. Inert off iOS.
        iosManageAudioSession: false,
      ),
    );
    ResourceCounters.incMediaKitPlayers();
    // Unlike the fullscreen player, previews never get a native HDR/HWND surface —
    // they're always the embedded (texture) path. Apply the same live-stream
    // network/demuxer tuning + tone-map-to-SDR options the fullscreen embedded
    // fallback uses. (Hardware decode is set separately on the VideoController
    // config above — that's the one place `hwdec` isn't overridden.)
    final platform = player.platform;
    if (platform is NativePlayer) {
      unawaited(
        applyMpvOptions(platform, {
          ...kLiveMpvOptions,
          ...mpvBufferOptions(_bufferPreset),
          ...embeddedVideoOptionsForPlatform(),
        }),
      );
      // Log the decoder mpv actually engaged once frames start flowing, so the
      // exportable diagnostics confirm hardware decode (not a silent software
      // fallback) on the low-power TV boxes where this matters.
      _hwdecProbe = player.stream.videoParams.listen((_) {
        if (_loggedHwdec) return;
        unawaited(_logPreviewHwdec(platform));
      });
    }
    // media_kit maps mpv's `eof-reached` to `completed: true` — a clean
    // server-side EOF, distinct from a player error. Nothing else here
    // recovers from it (the fullscreen watchdogs are per-PlayerScreen, not
    // preview-owned), so the preview would otherwise sit dead until an
    // unrelated selection change. See [_handleCompleted].
    _completedSub = player.stream.completed.listen(_handleCompleted);
    _positionSub = player.stream.position.listen((position) {
      _reconnectBudget.observe(
        nowMs: DateTime.now().millisecondsSinceEpoch,
        positionMs: position.inMilliseconds,
        healthy: !loading &&
            !_pausedByApp &&
            !adoptedByFullscreen &&
            player.state.playing &&
            !player.state.buffering,
      );
    });
    void handleProviderError(String message) {
      final status = playbackProviderRejectionStatus(message);
      if (status == null || _disposed || adoptedByFullscreen || _reconnectBudget.blocked) return;
      recordPlaybackProviderRejection(_openingStreamUrl ?? stream?.url, status);
      _reconnectBudget.reject();
      _restartTimer?.cancel();
      _set(() {
        loading = false;
        error = playbackErrorMessage('HTTP $status');
      });
      final owner = providerStreamOwner;
      unawaited(player.stop().whenComplete(() {
        ProviderStreamGate.instance.release(owner);
      }));
    }
    _errorSub = player.stream.error.listen((message) {
      handleProviderError(message);
      if (_disposed || adoptedByFullscreen || _reconnectBudget.blocked) return;
      if (!loading && isProviderConnectionError(message)) {
        _handleCompleted(true, reason: 'error');
        return;
      }
      _reconnectBudget.reject();
      _restartTimer?.cancel();
      _set(() {
        loading = false;
        error = playbackErrorMessage(message);
      });
      final owner = providerStreamOwner;
      unawaited(player.stop().whenComplete(() {
        ProviderStreamGate.instance.release(owner);
      }));
    });
    _logSub = player.stream.log.listen((entry) {
      if (entry.level == 'warn' || entry.level == 'error') {
        handleProviderError(entry.text);
      }
    });
    if (platform is NativePlayer) {
      final attachment = _httpAttachment = Object();
      _httpResponsesReady = MpvHttpResponseMonitor.attach(
        platform,
        onRefusal: (status) => handleProviderError('HTTP $status'),
      );
      unawaited(
        _httpResponsesReady!.then((monitor) {
          if (_disposed || !identical(_httpAttachment, attachment)) {
            monitor?.dispose();
          } else {
            _httpResponses = monitor;
          }
        }),
      );
    }
    return player;
  }

  /// Recovers from a clean EOF on the embedded preview player by re-starting
  /// the same channel (never a different one — the preview only ever plays
  /// what the user explicitly chose). Re-resolves rather than reopening the
  /// stale URL: provider tokens (Stalker `create_link`) are single-use.
  /// Rate-limited and capped by the shared reconnect min-gap policy so a
  /// stream stuck bouncing at EOF doesn't loop forever.
  void _handleCompleted(
    bool completed, {
    bool nativeRecovery = false,
    String reason = 'eof',
  }) {
    final channel = _activeChannel;
    if (!previewOwnsEofRecovery(
      completed: completed,
      disposed: _disposed,
      nativeActive: nativeActive && !nativeRecovery,
      pausedByApp: _pausedByApp,
      adoptedByFullscreen: adoptedByFullscreen,
      loading: loading,
      previewChannelId: channelId,
      activeChannelId: channel?.id,
    )) {
      return;
    }
    // Non-null by the guard: it refuses a null `activeChannelId`.
    final active = channel!;
    _reconnectBudget.interrupt();
    if (_reconnectBudget.blocked) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!_reconnectBudget.canRetry) {
      _reconnectBudget.reject();
      DiagnosticsLog.instance.add(
        'library',
        'preview eof giving up channel=${active.name} '
            'attempts=$_eofRestartAttempts',
      );
      _set(() {
        loading = false;
        error = lostPlaybackConnectionMessage();
      });
      return;
    }
    final minGap = reconnectMinGapMs(
      priorAttempts: _eofRestartAttempts,
      force: false,
    );
    if (_lastEofRestartMs != 0 && now - _lastEofRestartMs < minGap) {
      // EOF/errors are edges, so preserve the retry until the backoff expires.
      // A new selection or stop invalidates this one scheduled retry.
      if (_restartTimer?.isActive ?? false) return;
      final requestId = _requestId;
      _restartTimer = Timer(
        Duration(milliseconds: minGap - (now - _lastEofRestartMs)),
        () {
          if (!_disposed && requestId == _requestId) {
            _handleCompleted(
              true,
              nativeRecovery: nativeRecovery,
              reason: reason,
            );
          }
        },
      );
      return;
    }
    if (!_reconnectBudget.recordAttempt()) return;
    _lastEofRestartMs = now;
    DiagnosticsLog.instance.add(
      'library',
      'preview $reason restart channel=${active.name} '
          'attempt=$_eofRestartAttempts',
    );
    // Through the same repository the preview was started with — an EOF on a
    // cross-source favorite must re-resolve against its own provider.
    // …and on the same buffering. A restart that fell back to the default
    // would quietly undo the user's choice on exactly the unstable stream they
    // chose it for.
    final pending = _start(
      active,
      muted: muted,
      from: _activeRepo,
      automaticRecovery: true,
    );
    _pendingStart = pending;
    unawaited(pending);
  }

  /// Pushes the current preset's mpv properties onto an already-built player.
  ///
  /// A no-op before the player exists — [_createPlayer] applies them itself for
  /// the first one — and non-fatal, since a rejected property is a degraded
  /// buffer rather than a reason to lose the preview.
  Future<void> _applyBufferOptions() async {
    final existing = _player;
    if (existing == null) return;
    final platform = existing.platform;
    if (platform is! NativePlayer) return;
    await applyMpvOptions(
      platform,
      mpvBufferOptions(_bufferPreset),
      onWarn: (message) => DiagnosticsLog.instance.add('player', message),
    );
  }

  Future<void> _logPreviewHwdec(NativePlayer platform) async {
    if (_loggedHwdec) return;
    try {
      final hwdec = (await platform.getProperty('hwdec-current')).trim();
      // Decoder not up yet, or a software fallback — nothing to log.
      if (hwdec.isEmpty || hwdec == 'no') return;
      _loggedHwdec = true;
      unawaited(_hwdecProbe?.cancel());
      _hwdecProbe = null;
      DiagnosticsLog.instance.add('library', 'preview active hwdec=$hwdec');
    } catch (_) {
      // Property unavailable on this build — leave the probe running.
    }
  }

  /// Channel currently selected for preview (may still be loading), or null.
  String? channelId;
  StreamInfo? stream;
  bool loading = false;
  String? error;

  int _requestId = 0;
  bool _disposed = false;

  /// The channel [start] most recently targeted — kept so a clean server-side
  /// EOF can restart the *same* channel (never any other; "preview is
  /// deliberate and locked"). Cleared by [stop]/[discardPlayer] so an
  /// app-initiated stop never triggers a restart.
  Channel? _activeChannel;

  /// The repository [start] most recently resolved through — the active
  /// source's, or the owning source's for a cross-source favorite.
  ///
  /// Kept so an EOF restart re-resolves against the *same* provider, and so
  /// [isPreviewing] can answer for a channel id that exists in more than one
  /// list.
  LibraryRepository? _activeRepo;

  /// The source id the preview currently belongs to.
  String get previewSourceId => (_activeRepo ?? repo).source.id;

  /// Whether the preview is showing (or loading) this channel **of this
  /// source**.
  ///
  /// Channel ids are unique only *within* a provider, so every "is this the
  /// previewing channel?" question has to carry the source id. Asking by id
  /// alone was sound while the preview was guaranteed to be the active
  /// source's; the cross-source Favorites view breaks that guarantee, and the
  /// failure it produces is the worst kind — going fullscreen on provider B's
  /// channel using the stream resolved from provider A.
  bool isPreviewing(String sourceId, String channelId) =>
      this.channelId == channelId && previewSourceId == sourceId;

  Future<PlaybackPreferences?>? _prefetchedPlaybackPreferences;

  /// The adopted player can reuse this read once, for this exact channel.
  Future<PlaybackPreferences?>? takePlaybackPreferences(
    String sourceId,
    String contentId,
  ) {
    final id = _activeChannel?.id;
    if (!nativeActive ||
        stream == null ||
        id == null ||
        !isPreviewing(sourceId, id) ||
        contentId != 'live:$id') {
      return null;
    }
    final prefetched = _prefetchedPlaybackPreferences;
    _prefetchedPlaybackPreferences = null;
    return prefetched;
  }

  void _prefetchPlaybackPreferences() {
    final id = _activeChannel?.id;
    if (id == null) return;
    _prefetchedPlaybackPreferences = PlaybackPreferencesStore()
        .read(previewSourceId, 'live:$id')
        .then<PlaybackPreferences?>(
          (value) => value,
          onError: (Object _) => null,
        );
  }

  /// True while the app (not a genuine EOF) has paused the preview around a
  /// fullscreen handoff — an EOF landing in this window is ignored.
  bool _pausedByApp = false;

  /// True while a fullscreen `PlayerScreen` is driving **this controller's own
  /// media_kit [player]** (the embedded seamless handoff — Windows SDR, Linux
  /// SDR/X11, iOS mpv — where the route is built with
  /// `existingPlayer: _preview.player`).
  ///
  /// The engine is shared, so every stream this controller listens to is also
  /// the fullscreen player's, and both sides carry a live-EOF watchdog. Left
  /// ungated, one clean server-side EOF fired *two* recoveries on one player:
  /// `PlayerScreen._reconnectLive` re-resolved and reopened it, and
  /// [_handleCompleted] re-resolved and reopened it again — then finished with
  /// `setVolume(muted ? 0 : 100)` against the *preview's* remembered mute, which
  /// is true for any desktop hover-started preview. The stream came back
  /// silent, the mute button read muted, and a single-connection provider saw
  /// two overlapping `create_link` calls for one reconnect.
  ///
  /// Set by `channel_list_screen._openLivePlayer` around the push, and cleared
  /// the moment the route pops (including the failure path), because the
  /// preview owns its own recovery again as soon as fullscreen lets go.
  bool adoptedByFullscreen = false;

  /// Native previews do not publish position progress: their budget only
  /// resets on an explicit start/new channel, never merely after a timer.
  final _reconnectBudget = LiveReconnectBudget();
  String? _openingStreamUrl;
  int get _eofRestartAttempts => _reconnectBudget.attempts;
  int _lastEofRestartMs = 0;
  Timer? _restartTimer;

  StreamSubscription<bool>? _completedSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<PlayerLog>? _logSub;

  void _set(VoidCallback fn) {
    if (_disposed) return;
    fn();
    notifyListeners();
  }

  bool _useNative(String sourceId, Channel channel) =>
      Platform.isAndroid &&
      !_nativeUnsupportedIds.contains((sourceId, channel.id));

  /// The most recent [start], so a caller that arrives mid-resolve can wait for
  /// it instead of starting a competing one. Already-completed (or never
  /// started) resolves make this a no-op future.
  ///
  /// This exists for the second OK press on a channel whose preview is still
  /// resolving: the channel list waits here and then goes fullscreen, rather
  /// than restarting the preview (which superseded the in-flight `create_link`
  /// with a second one and reloaded the shared engine — see
  /// [ChannelPlayAction.awaitPreviewThenOpen] in `channel_list_screen.dart`).
  /// It deliberately reports *completion*, not success: the caller re-reads
  /// [channelId]/[stream] afterwards, because the resolve it waited on may have
  /// failed or been superseded.
  Future<void> get pendingStart => _pendingStart ?? Future<void>.value();
  Future<void>? _pendingStart;

  /// Buffering preset of the source that owns the previewing channel.
  ///
  /// Set per [start] rather than at construction because a cross-source
  /// favorite previews through its *owning* source's repository, and must
  /// preview with that source's buffering too. Read by both preview paths: the
  /// media_kit player's mpv options, and the Android native engine's
  /// `LoadControl`.
  BufferPreset _bufferPreset = BufferPreset.normal;

  /// Resolve [channel] and open it in the preview player. [muted] is true for
  /// desktop auto-previews (mouse-hover style) and false for deliberate ones
  /// (OK / long-press). Superseded by a newer call via a request id.
  ///
  /// [from] is the repository to resolve through, for a channel this controller
  /// doesn't own: a cross-source favorite belongs to another provider, and
  /// resolving it against [repo] would spend the *active* source's single-use
  /// `create_link` on a channel id that means something else there. Null means
  /// the active source, which is every ordinary preview.
  Future<void> start(
    Channel channel, {
    bool muted = true,
    LibraryRepository? from,
    // **Required on purpose.** A default would silently reset the source's
    // choice to normal at any call site that forgot it — and the ones that
    // matter most are the restarts (returning from fullscreen, an EOF
    // re-arm), where a preview that came back on the wrong buffering would be
    // invisible until someone read a diagnostics export. Making it required
    // moves that from a runtime surprise to a compile error.
    required BufferPreset bufferPreset,
  }) {
    // Re-applied on every start, not just at player creation. `_createPlayer`
    // runs once behind `_player ??=`, and an ordinary `stop()` keeps that
    // player alive — so without this the preview kept whichever preset it was
    // first built with: changing the setting and coming back did nothing until
    // an app restart, and previewing a cross-source favorite owned by a
    // different source ran on the previous source's buffering. These are plain
    // mpv properties, settable at runtime, so unlike ExoPlayer's `LoadControl`
    // this needs no engine rebuild.
    final changed = bufferPreset != _bufferPreset;
    _bufferPreset = bufferPreset;
    if (changed) unawaited(_applyBufferOptions());
    final pending = _start(channel, muted: muted, from: from);
    _pendingStart = pending;
    return pending;
  }

  Future<void> _start(
    Channel channel, {
    bool muted = true,
    LibraryRepository? from,
    bool automaticRecovery = false,
  }) async {
    final activeRepo = from ?? repo;
    _restartTimer?.cancel();
    // A rejected engine can still emit its old error after stop() completes.
    // Isolate an explicit retry from those events before resetting its budget.
    final rejectedPlayer =
        !automaticRecovery &&
            _reconnectBudget.blocked &&
            !nativeActive &&
            _player != null
        ? discardPlayer()
        : null;
    // No guard on `loading`: a newer call must supersede an in-flight resolve
    // (a slow Stalker create_link would otherwise swallow the user's channel
    // change). The request id makes the stale attempt's completions no-ops.
    final requestId = ++_requestId;
    this.muted = muted;
    _openingStreamUrl = null;
    _prefetchedPlaybackPreferences = null;
    if (!automaticRecovery ||
        _activeChannel?.id != channel.id ||
        !identical(_activeRepo, activeRepo)) {
      // A genuinely new selection, not an EOF-triggered restart of the same
      // channel — forget any earlier incident's restart bookkeeping. The source
      // is part of "same channel": the identical id in another provider's list
      // is a different channel, and inherits none of this one's incident.
      _reconnectBudget.reset();
      _lastEofRestartMs = 0;
      _approvedProviderAccountId = null;
    }
    _activeChannel = channel;
    _activeRepo = activeRepo;
    _pausedByApp = false;
    _set(() {
      channelId = channel.id;
      loading = true;
      error = null;
      stream = null;
    });
    try {
      final teardown = rejectedPlayer ?? _pendingTeardown;
      if (teardown != null) {
        await teardown;
        if (_disposed || requestId != _requestId) return;
      }
      DiagnosticsLog.instance.add(
        'library',
        'preview live source=${activeRepo.source.name} channel=${channel.name} id=${channel.id}',
      );
      if (nativeActive) {
        // Release the old provider connection without rebuilding the engine or
        // its SurfaceView while the next channel is being resolved.
        await _nativeChannel.invokeMethod<void>('stopForChannelSwitch');
        if (_disposed || requestId != _requestId) return;
      } else if (_player != null) {
        await _player!.stop();
        if (_disposed || requestId != _requestId) return;
      }
      ProviderStreamGate.instance.release(providerStreamOwner);
      _providerStreamOwner = Object();
      final resolved = await activeRepo.resolve(channel);
      if (_disposed || requestId != _requestId) return;
      checkPlaybackProviderRequest(resolved);
      final owner = providerStreamOwner;
      try {
        ProviderStreamGate.instance.reserve(
          resolved,
          owner: owner,
          allowLimitExceeded:
              resolved.providerAccount?.id == _approvedProviderAccountId,
        );
      } on ProviderStreamLimitReached catch (limit) {
        final confirm = onStreamLimit;
        if (confirm == null) rethrow;
        final accepted = await confirm(limit);
        if (_disposed || requestId != _requestId) return;
        if (!accepted) {
          _activeChannel = null;
          _set(() => loading = false);
          return;
        }
        checkPlaybackProviderRequest(resolved);
        ProviderStreamGate.instance.reserve(
          resolved,
          owner: owner,
          allowLimitExceeded: true,
        );
        _approvedProviderAccountId = resolved.providerAccount?.id;
      }
      _openingStreamUrl = resolved.url;
      if (_useNative(activeRepo.source.id, channel)) {
        final opened = await _openNative(resolved, muted: muted);
        if (_disposed || requestId != _requestId) return;
        if (opened) {
          // A previous fallback (media_kit) preview may still be running.
          if (_player != null) unawaited(_player!.stop());
          _prefetchPlaybackPreferences();
          _set(() {
            nativeActive = true;
            stream = resolved;
            loading = false;
            error = null;
          });
          return;
        }
        // Native engine unavailable for this channel — embedded path instead.
        _nativeUnsupportedIds.add((activeRepo.source.id, channel.id));
      }
      if (nativeActive) {
        nativeActive = false;
        unawaited(_stopNative());
      }
      // iOS: claim the audio session before libmpv brings its output up, or the
      // preview plays silently (`iosManageAudioSession: false` — mpv no longer
      // activates the session itself). Only the embedded path needs it; the
      // Android shared-engine path above returns before here. Inert off iOS.
      await _audioSession.acquire();
      if (_disposed || requestId != _requestId || _activeChannel == null) {
        return;
      }
      final opened = await openEmbeddedPreview(
        controller: controller,
        isCurrent: () =>
            !_disposed &&
            requestId == _requestId &&
            _activeChannel?.id == channel.id &&
            identical(_activeRepo, activeRepo),
        open: () async {
          checkPlaybackProviderRequest(resolved);
          final platform = player.platform;
          if (platform is NativePlayer) await clearMpvHeaderOptions(platform);
          final monitor = await _httpResponsesReady;
          monitor?.begin(resolved.url);
          ProviderStreamGate.instance.reserve(
            resolved,
            owner: providerStreamOwner,
          );
          return player.open(Media(resolved.url, httpHeaders: resolved.headers));
        },
      );
      if (!opened || _reconnectBudget.blocked) return;
      await player.setVolume(muted ? 0 : 100);
      if (_disposed || requestId != _requestId || _reconnectBudget.blocked) return;
      _set(() {
        stream = resolved;
        loading = false;
        error = null;
      });
    } catch (e) {
      if (_disposed || requestId != _requestId) return;
      ProviderStreamGate.instance.release(providerStreamOwner);
      if (playbackProviderRejectionStatus(e) != null) {
        _reconnectBudget.reject();
        _restartTimer?.cancel();
      }
      // Exception text can embed the stream URL (credentials in the path) —
      // scrub before anything user-visible.
      final message = e is ProviderStreamLimitReached
          ? tr(e.toString())
          : playbackErrorMessage(e);
      _set(() {
        loading = false;
        error = message;
      });
      onError?.call(tr('Could not preview: {error}', {'error': message}));
    }
  }

  Future<bool> _openNative(StreamInfo resolved, {required bool muted}) async {
    checkPlaybackProviderRequest(resolved);
    ProviderStreamGate.instance.reserve(resolved, owner: providerStreamOwner);
    try {
      final opened = await _nativeChannel.invokeMethod<bool>('open', {
        'url': resolved.url,
        'headers': resolved.headers,
        'appLanguage': AppLanguageController.instance.language.code,
        'muted': muted,
        'requestId': _requestId,
        // A changed preset makes SharedEngine build a fresh engine, the same
        // way changed headers do — ExoPlayer's LoadControl is fixed at
        // construction.
        'bufferPreset': _bufferPreset.storageName,
      });
      if (opened == true) {
        DiagnosticsLog.instance.add('library', 'preview native engine open');
        return true;
      }
      return false;
    } catch (e) {
      // No URL in the log — provider URLs carry credentials.
      DiagnosticsLog.instance.add(
        'library',
        'preview native engine unavailable: ${e.runtimeType}',
      );
      return false;
    }
  }

  Future<void> _stopNative() async {
    try {
      await _nativeChannel.invokeMethod('stop');
    } catch (_) {}
  }

  /// Events pushed by the Kotlin side (`SharedEngine` via MainActivity).
  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (_disposed || call.method != 'previewEvent') return null;
    final args = call.arguments as Map?;
    final requestId = args?['requestId'];
    if (requestId != null && requestId != _requestId) return null;
    if (!nativeActive) return null;
    switch (args?['event']) {
      case 'recover':
        _handleCompleted(
          true,
          nativeRecovery: true,
          reason: args?['reason'] as String? ?? 'interrupted',
        );
      case 'unsupported':
        // The native engine can't decode this channel's video — remember that
        // and fall back to the embedded media_kit preview mid-flight.
        final id = channelId;
        final s = stream;
        if (id != null) _nativeUnsupportedIds.add((previewSourceId, id));
        nativeActive = false;
        if (s == null) return null;
        DiagnosticsLog.instance.add(
          'library',
          'preview video unsupported by native engine — media_kit fallback',
        );
        try {
          final requestId = _requestId;
          final opened = await openEmbeddedPreview(
            controller: controller,
            isCurrent: () =>
                !_disposed &&
                requestId == _requestId &&
                _activeChannel != null &&
                identical(stream, s),
            open: () async {
              checkPlaybackProviderRequest(s);
              final platform = player.platform;
              if (platform is NativePlayer) {
                await clearMpvHeaderOptions(platform);
              }
              final monitor = await _httpResponsesReady;
              monitor?.begin(s.url);
              return player.open(Media(s.url, httpHeaders: s.headers));
            },
          );
          if (!opened) return null;
          await player.setVolume(muted ? 0 : 100);
          _set(() {});
        } catch (e) {
          _set(() => error = playbackErrorMessage(e));
        }
      case 'lost':
        // Fullscreen let go of the adopted shared engine, so the native
        // preview is gone. Clear the preview; the next start opens a fresh
        // one. Only an engine lost to **undecodable video** (fullscreen fell
        // back to mpv) says anything about this channel: one rebuilt because a
        // zap changed its headers or buffer preset does not, and marking the
        // launch channel unsupported for that pushed every later preview of
        // it onto media_kit for the rest of the session.
        final id = channelId;
        if (id != null && args?['unsupported'] == true) {
          _nativeUnsupportedIds.add((previewSourceId, id));
        }
        _set(() {
          nativeActive = false;
          stream = null;
          loading = false;
        });
      case 'error':
        // Native engine error text can carry the stream URL — scrub it.
        final message = redactText(
          (args?['message'] as String?) ?? 'stream error',
        );
        final status = (args?['httpStatus'] as num?)?.toInt() ??
            playbackProviderRejectionStatus(message);
        if (status != null) {
          recordPlaybackProviderRejection(
            _openingStreamUrl ?? stream?.url,
            status,
            retryAfter: args?['retryAfter'] as String?,
            responseOrigin: args?['responseOrigin'] as String?,
          );
          try {
            await ProviderRequestGate.instance.flushCooldowns();
          } catch (_) {
            // The refusal still applies when its optional persistence fails.
          }
          _reconnectBudget.reject();
          _restartTimer?.cancel();
          ProviderStreamGate.instance.release(providerStreamOwner);
        }
        _set(() {
          loading = false;
          error = playbackErrorMessage(status == null ? message : 'HTTP $status');
        });
    }
    return null;
  }

  /// Re-points this controller at the channel a fullscreen session **zapped
  /// to** while it held this controller's engine.
  ///
  /// Only reuse a returned locator when the same native player still owns
  /// the reservation. A replaced or lost player needs a fresh resolve.
  ///
  /// Must be called **before** [adoptedByFullscreen] is cleared, for the same
  /// ordering reason the resume does: recovery must not be handed back while
  /// the controller still believes in the old channel.
  bool adoptFullscreenChannel(
    Channel channel, {
    required LibraryRepository from,
    required BufferPreset bufferPreset,
    ({StreamInfo stream, Object owner})? returned,
  }) {
    if (_disposed) return false;
    if (returned != null) {
      if (!adoptedByFullscreen ||
          !nativeActive ||
          stream == null ||
          error != null ||
          !identical(providerStreamOwner, returned.owner) ||
          from.source.id != previewSourceId) {
        return false;
      }
      stream = returned.stream;
      _openingStreamUrl = returned.stream.url;
    }
    _prefetchedPlaybackPreferences = null;
    _activeChannel = channel;
    _activeRepo = from;
    _bufferPreset = bufferPreset;
    _set(() {
      channelId = channel.id;
      error = null;
    });
    return returned != null;
  }

  /// Stop the preview player. [clearSelection] also drops the previewing
  /// channel (used when leaving the live view / closing the phone sheet).
  Future<void> stop({bool clearSelection = false}) async {
    final requestId = ++_requestId;
    _restartTimer?.cancel();
    _pendingStart = null;
    _prefetchedPlaybackPreferences = null;
    // App-initiated stop — never auto-restart on the EOF this may itself
    // trigger (media_kit's `stop()` reports `completed: false`, but clear the
    // target anyway so a straggling event can't act on it).
    _activeChannel = null;
    if (nativeActive) {
      nativeActive = false;
      await _stopNative();
    }
    if (_disposed || requestId != _requestId) return;
    try {
      if (_player != null) await _player!.stop();
    } catch (_) {}
    if (_disposed || requestId != _requestId) return;
    ProviderStreamGate.instance.release(providerStreamOwner);
    // Nothing is decoding any more, so the preview must stop holding the
    // process-wide session open. This is also the app-pause release path: the
    // lifecycle observer in `channel_list_screen.dart` calls `stop()`, so the
    // pause behaviour rides here rather than in a second observer.
    await _audioSession.release();
    if (_disposed || requestId != _requestId) return;
    _set(() {
      loading = false;
      error = null;
      stream = null;
      if (clearSelection) channelId = null;
    });
  }

  /// Pause/resume the preview player around fullscreen playback (no-ops if the
  /// player was never created).
  Future<void> pause() async {
    _restartTimer?.cancel();
    _reconnectBudget.interrupt();
    _pausedByApp = true;
    if (nativeActive) {
      try {
        await _nativeChannel.invokeMethod('pause');
      } catch (_) {}
      return;
    }
    if (_player != null) await _player!.pause();
  }

  Future<void> play() async {
    try {
      final current = stream;
      if (current != null) checkPlaybackProviderRequest(current);
    } on ProviderRequestBlocked catch (rejection) {
      _reconnectBudget.reject();
      _set(() => error = playbackErrorMessage(rejection));
      return;
    }
    if (_reconnectBudget.blocked) return;
    _pausedByApp = false;
    if (nativeActive) {
      // Fullscreen drains its settings writes before returning to the preview.
      _prefetchPlaybackPreferences();
      try {
        await _nativeChannel.invokeMethod('play');
      } catch (_) {}
      return;
    }
    if (_player != null) await _player!.play();
  }

  /// Mute/unmute whichever engine is previewing (and remember the state).
  Future<void> setMuted(bool value) async {
    muted = value;
    if (nativeActive) {
      try {
        await _nativeChannel.invokeMethod('setVolume', {
          'volume': value ? 0.0 : 1.0,
        });
      } catch (_) {}
      return;
    }
    if (_player != null) await _player!.setVolume(value ? 0 : 100);
  }

  /// Disposes the current player entirely and clears preview state. Used when
  /// the fullscreen player adopted this player and hot-swapped its video
  /// output to the Windows native HDR surface (see [PlayerScreen]) — once that
  /// surface tears down, the player's mpv `vo`/`wid` are no longer valid for
  /// this controller's embedded texture, so it's discarded rather than reused.
  /// The next [start] call builds a fresh one.
  Future<void> discardPlayer() {
    _httpAttachment = null;
    _httpResponses?.dispose();
    _httpResponses = null;
    _httpResponsesReady = null;
    ++_requestId;
    _restartTimer?.cancel();
    _pendingStart = null;
    _prefetchedPlaybackPreferences = null;
    final player = _player;
    final owner = providerStreamOwner;
    _providerStreamOwner = Object();
    final nativeStop = nativeActive ? _stopNative() : Future<void>.value();
    nativeActive = false;
    unawaited(_hwdecProbe?.cancel());
    _hwdecProbe = null;
    _loggedHwdec = false;
    unawaited(_completedSub?.cancel());
    _completedSub = null;
    unawaited(_positionSub?.cancel());
    _positionSub = null;
    unawaited(_errorSub?.cancel());
    _errorSub = null;
    unawaited(_logSub?.cancel());
    _logSub = null;
    _activeChannel = null;
    _player = null;
    _controller = null;
    channelId = null;
    loading = false;
    error = null;
    stream = null;
    if (!_disposed) notifyListeners();
    final teardown = (() async {
      try {
        await nativeStop;
        await _audioSession.release();
        if (player != null) {
          await player.dispose();
          ResourceCounters.decMediaKitPlayers();
        }
      } finally {
        ProviderStreamGate.instance.release(owner);
      }
    })();
    _pendingTeardown = teardown;
    return teardown.whenComplete(() {
      if (identical(_pendingTeardown, teardown)) _pendingTeardown = null;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _prefetchedPlaybackPreferences = null;
    _httpAttachment = null;
    _httpResponses?.dispose();
    _httpResponses = null;
    _httpResponsesReady = null;
    _restartTimer?.cancel();
    final token = _previewToken;
    if (token != null) {
      _previewOwner.release(token);
    }
    final owner = providerStreamOwner;
    final nativeStop = nativeActive ? _stopNative() : Future<void>.value();
    nativeActive = false;
    unawaited(_hwdecProbe?.cancel());
    unawaited(_completedSub?.cancel());
    unawaited(_positionSub?.cancel());
    unawaited(_errorSub?.cancel());
    unawaited(_logSub?.cancel());
    // Last-resort balance: the controller can be disposed without a preceding
    // `stop()` (the whole screen going away with a preview still running). An
    // acquire this never released would leave the process-wide session active
    // for the rest of the app's life, so other apps could not resume audio.
    // Idempotent — a no-op when `stop()`/`discardPlayer()` already released.
    unawaited(_audioSession.release());
    _activeChannel = null;
    final player = _player;
    unawaited(Future.wait([
      nativeStop,
      if (player != null)
        player.dispose().whenComplete(ResourceCounters.decMediaKitPlayers),
    ]).whenComplete(() => ProviderStreamGate.instance.release(owner)));
    super.dispose();
  }
}

/// Renders the live preview's video: the native shared-engine platform view
/// when active, else the registered surface or embedded media_kit texture. Build this
/// once the preview has loaded, or while an existing native preview switches
/// channels. Cold loading must not construct the embedded media_kit player.
class PreviewVideo extends StatelessWidget {
  final LivePreviewController preview;

  const PreviewVideo({super.key, required this.preview});

  @override
  Widget build(BuildContext context) {
    if (preview.nativeActive) {
      return const _NativePreviewView();
    }
    final customVideo = PlaybackBackend.buildVideo(preview.player);
    if (customVideo != null) return customVideo;
    return Video(controller: preview.controller!, controls: NoVideoControls);
  }
}

/// The native shared-engine preview, embedded with **hybrid composition**.
///
/// Deliberately not `AndroidView`. That path hands Flutter a *texture*, and the
/// platform view behind this is a `SurfaceView` (`PreviewPlatformView`)
/// precisely because a texture is what made a 4K50 HDR10 channel unwatchable:
/// every frame leaves the decoder as an external GL texture the app's GPU has
/// to draw, which Flutter then composites again — two extra full-frame passes
/// at 3840x2160x10-bit, fifty times a second, on a set-top box. An exported log
/// measured the same codec instance on the same stream holding 49.3 fps into
/// the fullscreen Activity's SurfaceView while a mostly-preview window managed
/// about 11.7 fps. `initExpensiveAndroidView` puts the real SurfaceView into
/// the Activity's view hierarchy instead, so the decoder's buffers reach the
/// system compositor untouched — usually on a hardware overlay plane, with the
/// HDR metadata intact.
///
/// **"Expensive" is Flutter's own name for it, and it is not free:** any widget
/// drawn *over* a hybrid-composition view is promoted onto its own overlay
/// surface, composited separately every frame. Exactly one thing overlaps the
/// live video today — the small static "Preview" chip in the panel's bottom-left
/// corner — and that is a fine price. The loading scrim is omitted while a
/// native surface is retained for a channel switch; cold loading and errors
/// replace the video. No full-bleed scrim is layered over live 4K. Pinned by
/// `test/preview_overlay_test.dart`, because "we chose not to" is not a
/// guarantee and a later "show a spinner while it rebuffers" would hand back a
/// large share of what this surface switch just bought.
///
/// The Android view is non-focusable and blocks descendant focus on the Kotlin
/// side: under hybrid composition it is a real view in the Activity's
/// hierarchy, so an focusable SurfaceView would be a D-pad trap the Flutter
/// focus model cannot see (docs/tv-navigation.md).
class _NativePreviewView extends StatelessWidget {
  const _NativePreviewView();

  static const String _viewType = 'iptvs/preview_view';

  @override
  Widget build(BuildContext context) => PlatformViewLink(
    viewType: _viewType,
    surfaceFactory: (context, controller) => AndroidViewSurface(
      controller: controller as AndroidViewController,
      // The video is never an input target: the selection model owns the D-pad
      // and the panel's controls are ordinary Flutter widgets beside it.
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
    ),
    onCreatePlatformView: (params) =>
        PlatformViewsService.initExpensiveAndroidView(
            id: params.id,
            viewType: _viewType,
            layoutDirection: TextDirection.ltr,
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          )
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..create(),
  );
}
