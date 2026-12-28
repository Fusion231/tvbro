import 'dart:async' show Timer, unawaited;
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_brand.dart';
import '../l10n/app_localizations.dart';
import '../data/app_database.dart';
import '../data/cloud_auto_sync.dart';
import '../data/cloud_config.dart';
import '../data/cloud_sync.dart';
import '../data/distribution_channel.dart';
import '../data/diagnostics_log.dart';
import '../data/import_progress.dart';
import '../data/library_repository.dart';
import '../data/load_token.dart';
import '../data/local_playlist_management.dart';
import '../data/local_profile_store.dart';
import '../data/local_setup.dart';
import '../data/metadata_clients.dart';
import '../data/metadata_provider.dart';
import '../data/net.dart' show HttpWorkloadException, sourceLoadErrorMessage;
import '../sources/m3u_source.dart';
import '../data/parental_controls.dart';
import '../data/source_store.dart';
import '../data/source_identity_migration.dart';
import '../data/supporter_access.dart';
import '../data/update_installer.dart';
import '../data/update_service.dart';
import '../data/update_store.dart';
import '../dvr/dvr_scheduler.dart';
import '../downloads/vod_downloads.dart';
import '../downloads/vod_platform.dart' show onOpenVodDownloads;
import '../sources/source.dart';
import '../sources/source_config.dart';
import '../theme.dart';
import '../widgets/app_appearance.dart';
import '../data/device_class.dart';
import '../widgets/app_logo.dart';
import '../widgets/boot_autostart_setting.dart';
import '../widgets/google_play_supporter.dart';
import '../widgets/library_preload_progress.dart';
import '../widgets/profile_avatar.dart';
import '../widgets/parental_gate.dart';
import '../widgets/playlist_expiry_notice.dart';
import '../widgets/stripe_supporter_trial.dart';
import '../widgets/supporter_trial_prompt.dart';
import 'account_screen.dart';
import '../widgets/supporter_gate.dart';
import 'channel_list_screen.dart';
import 'cloud_sync_screen.dart';
import 'downloads_screen.dart';
import 'legal_screen.dart';
import 'profile_pick_screen.dart';
import 'profile_setup_screen.dart';
import 'sources_screen.dart';
import 'update_flow.dart';
import 'recordings_screen.dart';

/// Top-level shell: resolves the active source, builds its repository, and
/// shows the channel list — or an empty state when nothing is configured.
class HomeShell extends StatefulWidget {
  final AppDatabase db;
  final SourceStore store;
  final CloudSync? sync;
  final SourceConfig? setupSource;
  final String? setupWarning;
  const HomeShell({
    super.key,
    required this.db,
    required this.store,
    this.sync,
    this.setupSource,
    this.setupWarning,
  });

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  late final CloudSync _sync = widget.sync ?? CloudSync(db: widget.db);
  late final SupporterAccess _supporter = SupporterAccess(sync: _sync);
  SourceConfig? _config;
  Source? _source;
  List<MetadataProvider> _metadataProviders = const [];
  LibraryRepository? _repo;
  bool _loading = true;
  bool _preloadingContent = false;
  bool _checkingSource = false;
  String? _preloadError;
  String? _preloadCloudProfileId;
  bool _preloadCanRetry = true;
  String? _libraryWarning;
  VoidCallback? _removeDeferredGuideListener;
  final Map<ContentKind, bool?> _preloadStages = {};
  final Map<ContentKind, ImportProgressStage> _preloadWork = {};
  bool _preloadEpgStarted = false;
  bool? _preloadEpgReady;
  String? _preloadEpgMessage;
  LoadToken? _preloadToken;
  bool _profileSetupRequired = false;
  bool _hasSavedSources = false;
  bool Function(KeyEvent event)? _keyboardLogger;
  bool _updateResumeActive = false;
  Timer? _catalogRefreshTimer;
  int _catalogRefreshGeneration = 0;
  bool _catalogDetached = false;
  LibraryRepository? _manualCatalogRefresh;
  final _refreshStatus = ValueNotifier<String?>(null);
  DateTime? _catalogRetryAfter;
  int _librarySession = 0;
  Future<void>? _inactivityReset;
  bool _syncingBrowserPlaylist = false;

  /// Background profile sync; null when the build has no cloud config or
  /// this device isn't paired to a profile.
  CloudAutoSync? _cloudAutoSync;

  // Active profile info for the avatar — loaded after the main source load.
  // Local profile first (most-recently-selected), cloud profile as fallback.
  String? _profileName;
  int _profileColorIndex = 0;
  int _loadActiveGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (VodDownloads.supported) onOpenVodDownloads = _openDownloads;
    assert(() {
      _installKeyboardLogger();
      return true;
    }());
    if (widget.setupSource != null) {
      unawaited(
        _loadActive(forcePreload: true).catchError((Object error) {
          _finishSetupCheck(false);
        }),
      );
      return;
    }
    // The auto-sync is started from `_loadActive`, which also re-binds it when
    // the profile changes — starting it here as well would race that.
    _loadActive(setupWarning: widget.setupWarning);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      unawaited(_syncBrowserPlaylist());
      await _resetAfterInactivity();
      if (mounted) await _resumePendingThenCheck();
    });
  }

  /// Keeps the paired profile in step without a manual Pull or Push.
  ///
  /// Silent by design: it only runs when the build has cloud config *and* this
  /// device is paired to a profile, and every failure is logged rather than
  /// surfaced — the app is fully usable offline, and a sync that cannot reach
  /// the server is not an error the user needs to act on.
  /// The profile [_cloudAutoSync] is bound to, so a re-check can tell whether
  /// it still targets the right one.
  String? _cloudAutoSyncProfileId;

  bool _cloudAutoSyncStarting = false;
  bool _editingSources = false;
  String? _configurationBeforeSettings;
  Future<void>? _cloudAutoSyncStart;

  Future<void> _startCloudAutoSync() async {
    if (!CloudConfig.isConfigured || _editingSources) return;
    // Re-entrancy guard: this is fired unawaited from `_loadActive`, and two
    // overlapping loads (a source change landing during a profile switch)
    // would otherwise both get past the profile check and build two services
    // listening to the same stream — every local change then pushed twice.
    if (_cloudAutoSyncStarting) return;
    _cloudAutoSyncStarting = true;
    try {
      await (_cloudAutoSyncStart = _bindCloudAutoSync().catchError((Object _) {
        // Sources/backup remain available when the optional cloud is offline.
        DiagnosticsLog.instance.add('cloud', 'auto-sync binding unavailable');
      }));
    } finally {
      _cloudAutoSyncStarting = false;
    }
  }

  Future<void> _bindCloudAutoSync() async {
    // Restored cloud snapshots are local recovery profiles until the user
    // explicitly pairs/selects a cloud profile again.
    if (!mounted || _editingSources) return;
    const profiles = LocalProfileStore();
    if (await profiles.activeId() != null || await profiles.ownerless()) {
      await _stopCloudAutoSync();
      return;
    }
    final sync = _sync;
    if (!sync.hasSession) return;
    if (!await _supporter.allows(SupporterFeature.automaticFavorites)) {
      await _stopCloudAutoSync();
      return;
    }
    if (!mounted || _editingSources) return;
    String? profileId;
    try {
      profileId = await sync.activeProfileId();
    } catch (_) {
      // Keep the retry/remote observer alive across an offline boot. The
      // unexpired device entitlement was verified above; no new session is made.
      profileId = await sync.cachedProfileId();
      if (profileId == null) rethrow;
    }
    if (!mounted || _editingSources) return;

    // Already bound to this profile — nothing to do. This runs from
    // `_loadActive`, which also fires on every *source* change, so the common
    // case must be free.
    if (_cloudAutoSync != null && _cloudAutoSyncProfileId == profileId) return;

    if (_cloudAutoSync case final previous?) {
      // Send what the *previous* profile accumulated before letting go of it:
      // the outbox is not profile-scoped, so anything still queued would
      // otherwise be evaluated against the new profile's managed sources.
      await previous.flush();
      await previous.dispose();
      _cloudAutoSync = null;
      _cloudAutoSyncProfileId = null;
    }

    // Unpaired, or the device has no profile yet. Re-checked on every
    // `_loadActive`, so pairing from the cloud screen starts the sync on return
    // rather than at the next launch.
    if (profileId == null || !mounted || _editingSources) return;
    final boundProfileId = profileId;

    _cloudAutoSyncProfileId = boundProfileId;
    late final CloudAutoSync automatic;
    automatic = CloudAutoSync(
      pull: () async {
        if (!await _supporter.allows(SupporterFeature.automaticFavorites)) {
          unawaited(_stopCloudAutoSync(expected: automatic));
          return;
        }
        if (!mounted || _editingSources) return;
        final before = await _profileConfiguration();
        try {
          await sync.withProfileReadSnapshot(boundProfileId, () async {
            await sync.pullSources(
              widget.store,
              boundProfileId,
              preserveLocalChanges: true,
            );
            await sync.pullMetadata(
              widget.store,
              boundProfileId,
              preserveLocalChanges: true,
            );
            await sync.pullFavorites(widget.store, boundProfileId);
            await sync.pullPlaybackPositions(widget.store, boundProfileId);
          });
        } finally {
          if (mounted &&
              !_editingSources &&
              before != await _profileConfiguration()) {
            unawaited(_loadActive());
          }
        }
      },
      push: () async {
        if (!await _supporter.allows(SupporterFeature.automaticFavorites)) {
          unawaited(_stopCloudAutoSync(expected: automatic));
          return false;
        }
        final settings = await sync.pushSourceSettingsDelta(
          widget.store,
          boundProfileId,
        );
        final favorites = await sync.pushFavoritesDelta(
          widget.store,
          boundProfileId,
        );
        return settings || favorites;
      },
      pushPlayback: () async {
        if (!await _supporter.allows(SupporterFeature.automaticFavorites)) {
          unawaited(_stopCloudAutoSync(expected: automatic));
          return false;
        }
        return sync.pushPlaybackPositions(widget.store, boundProfileId);
      },
      pullPlayback: () async {
        if (!await _supporter.allows(SupporterFeature.automaticFavorites)) {
          unawaited(_stopCloudAutoSync(expected: automatic));
          return;
        }
        if (!mounted || _editingSources) return;
        await sync.pullPlaybackPositions(widget.store, boundProfileId);
      },
      changes: widget.db.favoritesChanged,
      additionalChanges: [widget.store.settingsChanged],
      playbackChanges: widget.db.playbackPositionsChanged,
      urgentPlaybackChanges: widget.db.playbackCheckpointed,
      profileChanges: sync.observeProfileUpdates(boundProfileId),
      shouldFlushImmediately: () => const {
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.detached,
      }.contains(WidgetsBinding.instance.lifecycleState),
    );
    _cloudAutoSync = automatic;
    await automatic.start();
  }

  Future<void> _stopCloudAutoSync({CloudAutoSync? expected}) async {
    if (expected != null && !identical(_cloudAutoSync, expected)) return;
    final previous = _cloudAutoSync;
    _cloudAutoSync = null;
    _cloudAutoSyncProfileId = null;
    await previous?.dispose();
  }

  // Reading saved configuration avoids rebuilding the player for favorite-only
  // notifications, while applying source/settings/metadata updates immediately.
  Future<String> _profileConfiguration() async => jsonEncode({
    'sources': [
      for (final source in await widget.store.list()) source.toJson(),
    ],
    'active': await widget.store.activeId(),
    'metadata': (await widget.store.metadataConfig()).toJson(),
  });

  Future<void> _pauseCloudAutoSync() async {
    _editingSources = true;
    await _cloudAutoSyncStart;
    final previous = _cloudAutoSync;
    await previous?.flush();
    await _stopCloudAutoSync();
  }

  Future<void> _pauseForSourcePreferences() async {
    await _pauseCloudAutoSync();
    _configurationBeforeSettings = await _configurationForSettings();
  }

  Future<String?> _configurationForSettings() async {
    try {
      const profiles = LocalProfileStore();
      final localProfile = await profiles.activeId();
      final ownerless = await profiles.ownerless();
      return jsonEncode({
        'configuration': await _profileConfiguration(),
        'language': AppLanguageController.instance.language.code,
        'localProfile': localProfile,
        'ownerless': ownerless,
        if (localProfile == null && !ownerless && CloudConfig.isConfigured)
          'cloudProfile': await (widget.sync?.cachedProfileId() ??
              CloudSync.readCachedProfileId()),
      });
    } catch (_) {
      DiagnosticsLog.instance.add('library', 'could not compare settings');
      return null;
    }
  }

  Future<void> _resumeSourcePreferences() async {
    final previousConfiguration = _configurationBeforeSettings;
    _configurationBeforeSettings = null;
    final changed =
        previousConfiguration == null ||
        previousConfiguration != await _configurationForSettings();
    if (!mounted) return;
    _editingSources = false;
    if (changed) {
      await _loadActive();
    } else {
      await _startCloudAutoSync();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.setupSource != null) return;
    // Android hides and pauses Flutter during fullscreen TV and VOD playback.
    if (state == AppLifecycleState.detached) {
      _catalogDetached = true;
      _stopCatalogRefresh();
    }
    // Send pending favorite changes before the process can be killed: on
    // Android a backgrounded app may never get another turn, and a change
    // sitting out its debounce would then wait for the next launch.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_cloudAutoSync?.flush() ?? Future<void>.value());
      return;
    }
    if (state != AppLifecycleState.resumed || !mounted) return;
    if (VodDownloads.supported) unawaited(VodDownloads.instance.onForeground());
    unawaited(_resumeApp());
  }

  Future<void> _resumeApp() async {
    final checkUpdates = !updateInstallFlowActive;
    await _resetAfterInactivity();
    if (!mounted ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    unawaited(_syncBrowserPlaylist());
    // Recheck the wall clock after sleep without superseding an active import.
    if (_catalogDetached ||
        (_catalogRefreshTimer != null && _repo?.deferAutomaticEpg != true)) {
      final detached = _catalogDetached;
      _catalogDetached = false;
      unawaited(_scheduleCatalogRefresh(afterStartup: detached));
    }
    if (DvrScheduler.instance.canResolve) {
      unawaited(
        DvrScheduler.instance.refreshDue().catchError((Object _) {
          DiagnosticsLog.instance.add('dvr', 'schedule_resume_failed');
        }),
      );
    }
    // Another device may have changed favorites while this one was away.
    unawaited(_cloudAutoSync?.pullNow(onResume: true) ?? _startCloudAutoSync());
    if (checkUpdates) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _resumePendingThenCheck(),
      );
    }
  }

  Future<void> _syncBrowserPlaylist() async {
    bool canApply() =>
        mounted &&
        !_editingSources &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        ModalRoute.isCurrentOf(context) == true;
    if (_syncingBrowserPlaylist || !canApply()) return;
    _syncingBrowserPlaylist = true;
    try {
      final sourceId = await const LocalPlaylistManagement().sync(
        widget.store,
        stillCurrent: canApply,
      );
      if (sourceId != null &&
          await widget.store.activeId() == sourceId &&
          canApply()) {
        await _loadActive(forcePreload: true);
      }
    } on Exception {
      // A browser sync can never prevent the last local playlist from opening.
    } finally {
      _syncingBrowserPlaylist = false;
    }
  }

  Future<void> _resetAfterInactivity() {
    final pending = _inactivityReset ??= _consumeInactivityReset().whenComplete(
      () => _inactivityReset = null,
    );
    // Bound resume work, but keep observing the native one-shot reply. A late
    // true must still reset navigation, and overlapping resumes share its read.
    return pending.timeout(const Duration(seconds: 2), onTimeout: () {});
  }

  Future<void> _consumeInactivityReset() async {
    // Flutter is also paused while Android's fullscreen Activity is visible.
    // Only the native host can distinguish watching from actually leaving.
    if (defaultTargetPlatform != TargetPlatform.android) return;
    bool reset;
    try {
      reset =
          await const MethodChannel('iptvs/app_session')
              .invokeMethod<bool>('consumeInactivityReset') ??
          false;
    } catch (_) {
      return;
    }
    if (!reset || !mounted) return;
    if (_catalogRefreshTimer != null) {
      unawaited(_scheduleCatalogRefresh(afterStartup: true));
    }
    if (_config case final config?) {
      try {
        await widget.store.setLibrarySection(config.id, null);
      } catch (_) {
        DiagnosticsLog.instance.add('library', 'could not clear saved section');
      }
    }
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    final navigator = Navigator.of(context);
    setState(() => _librarySession++);
    // Dispose the old list (and its pending stream resolutions) before popping
    // the player. Its push continuation must not restart the old preview.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    navigator.popUntil((candidate) => candidate == route);
    DiagnosticsLog.instance.add('library', 'inactive session returned to home');
  }

  Future<void> _resumePendingThenCheck() async {
    final handled = await _resumePendingUpdate();
    if (!handled && mounted) await _maybeCheckForUpdate();
  }

  Future<bool> _resumePendingUpdate() async {
    if (_updateResumeActive) return true;
    if (!mounted) return false;
    _updateResumeActive = true;
    try {
      return await resumePendingUpdate(context);
    } finally {
      _updateResumeActive = false;
    }
  }

  /// Throttled boot-time update check. Runs only on the release platforms
  /// (Android/Windows/Linux AppImage) where an in-app install is possible, and only if we
  /// haven't checked recently. [runUpdateCheck] prompts (respecting the
  /// skipped-version preference) and records the check time.
  Future<void> _maybeCheckForUpdate() async {
    if (!DistributionConfig.directUpdaterEnabled) return;
    if (!UpdateInstaller.isSupported) return;
    const store = UpdateStore();
    if (!shouldAutoCheck(await store.lastCheck(), DateTime.now())) return;
    if (!mounted) return;
    await runUpdateCheck(context, manual: false, store: store);
  }

  @override
  void dispose() {
    if (onOpenVodDownloads == _openDownloads) onOpenVodDownloads = null;
    _preloadToken?.cancel();
    _stopCatalogRefresh();
    _refreshStatus.dispose();
    _removeDeferredGuideListener?.call();
    WidgetsBinding.instance.removeObserver(this);
    if (_keyboardLogger case final logger?) {
      HardwareKeyboard.instance.removeHandler(logger);
      _keyboardLogger = null;
    }
    unawaited(_cloudAutoSync?.dispose() ?? Future<void>.value());
    _cloudAutoSync = null;
    _cloudAutoSyncProfileId = null;
    _source?.dispose();
    for (final provider in _metadataProviders) {
      provider.close();
    }
    super.dispose();
  }

  void _installKeyboardLogger() {
    bool logger(KeyEvent event) {
      final focus = FocusManager.instance.primaryFocus;
      final focusLabel =
          focus?.debugLabel ??
          focus?.context?.widget.runtimeType.toString() ??
          'none';
      final keyLabel = event.logicalKey.keyLabel.isNotEmpty
          ? event.logicalKey.keyLabel
          : (event.logicalKey.debugName ?? event.logicalKey.keyId.toString());
      debugPrint(
        '[iptvs.keys] type=${event.runtimeType} logical=$keyLabel '
        'physical=${event.physicalKey.debugName ?? event.physicalKey.usbHidUsage.toString()} '
        'focus=$focusLabel',
      );
      return false;
    }

    _keyboardLogger = logger;
    HardwareKeyboard.instance.addHandler(logger);
  }

  Future<void> _loadActive({
    bool forcePreload = false,
    String? setupWarning,
  }) async {
    final gen = ++_loadActiveGeneration;
    _preloadToken?.cancel();
    _stopCatalogRefresh();
    _removeDeferredGuideListener?.call();
    _removeDeferredGuideListener = null;
    _catalogRetryAfter = null;
    if (mounted) {
      setState(() {
        _loading = true;
        _preloadingContent = forcePreload;
        _checkingSource = forcePreload;
        _preloadStages.clear();
        _preloadWork.clear();
        _preloadEpgStarted = false;
        _preloadEpgReady = null;
        _preloadEpgMessage = null;
        _preloadError = null;
        _preloadCanRetry = true;
        _libraryWarning = setupWarning;
      });
    }
    // Cloud configuration must still arrive when the cached provider cannot
    // connect or there is no source yet. Catalog preload can return early.
    final setupSource = widget.setupSource;
    var hasSavedSources = false;
    if (setupSource == null) {
      unawaited(_startCloudAutoSync());
      final sources = await widget.store.list();
      hasSavedSources = sources.isNotEmpty;
      await migrateAllSourceIdentities(widget.db, sources);
    }
    final savedConfig = setupSource ?? await widget.store.activeConfig();
    final cfg = savedConfig == null || sourceCredentialsMissing(savedConfig)
        ? null
        : savedConfig;
    final preloadContent =
        cfg != null &&
        (forcePreload || !await widget.db.hasLibraryContent(cfg.id));
    final cloudProfileId =
        setupSource == null && preloadContent && cfg.kind != SourceKind.demo
        ? await _cachedPreloadProfileId()
        : null;
    final metadata = await widget.store.metadataConfig();
    final profileSetupRequired = cfg == null
        ? await _hasPendingLocalProfileSetup()
        : false;
    final providers = buildMetadataProviders(
      metadata,
      language: AppLanguageController.instance.language == AppLanguage.polish
          ? 'pol'
          : 'eng',
    );
    debugPrint(
      '[iptvs.metadata] providers=${providers.map((p) => '${p.provider}:${p.authMode}').join(',')}',
    );
    final src = cfg?.build();
    if (!mounted || gen != _loadActiveGeneration) {
      await src?.dispose();
      for (final provider in providers) {
        provider.close();
      }
      return;
    }
    final previousSource = _source;
    if (VodDownloads.supported) {
      unawaited(
        VodDownloads.instance.initialize(widget.db, widget.store).catchError((
          Object _,
        ) {
          DiagnosticsLog.instance.add('downloads', 'Local storage unavailable');
        }),
      );
    }
    final previousProviders = _metadataProviders;
    final sharedPlaylist = src is M3uSource;
    setState(() {
      _config = cfg;
      _source = src;
      _metadataProviders = providers;
      _repo = src == null
          ? null
          : LibraryRepository(
              source: src,
              db: widget.db,
              metadataProviders: providers,
              autoEnrichMetadata: metadata.autoEnrich,
            );
      _repo?.deferAutomaticEpg = !preloadContent;
      _profileSetupRequired = profileSetupRequired;
      _hasSavedSources = hasSavedSources;
      _preloadingContent = preloadContent;
      _preloadCloudProfileId = cloudProfileId;
      _checkingSource = preloadContent && !sharedPlaylist;
      _preloadEpgReady = null;
      _preloadEpgMessage = null;
      _preloadStages
        ..clear()
        ..addAll({
          if (preloadContent) ContentKind.live: null,
          if (preloadContent && !sharedPlaylist) ...{
            ContentKind.movie: null,
            ContentKind.series: null,
          },
        });
      _loading = preloadContent;
    });
    // Capture ownership before awaiting teardown; a newer load may publish now.
    await previousSource?.dispose();
    for (final provider in previousProviders) {
      provider.close();
    }
    if (!mounted || gen != _loadActiveGeneration) return;
    if (preloadContent) {
      final repo = _repo!;
      final token = LoadToken();
      _preloadToken = token;
      repo.loadToken = token;
      bool isCurrent() =>
          mounted && gen == _loadActiveGeneration && !token.isCancelled;

      Future<T> observe<T>(ContentKind kind, Future<T> Function() run) =>
          trackImportProgress(run, (stage) {
            if (isCurrent()) setState(() => _preloadWork[kind] = stage);
          });

      try {
        // A failed setup retry must leave the accepted offline catalog intact.
        if (setupSource != null && await widget.db.hasLibraryContent(cfg.id)) {
          if (!isCurrent()) return;
          final valid = await LocalPlaylistManagement.providerHasContent(cfg);
          if (isCurrent()) _finishSetupCheck(valid);
          return;
        }
        // Sources own bounded transport retries. Repeating the whole setup
        // here multiplies those requests after the provider already failed.
        await observe(ContentKind.live, src!.connect);
      } catch (error) {
        if (!isCurrent() || _finishSetupCheck(false)) return;
        setState(() {
          _checkingSource = false;
          _preloadWork.clear();
          _preloadError = sourceLoadErrorMessage(error);
        });
        return;
      }
      if (!isCurrent()) return;
      if (setupSource != null) {
        await widget.db.migrateSourceCacheIdentity(
          cfg.id,
          src.name,
          sourceCacheIdentityForConfig(cfg),
        );
        if (!isCurrent()) return;
      }
      setState(() {
        _checkingSource = false;
        _preloadWork.clear();
      });
      var hasContent = false;
      var canRetry = true;
      final errors = <ContentKind, String>{};
      String? epgWarning;
      // Finish both the catalogs and the guide before reporting setup ready.
      // One unavailable section must not hide the successfully saved content.
      Future<void> prepare(ContentKind kind) async {
        var ready = false;
        try {
          if (kind == ContentKind.live) {
            final snapshot = await repo.load(
              forceRefresh: forcePreload || sharedPlaylist,
            );
            if (sharedPlaylist
                ? await widget.db.hasLibraryContent(cfg.id)
                : snapshot.channels.isNotEmpty) {
              hasContent = true;
            }
            final guideRefresh = repo.pendingEpgRefresh;
            ready = true;
            if (isCurrent()) {
              setState(() {
                _preloadStages[kind] = true;
                _preloadEpgStarted =
                    sharedPlaylist &&
                    guideRefresh != null &&
                    snapshot.channels.isNotEmpty &&
                    capabilitiesOf(repo.source).epg !=
                        CapabilityAvailability.unavailable;
              });
            }
            await guideRefresh;
            if (!isCurrent()) return;
            epgWarning = snapshot.channels.isEmpty
                ? null
                : await _epgWarning(repo);
            if (!isCurrent()) return;
            setState(() {
              _preloadEpgReady = epgWarning == null;
              _preloadEpgMessage =
                  epgWarning ??
                  (capabilitiesOf(repo.source).epg ==
                          CapabilityAvailability.unavailable
                      ? tr('No program guide is configured for this source.')
                      : null);
            });
          } else {
            await repo.synchronizeMediaCatalog(
              kind,
              forceRefresh: forcePreload,
              token: token,
            );
            if (await widget.db.countMediaItems(cfg.id, kind) > 0) {
              hasContent = true;
            }
          }
          ready = true;
        } on LoadCancelledException {
          return;
        } catch (error) {
          final message = sourceLoadErrorMessage(error);
          if (sharedPlaylist) {
            errors[kind] = message;
            canRetry = error is! HttpWorkloadException || !error.isSizeLimit;
          } else {
            final section = switch (kind) {
              ContentKind.live => tr('TV channels'),
              ContentKind.movie => tr('Movies'),
              _ => tr('Series'),
            };
            errors[kind] = tr('Could not load {section}. {message}', {
              'section': section,
              'message': message,
            });
          }
          if (!sharedPlaylist && kind == ContentKind.live && isCurrent()) {
            setState(() {
              _preloadEpgReady = false;
              _preloadEpgMessage = tr(
                'Program guide unavailable because TV channels could not be loaded.',
              );
            });
          }
          DiagnosticsLog.instance.add(
            'library',
            'onboarding ${sharedPlaylist ? 'playlist' : kind.name} '
                'preload failed: ${error.runtimeType}',
          );
        } finally {
          if (isCurrent()) {
            setState(() {
              _preloadStages[kind] = ready;
              _preloadWork.remove(kind);
            });
          }
        }
      }

      if (sharedPlaylist) {
        await observe(ContentKind.live, () => prepare(ContentKind.live));
      } else {
        await Future.wait([
          for (final kind in [
            ContentKind.live,
            ContentKind.movie,
            ContentKind.series,
          ])
            observe(kind, () => prepare(kind)),
        ]);
      }
      if (!isCurrent()) return;
      if (!hasContent) {
        if (_finishSetupCheck(false)) return;
        setState(() {
          _preloadCanRetry = canRetry;
          _preloadError = errors.isEmpty
              ? tr(
                  'This source returned no TV channels, movies, or series. '
                  'Check its URL and access details.',
                )
              : errors.values.join('\n');
        });
        return;
      }
      DiagnosticsLog.instance.add('library', 'onboarding preload completed');
      _preloadToken = null;
      repo.loadToken = null;
      final warnings = [...errors.values, if (epgWarning != null) epgWarning!];
      final warning = warnings.isEmpty
          ? null
          : '${warnings.join('\n')}\n${tr('Saved content is still available. Open the unavailable section to try again.')}';
      if (_finishSetupCheck(true, warning: warning)) return;
      setState(() {
        _preloadingContent = false;
        _loading = false;
        _libraryWarning = warning;
      });
    }
    if (_finishSetupCheck(false)) return;
    // A failed onboarding section already exhausted its bounded retries.
    // Leave the successful cache usable and retry that section later.
    if (preloadContent) {
      _catalogRetryAfter = DateTime.now().add(const Duration(hours: 1));
    }
    unawaited(_scheduleCatalogRefresh(afterStartup: !preloadContent));
    _loadProfileInfo();
  }

  bool _finishSetupCheck(bool loaded, {String? warning}) {
    if (widget.setupSource == null) return false;
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(loaded ? (warning: warning) : null);
    }
    return true;
  }

  Future<String?> _epgWarning(LibraryRepository repo) async {
    if (repo.lastEpgRefreshFailed) {
      return tr('Could not download the program guide. {message}', {
        'message':
            repo.lastEpgRefreshError ??
            tr('Check your connection and EPG settings.'),
      });
    }
    if (capabilitiesOf(repo.source).epg != CapabilityAvailability.supported) {
      return null;
    }
    if (!await repo.db.hasCurrentOrUpcomingEpg(repo.source.id, DateTime.now())) {
      return tr(
        'The source returned no current program information. Check EPG settings or try again later.',
      );
    }
    return null;
  }

  Future<void> _refreshCachedEpg(
    LibraryRepository repo,
    int generation, {
    bool forceRefresh = false,
  }) async {
    bool current() =>
        mounted &&
        generation == _loadActiveGeneration &&
        identical(repo, _repo);
    try {
      await repo.refreshEpg(null, forceRefresh: forceRefresh, isCurrent: current);
      if (!current()) return;
      final refresh = repo.pendingEpgRefresh;
      if (refresh == null) return;
      await refresh;
      if (!current()) return;
      final warning = await _epgWarning(repo);
      if (!mounted || !current() || warning == null) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(warning)));
    } catch (error) {
      DiagnosticsLog.instance.add(
        'epg',
        'cached home guide refresh failed: ${error.runtimeType}',
      );
    }
  }

  void _stopCatalogRefresh() {
    _catalogRefreshGeneration++;
    _refreshStatus.value = null;
    _catalogRefreshTimer?.cancel();
    _catalogRefreshTimer = null;
    _repo?.cancelCatalogSync();
  }

  Future<void> _scheduleCatalogRefresh({bool afterStartup = false}) async {
    final repo = _repo;
    final generation = ++_catalogRefreshGeneration;
    _catalogRefreshTimer?.cancel();
    _catalogRefreshTimer = null;
    if (!mounted ||
        repo == null ||
        _catalogDetached ||
        _loading ||
        _preloadingContent) {
      return;
    }
    if (afterStartup) {
      repo.deferAutomaticEpg = true;
      _catalogRefreshTimer = Timer(const Duration(minutes: 3), () {
        _catalogRefreshTimer = null;
        unawaited(_refreshCatalog(repo, generation));
      });
      return;
    }
    var delay = const Duration(hours: 1);
    try {
      delay = await repo.catalogRefreshDelay();
    } catch (error) {
      DiagnosticsLog.instance.add(
        'library',
        'catalog refresh scheduling failed: ${error.runtimeType}',
      );
    }
    if (!mounted || generation != _catalogRefreshGeneration) return;
    final retryDelay = _catalogRetryAfter?.difference(DateTime.now());
    if (retryDelay != null && retryDelay > delay) delay = retryDelay;
    _catalogRefreshTimer = Timer(delay, () {
      _catalogRefreshTimer = null;
      unawaited(_refreshCatalog(repo, generation));
    });
  }

  Future<void> _refreshActiveCatalog() async {
    final repo = _repo;
    if (repo == null || identical(_manualCatalogRefresh, repo)) return;
    _manualCatalogRefresh = repo;
    if (repo.m3uSeriesBackfill.value != M3uSeriesBackfillStatus.loading) {
      _stopCatalogRefresh();
    }
    try {
      await _refreshCatalog(repo, _catalogRefreshGeneration, forceRefresh: true);
    } finally {
      if (identical(_manualCatalogRefresh, repo)) _manualCatalogRefresh = null;
    }
  }

  Future<void> _refreshCatalog(
    LibraryRepository repo,
    int generation, {
    bool forceRefresh = false,
  }) async {
    Object? failure;
    var connected = false;
    repo.deferAutomaticEpg = true;
    if (forceRefresh) _refreshStatus.value = 'Checking source connection…';
    try {
      await repo.pendingEpgRefresh;
      if (!mounted || generation != _catalogRefreshGeneration) return;
      if (forceRefresh) {
        await repo.db.requestCatalogRefresh(repo.source.id);
        if (!mounted || generation != _catalogRefreshGeneration) return;
        await repo.source.connect();
        if (!mounted || generation != _catalogRefreshGeneration) return;
        connected = true;
      }
      if (forceRefresh) _refreshStatus.value = 'Downloading data…';
      await trackImportProgress(
        () => repo.synchronizeCatalog(forceRefresh: forceRefresh),
        (stage) {
          if (!mounted || generation != _catalogRefreshGeneration) return;
          if (!forceRefresh &&
              repo.m3uSeriesBackfill.value == M3uSeriesBackfillStatus.loading) {
            return;
          }
          _refreshStatus.value = switch (stage) {
            ImportProgressStage.waiting => 'Waiting for the source…',
            ImportProgressStage.downloading => 'Downloading data…',
            ImportProgressStage.processing => 'Processing data…',
            ImportProgressStage.saving => 'Saving the library…',
          };
        },
      );
    } catch (error) {
      if (!mounted || generation != _catalogRefreshGeneration) return;
      failure = error;
      DiagnosticsLog.instance.add(
        'library',
        'catalog refresh failed: ${error.runtimeType}',
      );
    }
    if (!mounted || generation != _catalogRefreshGeneration) return;
    repo.deferAutomaticEpg = false;
    if (!forceRefresh) {
      _refreshStatus.value = null;
      final source = repo.source;
      final loadGeneration = _loadActiveGeneration;
      if (source is M3uSource &&
          repo.m3uSeriesBackfill.value == M3uSeriesBackfillStatus.failed &&
          !await source.canRefreshGuideWithoutPlaylist()) {
        if (!mounted || generation != _catalogRefreshGeneration) return;
        final status = repo.m3uSeriesBackfill;
        void refreshDeferredGuide() {
          if (status.value != M3uSeriesBackfillStatus.complete) return;
          status.removeListener(refreshDeferredGuide);
          _removeDeferredGuideListener = null;
          if (mounted && loadGeneration == _loadActiveGeneration) {
            unawaited(_refreshCachedEpg(repo, loadGeneration));
          }
        }
        _removeDeferredGuideListener?.call();
        _removeDeferredGuideListener =
            () => status.removeListener(refreshDeferredGuide);
        status.addListener(refreshDeferredGuide);
        refreshDeferredGuide();
      } else {
        if (!mounted || generation != _catalogRefreshGeneration) return;
        await _refreshCachedEpg(repo, loadGeneration);
      }
      if (!mounted || generation != _catalogRefreshGeneration) return;
    } else {
      if (connected) {
        _refreshStatus.value = 'Program guide (EPG)';
        await _refreshCachedEpg(repo, _loadActiveGeneration, forceRefresh: true);
      }
      if (!mounted || generation != _catalogRefreshGeneration) return;
      if (failure == null) {
        DiagnosticsLog.instance.add(
          'library',
          'manual catalog refresh completed',
        );
      }
    }
    _refreshStatus.value = null;
    // Missing or failed sections stay due; one retry deadline prevents a
    // failed provider from turning that into a zero-delay timer loop.
    _catalogRetryAfter = failure == null
        ? null
        : DateTime.now().add(const Duration(hours: 1));
    await _scheduleCatalogRefresh();
    if (forceRefresh && failure != null) throw failure;
  }

  Future<void> _loadProfileInfo() async {
    final gen = _loadActiveGeneration;
    try {
      // Local profile takes precedence (it's the most-recently-selected).
      final localStore = LocalProfileStore();
      final localActiveId = await localStore.activeId();
      if (localActiveId != null) {
        final locals = await localStore.loadAll();
        final local = locals.where((p) => p.id == localActiveId).firstOrNull;
        if (local != null && mounted && gen == _loadActiveGeneration) {
          setState(() {
            _profileName = local.name;
            _profileColorIndex = local.colorIndex;
          });
          return;
        }
      }
      // Fall back to cloud profile.
      if (CloudConfig.isConfigured) {
        final sync = _sync;
        final profiles = await sync.listProfiles();
        final activeId = await sync.activeProfileId();
        if (!mounted || gen != _loadActiveGeneration) return;
        final idx = profiles.indexWhere((p) => p.id == activeId);
        final profile = idx >= 0
            ? profiles[idx]
            : (profiles.isNotEmpty ? profiles.first : null);
        if (profile != null && mounted && gen == _loadActiveGeneration) {
          setState(() {
            _profileName = profile.name;
            _profileColorIndex = profileColorIndexFor(profile.id);
          });
        }
      }
    } catch (_) {
      // Best-effort — avatar falls back to the person icon.
    }
  }

  Future<void> _manageSources({bool openSettings = false}) async {
    if (!await authorizeParentalSettings(context) || !mounted) return;
    final previousFocus = FocusManager.instance.primaryFocus;
    // A restore replaces favorites as well as source/profile ownership. Wait
    // for existing work before opening the route, including a startup pull.
    await (openSettings ? _pauseForSourcePreferences() : _pauseCloudAutoSync());
    if (!mounted) return;
    final restored = openSettings
        ? await showAppSettingsPanel(
            context: context,
            store: widget.store,
            db: widget.db,
          )
        : await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => SourcesScreen(store: widget.store, db: widget.db),
            ),
          );
    if (!mounted) return;
    if (restored == true) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(
          builder: (_) => ProfilePickScreen(
            db: widget.db,
            store: widget.store,
            bootMode: true,
          ),
        ),
        (_) => false,
      );
      return;
    }
    await _persistPendingLocalProfileSetup();
    await _resumeSourcePreferences();
    if (openSettings && mounted && previousFocus?.context != null) {
      previousFocus!.requestFocus();
    }
  }

  Future<void> _addFirstSource() async {
    if (!await authorizeParentalSettings(context) || !mounted) return;
    String? setupWarning;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => EditSourceScreen(
          store: widget.store,
          onboarding: true,
          setupDatabase: widget.db,
          onSetupWarning: (warning) => setupWarning = warning,
        ),
      ),
    );
    if (saved != true) return;
    await _persistPendingLocalProfileSetup();
    await _loadActive(setupWarning: setupWarning);
  }

  Future<String?> _cachedPreloadProfileId() async {
    if (!CloudConfig.isConfigured) return null;
    const profiles = LocalProfileStore();
    try {
      if (await profiles.activeId() != null || await profiles.ownerless()) {
        return null;
      }
      return await (widget.sync?.cachedProfileId() ??
          CloudSync.readCachedProfileId());
    } catch (_) {
      DiagnosticsLog.instance.add(
        'cloud',
        'cached preload profile unavailable',
      );
      return null;
    }
  }

  Future<void> _addUsingPhone({String? reloadProfileId}) async {
    if (_editingSources ||
        !await authorizeParentalSettings(context) ||
        !mounted ||
        _editingSources) {
      return;
    }
    await _pauseCloudAutoSync();
    if (!mounted) return;
    final complete = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => CloudSyncScreen(
          store: widget.store,
          db: widget.db,
          onboarding: true,
          reloadProfileId: reloadProfileId,
          sync: widget.sync,
        ),
      ),
    );
    if (!mounted) return;
    _editingSources = false;
    if (complete == true) {
      await _loadActive(forcePreload: reloadProfileId != null);
    } else {
      unawaited(_startCloudAutoSync());
    }
  }

  Future<void> _editPreloadSource() async {
    if (!await authorizeParentalSettings(context) || !mounted) return;
    final config = _config;
    const profiles = LocalProfileStore();
    final localId =
        CloudConfig.supportsLocalSetup &&
            localSetupFields.containsKey(config?.kind)
        ? await profiles.activeId()
        : null;
    if (!mounted) return;
    String? setupWarning;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => EditSourceScreen(
          store: widget.store,
          existing: config,
          focusProviderAddress: true,
          onboarding: localId != null,
          setupDatabase: localId == null ? null : widget.db,
          onSetupWarning: (warning) => setupWarning = warning,
          onSetupSaved: localId == null ? null : () => _saveLocalRetry(localId),
        ),
      ),
    );
    if (saved == true && mounted) {
      await _loadActive(
        forcePreload: localId == null,
        setupWarning: setupWarning,
      );
    }
  }

  Future<void> _saveLocalRetry(String profileId) async {
    const profiles = LocalProfileStore();
    if (await profiles.activeId() != profileId) return;
    final profile = (await profiles.loadAll())
        .where((profile) => profile.id == profileId)
        .firstOrNull;
    if (profile == null) return;
    await profiles.save(
      profile.withSnapshot(
        ProfileSnapshot(
          sourcesJson: [
            for (final source in await widget.store.list()) source.toJson(),
          ],
          activeSourceId: await widget.store.activeId(),
          metadataJson: profile.snapshot.metadataJson,
        ),
      ),
    );
  }

  Future<bool> _hasPendingLocalProfileSetup() async {
    final localStore = LocalProfileStore();
    final id = await localStore.activeId();
    if (id == null) return false;
    final profiles = await localStore.loadAll();
    final profile = profiles.where((p) => p.id == id).firstOrNull;
    if (profile == null ||
        profile.snapshot.sourcesJson.isNotEmpty ||
        profile.snapshot.activeSourceId != null) {
      return false;
    }
    return (await widget.store.list()).isEmpty;
  }

  /// A newly created profile remains incomplete until it has an actual source.
  /// Persist the first choice into that profile only after it has been saved.
  Future<void> _persistPendingLocalProfileSetup() async {
    final localStore = LocalProfileStore();
    final id = await localStore.activeId();
    if (id == null) return;
    final profiles = await localStore.loadAll();
    final index = profiles.indexWhere((p) => p.id == id);
    if (index < 0) return;
    final profile = profiles[index];
    if (profile.snapshot.sourcesJson.isNotEmpty ||
        profile.snapshot.activeSourceId != null) {
      return;
    }

    final sources = await widget.store.list();
    if (sources.isEmpty) return;
    var activeId = await widget.store.activeId();
    if (activeId == null || !sources.any((source) => source.id == activeId)) {
      activeId = sources.first.id;
      await widget.store.setActive(activeId);
    }
    final snapshot = ProfileSnapshot(
      sourcesJson: [for (final source in sources) source.toJson()],
      activeSourceId: activeId,
      metadataJson: (await widget.store.metadataConfig()).toJson(),
    );
    await localStore.save(profile.withSnapshot(snapshot));
  }

  bool _openingDownloads = false;

  Future<void> _openDownloads() async {
    if (_openingDownloads || !mounted) return;
    _openingDownloads = true;
    try {
      await _showDownloads();
    } finally {
      _openingDownloads = false;
    }
  }

  Future<void> _showDownloads() async {
    if (!await unlockParentalContent(context) || !mounted) return;
    try {
      await VodDownloads.instance.initialize(widget.db, widget.store);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Could not open downloads.'))),
        );
      }
      return;
    }
    if (!mounted) return;
    if (VodDownloads.instance.items.isEmpty &&
        !await requireSupporter(context, SupporterFeature.vodDownloads)) {
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()),
    );
  }

  Future<void> _openRecordings() async {
    if (!await unlockParentalContent(context) || !mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const RecordingsScreen()),
    );
  }

  Future<void> _changeProfile() async {
    ParentalControlService.instance.lock();
    if (VodDownloads.supported) await VodDownloads.instance.close();
    await _pauseCloudAutoSync();
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProfilePickScreen(
          db: widget.db,
          store: widget.store,
          onDone: () => Navigator.of(context).pop(),
        ),
      ),
    );
    if (!mounted) return;
    _editingSources = false;
    await _loadActive();
    unawaited(_syncBrowserPlaylist());
  }

  Future<void> _profileSettings() async {
    if (!await authorizeParentalSettings(context) || !mounted) return;
    const profiles = LocalProfileStore();
    final isLocal = CloudConfig.supportsLocalSetup &&
        (await profiles.activeId() != null ||
            await profiles.ownerless() ||
            await _sync.cachedProfileId() == null);
    if (!mounted) return;
    if (isLocal) {
      var changed = false;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => AccountScreen(
            store: widget.store,
            sync: _sync,
            onCloudSettings: _openCloudSettings,
            onSourcesChanged: () => changed = true,
          ),
        ),
      );
      if (mounted && changed) {
        _editingSources = false;
        _configurationBeforeSettings = null;
        await _loadActive();
      } else if (mounted && _editingSources) {
        await _resumeSourcePreferences();
      }
      if (mounted) unawaited(_syncBrowserPlaylist());
      return;
    }
    await _openCloudSettings();
    if (mounted) await _resumeSourcePreferences();
  }

  Future<void> _openCloudSettings() async {
    if (VodDownloads.supported) await VodDownloads.instance.close();
    await _pauseForSourcePreferences();
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            CloudSyncScreen(store: widget.store, db: widget.db, sync: _sync),
      ),
    );
  }

  Future<void> _useDemo() async {
    if (!await authorizeParentalSettings(context) || !mounted) return;
    await widget.store.save(
      const SourceConfig(
        id: 'demo',
        kind: SourceKind.demo,
        label: 'Demo',
        fields: {},
      ),
    );
    await widget.store.setActive('demo');
    await _persistPendingLocalProfileSetup();
    await _loadActive();
  }

  Future<SupporterHomeOffer?> _loadSupporterTrial() async {
    final device = _sync.deviceId;
    if (!CloudConfig.isConfigured) return null;
    final play = canOpenGooglePlaySupporter;
    final link = stripeSupporterTrialLink(
      CloudConfig.supporterPanelUrl,
      DistributionConfig.channel,
    );
    if (!play && link == null) return null;
    final status = _sync.hasSession
        ? await _sync.supporterStatus().timeout(const Duration(seconds: 8))
        : SupporterStatus.free;
    if (_sync.deviceId != device ||
        status.deviceLimit > 0 ||
        status.isActiveAt(DateTime.now())) {
      return null;
    }
    final showSplitScreen = supportsMultiViewEntry(
      platform: defaultTargetPlatform,
      television: isTelevision,
    );
    final playOffer = play && device != null
        ? await loadGooglePlaySupporterTrial()
        : null;
    if (_sync.deviceId != device) return null;
    return (
      showAutomatically: play ? playOffer != null : status.stripeTrialAvailable,
      open: (context, {required manuallyRequested}) => _openSupporterPurchase(
        context,
        link,
        showSplitScreen,
        manuallyRequested: manuallyRequested,
      ),
    );
  }

  Future<bool> _openSupporterPurchase(
    BuildContext context,
    Uri? link,
    bool showSplitScreen, {
    required bool manuallyRequested,
  }) async {
    try {
      var premiumPairing = false;
      if (!await _sync.isPaired()) {
        if (!context.mounted) return false;
        premiumPairing = manuallyRequested && isTelevision && link != null;
        final connected = await CloudSyncScreen.openEmailConnection(
          context,
          _sync,
          premium: premiumPairing,
        );
        if (!connected) return false;
      }
      final status = await _sync.supporterStatus().timeout(
        const Duration(seconds: 8),
      );
      if (!context.mounted || ModalRoute.isCurrentOf(context) != true) {
        return false;
      }
      if (status.isActiveAt(DateTime.now())) {
        return await _supporter.refresh(SupporterFeature.vodResume);
      }
      if (status.deviceLimit > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr(
                'Assign an existing Supporter place to this device in the panel, then refresh access.',
              ),
            ),
          ),
        );
        return false;
      }
      if (canOpenGooglePlaySupporter) {
        final offer = await loadGooglePlaySupporterTrial();
        if (!context.mounted) return false;
        return offer != null
            ? await showGooglePlaySupporterTrial(
                context,
                offer: offer,
                showSplitScreen: showSplitScreen,
              )
            : await showGooglePlaySupporter(context);
      }
      if (link != null) {
        return await showStripeSupporterTrial(
          context,
          link: link,
          startAtCheckout: premiumPairing,
          showSplitScreen: showSplitScreen,
          showTrial: status.stripeTrialAvailable,
          annualNetMinor: status.stripeTrialAnnualNetMinor,
          currency: status.stripeTrialCurrency,
          refreshAccess: () => _supporter.refresh(SupporterFeature.vodResume),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr(
                'Could not check access. Check your connection and try again.',
              ),
            ),
          ),
        );
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final content = _buildContent(context);
    final child = _loading || _repo == null
        ? AppAppearance(child: content)
        : content;
    final config = _config;
    return config == null || widget.setupSource != null
        ? child
        : PlaylistExpiryNotice(
            config: config,
            enabled: !_loading || _preloadError != null,
            child: child,
          );
  }

  Widget _buildContent(BuildContext context) {
    if (_loading) {
      ImportProgressStage? work;
      // Keep a section's queued request from interrupting active work in another.
      for (final stage in _preloadWork.values) {
        if (work == null || stage.index > work.index) work = stage;
      }
      return _preloadingContent
          ? Scaffold(
              bottomNavigationBar: VodDownloads.supported
                  ? SafeArea(
                      top: false,
                      child: TextButton.icon(
                        onPressed: _openDownloads,
                        icon: const Icon(Icons.download_for_offline_outlined),
                        label: Text(tr('Downloads')),
                      ),
                    )
                  : null,
              body: LibraryPreloadProgress(
                stages: _preloadStages,
                work: work,
                sharedPlaylist: _source is M3uSource,
                includeEpg: _source is! M3uSource || _preloadEpgStarted,
                epgReady: _preloadEpgReady,
                epgMessage: _preloadEpgMessage,
                connecting: _checkingSource,
                error: _preloadError,
                onReloadProfile: _preloadCloudProfileId == null
                    ? null
                    : () => unawaited(
                        _addUsingPhone(reloadProfileId: _preloadCloudProfileId),
                      ),
                onEditSource: () => unawaited(_editPreloadSource()),
                onRetry: _preloadCanRetry
                    ? () => unawaited(_loadActive(forcePreload: true))
                    : null,
              ),
            )
          : const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final trial = CloudConfig.isConfigured
        ? SupporterTrialPrompt(loadOffer: _loadSupporterTrial)
        : null;
    final repo = _repo;
    if (repo == null) {
      final compact = isTelevision && MediaQuery.sizeOf(context).height < 600;
      return Scaffold(
        appBar: AppBar(
          title: const AppLogo(),
          actionsPadding: isTelevision
              ? const EdgeInsetsDirectional.only(end: 12)
              : null,
          actions: [
            IconButton(
              tooltip: tr('Settings'),
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => _manageSources(openSettings: true),
            ),
            IconButton(
              tooltip: tr('Help & about'),
              icon: const Icon(Icons.help_outline),
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const LegalScreen())),
            ),
            if (VodDownloads.supported)
              IconButton(
                tooltip: tr('Downloads'),
                icon: const Icon(Icons.download_for_offline_outlined),
                onPressed: _openDownloads,
              ),
          ],
        ),
        // Edge-to-edge (targetSdk 35+): centred content can still reach the
        // system bar on a short landscape viewport.
        body: SafeArea(
          top: false,
          child: _profileSetupRequired
              ? ProfileSetupChoices(
                  profileName: _profileName,
                  onChoose: (choice) {
                    if (choice == ProfileSetupChoice.addSource) {
                      unawaited(_addFirstSource());
                    } else if (choice == ProfileSetupChoice.cloud) {
                      unawaited(_addUsingPhone());
                    } else {
                      unawaited(_useDemo());
                    }
                  },
                )
              : SetupContent(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ?trial,
                      Text(
                        tr('Welcome to {app}', {'app': AppBrand.name}),
                        style: TextStyle(
                          fontSize: compact ? 26 : 30,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        tr(
                          'Live television, your guide, movies and series — together '
                          'on your device. Connect your own IPTV provider to get started.',
                        ),
                        style: const TextStyle(color: AppColors.textLo),
                      ),
                      SizedBox(height: compact ? 6 : 12),
                      Text(
                        tr(
                          'M3U playlists  ·  Xtream Codes  ·  Stalker portals',
                        ),
                        style: const TextStyle(
                          color: AppColors.textLo,
                          fontSize: 12,
                        ),
                      ),
                      SizedBox(height: compact ? 12 : 28),
                      SetupAction(
                        primary: true,
                        autofocus: true,
                        onPressed: CloudConfig.supportsLocalSetup && !_hasSavedSources
                            ? _addFirstSource
                            : _manageSources,
                        icon: Icons.add_link_rounded,
                        title: tr('Add a source'),
                      ),
                      const SizedBox(height: 8),
                      SetupAction(
                        onPressed: _useDemo,
                        icon: Icons.play_circle_outline_rounded,
                        title: tr('Use demo streams'),
                      ),
                      const SizedBox(height: 8),
                      if (CloudConfig.isConfigured) ...[
                        SetupAction(
                          onPressed: _addUsingPhone,
                          icon: Icons.qr_code_rounded,
                          title: tr('Add using your phone'),
                        ),
                        const SizedBox(height: 8),
                      ],
                      SetupAction(
                        onPressed: _openRecordings,
                        icon: Icons.video_library_outlined,
                        title: tr('Recordings on this device'),
                      ),
                      const BootAutostartSetting(),
                    ],
                  ),
                ),
        ),
      );
    }

    return ChannelListScreen(
      key: ValueKey((_config!.id, _librarySession)),
      repo: repo,
      config: _config!,
      store: widget.store,
      initialWarning: _libraryWarning,
      onManageSources: _manageSources,
      onRefreshSource: _refreshActiveCatalog,
      refreshStatus: _refreshStatus,
      onBeforeSourcePreferences: _pauseForSourcePreferences,
      onSourcePreferencesChanged: () => unawaited(_resumeSourcePreferences()),
      onOpenRecordings: _openRecordings,
      onOpenDownloads: VodDownloads.supported ? _openDownloads : null,
      profileName: _profileName,
      profileColorIndex: _profileColorIndex,
      homeHeader: trial,
      onChangeProfile: _changeProfile,
      // Profile settings = the cloud-sync screen; only meaningful when the
      // build has cloud config.
      onProfileSettings: CloudConfig.isConfigured ? _profileSettings : null,
    );
  }
}
