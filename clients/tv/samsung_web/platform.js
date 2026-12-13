(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory;
  else if (root.TVBroPlatformAdapters) {
    root.TVBroPlatformReady = Promise.resolve(root.TVBroPlatformAdapters.ready).then(function () {
      return (root.TVBroSamsungPlatform = factory(root, root.TVBroPlatformAdapters));
    });
    root.TVBroPlatformReady.catch(function () {});
  } else root.TVBroSamsungPlatform = factory(root);
}(typeof window !== 'undefined' ? window : this, function (environment, injected) {
  'use strict';

  environment = environment || {};
  injected = injected || {};

  var core = injected.core || environment.TVBroCanonical;
  var validation = injected.validation || environment.TVBroPanelValidation;
  var libraryModule = environment.TVBroSamsungLibrary;
  var userStateModule = environment.TVBroSamsungUserState;
  var storeModule = injected.storeModule || environment.TVBroSamsungSecureStore;
  var transportModule = environment.TVBroSamsungTransport;
  var playerModule = injected.playerModule || environment.TVBroSamsungAvplay;
  var cloudModule = environment.TVBroSamsungCloud;
  var sourceWorkerModule = environment.TVBroSamsungSourceWorker;
  var catalogStoreModule = injected.catalogStoreModule || environment.TVBroSamsungCatalogStore;
  var backupFilesModule = injected.backupFilesModule || environment.TVBroSamsungBackupFiles;
  var backupFiles = injected.backupFiles || (backupFilesModule ? backupFilesModule.create({ environment: environment }) : null);
  var backupCapabilities = backupFiles ? backupFiles.capabilities() : {};

  if (!core || !validation || !libraryModule || !userStateModule ||
      !storeModule || !transportModule || !playerModule ||
      (!sourceWorkerModule && (!injected.createSource || !injected.verifyPin || !injected.hashPin))) {
    throw new Error('Nie udało się uruchomić aplikacji TVBro.');
  }

  var store = injected.store || storeModule.create({
    environment: environment,
    tizen: environment.tizen
  });
  var userState = userStateModule.create({ store: store });
  var player = injected.player || playerModule.create({ environment: environment,
    beforeReconnect: function (url) { return transport.checkStream(url); },
    onProviderRejected: function (url, status) { transport.recordStreamRefusal(url, status); }
  });
  if (!injected.player && !injected.playerModule && environment.TVBroSamsungWebVod) {
    player = environment.TVBroSamsungWebVod.create(environment, player, function (url) { return transport.checkStream(url); });
  }
  var cloud = cloudModule ? cloudModule.create({
    core: core,
    config: environment.TVBroSamsungConfig || {},
    userState: userState,
    XMLHttpRequest: environment.XMLHttpRequest,
    environment: environment,
    cryptoProtocol: environment.TVBroPanelCrypto,
    deviceLabel: injected.deviceLabel
  }) : null;
  var requiresHttpsProvider = injected.requiresHttpsProvider === true;
  var transport = transportModule.create(environment, { relay: cloud, core: core, userState: userState,
    requiresHttpsProvider: requiresHttpsProvider });
  var sourceWorker = sourceWorkerModule ? sourceWorkerModule.create(environment, { mergeCooldowns: transport.mergeCooldowns, epgDiskAvailable: transport.hasDiskGuides }) : null;
  var createSource = injected.createSource || (sourceWorker && sourceWorker.createSource);
  var verifyPin = injected.verifyPin || (sourceWorker && sourceWorker.verifyPin);
  var hashPin = injected.hashPin || (sourceWorker && sourceWorker.hashPin);
  if (typeof createSource !== 'function' || typeof verifyPin !== 'function' || typeof hashPin !== 'function') {
    throw new Error('Nie udało się uruchomić aplikacji TVBro.');
  }
  var listeners = [];
  var activeStreamIsLive = true;
  var playerSnapshot = null;
  var dvr, recordingActive = false, recordingStarting = false, recordingPlaying = null, recordingOpening = null, openings = 0;

  function readPlayerState() {
    var current = playerSnapshot || player.getState() || {};
    var state = {};
    Object.keys(current).forEach(function (key) { state[key] = current[key]; });
    state.isLive = activeStreamIsLive;
    if (state.error) {
      state.error = {
        name: state.error.name || 'Error',
        message: validation.friendlyError(state.error)
      };
    }
    return state;
  }

  function canLaunchBrowser() {
    var tizen = environment.tizen;
    return !!(tizen && typeof tizen.ApplicationControl === 'function' && tizen.application &&
      typeof tizen.application.launchAppControl === 'function');
  }
  function openTrailer(url) {
    if (typeof injected.openTrailer === 'function') return injected.openTrailer(url);
    return launchHttpsUrl(url, function () {
      var error = new Error('Could not open the trailer or YouTube.');
      error.name = 'NotSupportedError'; error.code = 'trailer_unavailable'; return error;
    });
  }
  function trialBrowserUnavailable() {
    var error = new Error('Could not open the browser. Scan the code or enter the address on your phone.');
    error.name = 'NotSupportedError'; error.code = 'trial_browser_unavailable'; return error;
  }
  function launchHttpsUrl(url, unavailable) {
    return new Promise(function (resolve, reject) {
      var parsed, Constructor = environment.URL || (typeof URL === 'function' ? URL : null);
      try {
        if (!canLaunchBrowser() || typeof url !== 'string' || /\s/.test(url) || !Constructor) throw unavailable();
        parsed = new Constructor(url);
        if (parsed.protocol !== 'https:' || !parsed.hostname || parsed.username || parsed.password) throw unavailable();
      } catch (_) { reject(unavailable()); return; }
      var timerHost = typeof environment.setTimeout === 'function' && typeof environment.clearTimeout === 'function'
        ? environment : typeof global !== 'undefined' ? global : null;
      var timer = null, settled = false;
      function finish(failed) {
        if (settled) return; settled = true;
        if (timer !== null && timerHost) timerHost.clearTimeout(timer);
        if (failed) reject(unavailable()); else resolve();
      }
      try {
        var control = new environment.tizen.ApplicationControl('http://tizen.org/appcontrol/operation/view', parsed.href);
        if (timerHost) timer = timerHost.setTimeout(function () { finish(true); }, 10000);
        environment.tizen.application.launchAppControl(control, null, function () { finish(false); }, function () { finish(true); });
      } catch (_) { finish(true); }
    });
  }

  var supporterTrial = !!(environment.tizen && !environment.TVBroPlatformAdapters && cloud && cloud.configured);
  var supporterTrialBrowser = supporterTrial && canLaunchBrowser();
  var library = libraryModule.create({
    core: core,
    validation: validation,
    userState: userState,
    sourceStore: store,
    player: player,
    transport: transport,
    cloud: cloud,
    supporterTrial: supporterTrial,
    supporterTrialBrowser: supporterTrialBrowser,
    canImportBackup: backupCapabilities.import === true,
    canExportBackup: backupCapabilities.export === true,
    createSource: createSource,
    verifyPin: verifyPin,
    hashPin: hashPin,
    openTrailer: canLaunchBrowser() || typeof injected.openTrailer === 'function' ? openTrailer : undefined,
    catalogStore: catalogStoreModule ? catalogStoreModule.create({ environment: environment, secureStore: store }) : null,
    requireCatalogEncryption: injected.requireCatalogEncryption === true,
    requiresHttpsProvider: requiresHttpsProvider,
    onProgress: function () {
      if (!library) return;
      notifyListeners();
    },
    getState: readPlayerState,
    stop: function () { return player.stop(); },
    openStream: function (stream, rect, preferences, current, context) {
      if (recordingOpening || recordingStarting || dvr && dvr.isRecording()) return Promise.reject(recordingBusy());
      activeStreamIsLive = stream.isLive !== false;
      recordingPlaying = null;
      rect = rect || {
        x: 0,
        y: 0,
        width: environment.innerWidth || 1920,
        height: environment.innerHeight || 1080
      };
      player.setRect(rect.x, rect.y, rect.width, rect.height);
      openings++;
      return transport.checkStream(stream.url).then(function () {
        if (current && !current()) { var cancelled = new Error('Odtwarzanie anulowano.'); cancelled.code = 'cancelled'; throw cancelled; }
        var playerOptions = { headers: stream.headers || {}, isLive: activeStreamIsLive,
          bufferPreset: preferences && preferences.bufferPreset || 'default' };
        if (preferences && preferences.quality && preferences.quality !== 'auto') playerOptions.quality = preferences.quality;
        if (context && (context.headerPolicy === 'xtream-vod-default' || context.headerPolicy === 'stalker-browser')) playerOptions.headerPolicy = context.headerPolicy;
        return player.open(stream.url, playerOptions);
      }).then(function (value) {
        openings--; return value;
      }, function (error) {
        openings--; throw error;
      });
    },
    onError: function () {}
  });

  function recordingError(code, message) {
    var error = new Error(message); error.code = code; return error;
  }
  function recordingBusy() { return recordingError('dvr_busy', 'A recording is using the provider connection.'); }

  var recordingKey = 'samsung_recordings_v1';
  var recordingFiles = !injected.playerModule && environment.TVBroSamsungDvrFiles &&
    environment.TVBroSamsungDvrFiles.create(environment);
  if (recordingFiles && recordingFiles.available() && environment.TVBroSamsungDvr &&
      typeof library.dvrContext === 'function' && typeof library.resolveDvrChannel === 'function' &&
      typeof player.openRecording === 'function') {
    dvr = environment.TVBroSamsungDvr.create({
      storage: recordingFiles,
      onCapture: function (active) { recordingActive = active; notifyListeners(); },
      getState: function () { return JSON.parse(userState.get(recordingKey) || '{}'); },
      saveState: function (data) { return userState.set(recordingKey, JSON.stringify(data)); },
      context: function () {
        if (environment.document && environment.document.hidden) return null;
        try {
          var context = library.dvrContext();
          return context && context.profileId ? { id: (context.profileSource || 'local') + ':' + context.profileId } : null;
        } catch (_) { return null; }
      },
      canRepeat: function () {
        return library.query('settings.get', { includeSupporter: true }).then(function (settings) { return settings.autoSyncAllowed === true; });
      },
      beforeCapture: function (scheduled) {
        if (openings) throw recordingBusy();
        var state = readPlayerState();
        var playbackActive = state.playing || state.buffering || state.nativeState === 'PAUSED';
        if (scheduled && playbackActive) throw recordingBusy();
        if (playbackActive) return library.stopPlayback().then(function () { recordingPlaying = null; });
      },
      resolve: function (sourceId, channelId, owner, scheduled) {
        return library.resolveDvrChannel(sourceId, channelId, owner.slice(owner.indexOf(':') + 1), scheduled);
      },
      request: function (url, config) {
        return transport.request({ url: url, workload: 'recording', headers: config.headers,
          streamBody: config.stream === true,
          maximumBodyBytes: config.limit, maximumDecodedBytes: config.limit, totalTimeoutMs: 12000,
          idleTimeoutMs: 8000 }, { binaryResponse: config.binary }).then(function (response) {
          var data = typeof response === 'string' ? JSON.parse(response) : response;
          if (config.binary && data && typeof data.bodyBase64 === 'string' && data.bodyBase64.length <= Math.ceil(config.limit / 3) * 4) {
            var raw = environment.atob(data.bodyBase64), bytes = new Uint8Array(raw.length);
            for (var index = 0; index < raw.length; index++) bytes[index] = raw.charCodeAt(index);
            data.bodyBuffer = bytes.buffer;
          }
          return data;
        });
      }
    });
  }

  function friendly(error) {
    var messages = { pin_required: 'Podaj PIN.', pin_invalid: 'Nieprawidłowy PIN.',
      profile_required: 'Najpierw wybierz profil.', cloud_profile_required: 'Wybierz profil z panelu.',
      cancelled: 'Anulowano.', supporter_required: 'Wznowienie wymaga funkcji wspierającego. Możesz odtworzyć od początku.',
      configuration_required: 'Ta funkcja wymaga konfiguracji wydawcy.',
      hosted_http_blocked: 'This provider uses HTTP. This TV version needs HTTPS. Ask your provider for an HTTPS address or use TVBro on Android, Windows or Samsung.',
      playlist_size_limit: 'This playlist is too large for this TV. Ask your provider for a smaller playlist and update the source link.',
      catalog_storage_full: 'This TV is out of space for the playlist. Free up storage and try again.',
      cache_migration_failed: 'Saved source data could not be moved safely. The source settings were not changed.',
      secure_store_list_failed: 'Nie udało się odczytać listy danych zapisanych na telewizorze. Spróbuj ponownie uruchomić aplikację. [PAMIĘĆ:LISTA]',
      secure_store_read_failed: 'Nie udało się odczytać danych profilu z pamięci telewizora. Spróbuj ponownie uruchomić aplikację. [PAMIĘĆ:ODCZYT]',
      secure_store_write_failed: 'Nie udało się zapisać danych profilu w pamięci telewizora. Poprzedni zapis został zachowany. [PAMIĘĆ:ZAPIS]',
      dvr_busy: 'Nagrywanie korzysta z połączenia dostawcy. Zatrzymaj bieżące odtwarzanie lub nagrywanie i spróbuj ponownie.',
      dvr_channel: 'Kanał do nagrania jest niedostępny w aktywnym źródle lub profilu.',
      dvr_format: error && error.message,
      dvr_gap: 'Nagranie przerwano z powodu przerwy w strumieniu.',
      dvr_network: error && error.message,
      dvr_overlap: 'Harmonogramy nagrań nakładają się.',
      dvr_repeat: 'Powtarzanie nagrań wymaga funkcji wspierającego.',
      dvr_schedule: 'Wybierz przyszły termin i czas zakończenia po rozpoczęciu nagrania.',
      dvr_space: 'Za mało wolnego miejsca na nagranie.',
      dvr_storage: 'Nie można otworzyć pamięci nagrań w telewizorze.',
      dvr_unavailable: 'Nagranie lub pamięć nagrań jest niedostępna.',
      vod_speed_unavailable: 'Wybrana prędkość odtwarzania jest niedostępna dla tego filmu.',
      trailer_unavailable: 'Could not open the trailer or YouTube.',
      epg_timeout: 'Przekroczono czas pobierania programu TV. [EPG:TIMEOUT]',
      epg_network: 'Nie można połączyć się z dostawcą programu TV. [EPG:NETWORK]',
      epg_size_limit: 'Program TV przekracza limit pamięci tego telewizora. Ustaw mniejszy plik EPG, np. tylko dla Polski, w ustawieniach źródła. [EPG:SIZE]',
      epg_invalid_data: 'Dostawca zwrócił nieprawidłowe dane programu TV. [EPG:DATA]',
      epg_http: 'Dostawca odmówił pobrania programu TV. [EPG:HTTP]',
      epg_retry_deferred: 'Pobieranie programu TV jest chwilowo wstrzymane. Spróbuj ponownie później. [EPG:RETRY]',
      epg_unsupported: 'Program TV wymaga funkcji niedostępnej na tym telewizorze. [EPG:UNSUPPORTED]',
      epg_unavailable: 'Nie udało się wczytać programu TV. [EPG:UNKNOWN]' };
    var epgStatus = error && (error.code === 'epg_http' || error.causeCode === 'epg_http') ? error.status : null;
    // A missing XMLTV/API endpoint is not an authentication refusal or a
    // channel-list failure. Use the same explanation for a saved retry cause.
    if (epgStatus === 404 || epgStatus === 410) messages.epg_http =
      'Nie znaleziono programu TV pod tym adresem. Sprawdź adres EPG w ustawieniach źródła. Kanały nadal można oglądać. [EPG:HTTP]';
    var message = error && messages[error.code] || validation.friendlyError(error);
    if (typeof epgStatus === 'number' && epgStatus % 1 === 0 && epgStatus >= 100 && epgStatus <= 599) message = message.replace('[EPG:HTTP]', '[EPG:HTTP ' + epgStatus + ']');
    var epgCauses = { epg_timeout: 'TIMEOUT', epg_network: 'NETWORK', epg_size_limit: 'SIZE',
      epg_invalid_data: 'DATA', epg_http: 'HTTP', epg_unsupported: 'UNSUPPORTED', epg_unavailable: 'UNKNOWN' };
    var epgCause = error && error.code === 'epg_retry_deferred' && Object.prototype.hasOwnProperty.call(epgCauses, error.causeCode) && epgCauses[error.causeCode];
    if (epgCause) {
      var reason = messages[error.causeCode].replace(/\s*\[EPG:[^\]]+\]$/, '');
      var delay = typeof error.retryAt === 'number' ? Math.max(0, Math.ceil((error.retryAt - Date.now()) / 60000)) : null;
      message = reason + (delay === null ? ' Pobieranie jest chwilowo wstrzymane.' : ' Ponowna próba za około ' + delay + ' min.') +
        ' [EPG:RETRY ' + epgCause + (epgCause === 'HTTP' && typeof epgStatus === 'number' ? ' ' + epgStatus : '') + ']';
    }
    if (message === 'Something went wrong.') message = 'Nie udało się wykonać operacji.';
    var result = new Error(message);
    if (error && error.name) result.name = error.name;
    if (error && error.code) result.code = error.code;
    if (epgCause) result.causeCode = error.causeCode;
    if (error && typeof error.retryAt === 'number' && isFinite(error.retryAt) && error.retryAt % 1 === 0 && error.retryAt > 0) result.retryAt = error.retryAt;
    if (typeof epgStatus === 'number' && epgStatus % 1 === 0 && epgStatus >= 100 && epgStatus <= 599) result.status = epgStatus;
    try {
      var operation = error && error.cloudOperation;
      if (operation === 'signup' || operation === 'request_pairing') result.cloudOperation = operation;
    } catch (_) {}
    try {
      var status = error && error.name === 'CloudError' ? error.status : null;
      if (typeof status === 'number' && status % 1 === 0 && status >= 100 && status <= 599) result.status = status;
    } catch (_) {}
    return result;
  }

  function publicState() {
    var state = library.getState();
    if (dvr) state.recordingActive = recordingActive;
    return state;
  }

  function notifyListeners() {
    var state = publicState();
    listeners.slice().forEach(function (listener) { listener(state); });
  }

  player.onState(function (snapshot) {
    playerSnapshot = snapshot || player.getState() || {};
    library.onState(readPlayerState());
    notifyListeners();
  });

  function syncIfEnabled(action) {
    // No background network is enabled by installing/updating the app. The
    // viewer must explicitly enable autoCloudSync in their profile settings;
    // the library separately requires an unlocked, paired cloud profile.
    return library.query('settings.get').then(function (value) {
      if (value && value.settings && value.settings.autoCloudSync === true) {
        return library.query(action);
      }
    }).catch(function () {});
  }

  if (environment.document && environment.document.addEventListener) {
    environment.document.addEventListener('visibilitychange', function () {
      if (environment.document.hidden) {
        library.query('cache.flush').catch(function () {});
        if (dvr && dvr.isRecording()) dvr.stop(true).catch(function () {});
        library.stopPlayback().then(function () { return syncIfEnabled('pairing.flush'); }).catch(function () {});
      } else {
        if (dvr) dvr.tick().catch(function () {});
        syncIfEnabled('pairing.autoSync');
      }
    });
  }
  if (typeof environment.addEventListener === 'function') {
    environment.addEventListener('online', function () { syncIfEnabled('pairing.autoSync'); });
  }

  if (environment.tizen && environment.tizen.tvinputdevice &&
      typeof environment.tizen.tvinputdevice.registerKey === 'function') {
    ['MediaPlayPause', 'MediaPlay', 'MediaPause', 'MediaStop', 'MediaRewind', 'MediaFastForward', 'ChannelUp', 'ChannelDown', 'Guide', 'ChannelList', 'PreviousChannel', 'Info', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9'].forEach(function (key) {
      try { environment.tizen.tvinputdevice.registerKey(key); } catch (_) {}
    });
  }

  function safe(operation) {
    return Promise.resolve().then(operation).catch(function (error) { throw friendly(error); });
  }

  return {
    query: function (action, args) {
      return safe(function () {
        args = args || {};
        if (action === 'supporter.trialOpen') {
          if (!supporterTrialBrowser) throw trialBrowserUnavailable();
          return cloud.query('supporter.trial', {language:args.language}).then(function (offer) {
            return launchHttpsUrl(offer && offer.url, trialBrowserUnavailable);
          });
        }
        if (action === 'player.rates') return typeof player.getSpeedOptions === 'function'
          ? player.getSpeedOptions() : player.getCapabilities().playbackSpeeds || [];
        if (action.indexOf('dvr.') === 0) {
          if (!dvr) throw recordingError('dvr_unavailable', 'Recording is unavailable.');
          if (action === 'dvr.list') return dvr.list();
          if (action === 'dvr.start') {
            if (recordingOpening || recordingStarting || dvr.isRecording()) throw recordingBusy();
            recordingStarting = true;
            return dvr.start(args).then(function (value) {
              recordingStarting = false; return value;
            }, function (error) { recordingStarting = false; throw error; });
          }
          if (action === 'dvr.stop') return dvr.stop();
          if (action === 'dvr.schedule') return dvr.schedule(args);
          if (action === 'dvr.cancel') return dvr.cancel(args.id);
          if (action === 'dvr.remove') {
            if (recordingPlaying === args.id || recordingOpening && recordingOpening.id === args.id) throw recordingBusy();
            return dvr.remove(args.id);
          }
          throw recordingError('dvr_unavailable', 'Recording action is unavailable.');
        }
        if (action === 'playback.play' && args.recordingId) {
          if (!dvr) throw recordingError('dvr_unavailable', 'Recording is unavailable.');
          if (recordingOpening || recordingStarting || dvr.isRecording()) throw recordingBusy();
          var opening = recordingOpening = {id: args.recordingId, cancelled: false};
          openings++;
          return Promise.all([dvr.playbackUrl(opening.id), recordingFiles.directoryUrl()]).then(function (paths) {
            if (opening.cancelled) throw recordingError('cancelled', 'Playback was cancelled.');
            return library.stopPlayback().then(function () {
              if (opening.cancelled) throw recordingError('cancelled', 'Playback was cancelled.');
              activeStreamIsLive = false;
              if (args.rect) player.setRect(args.rect.x, args.rect.y, args.rect.width, args.rect.height);
              return player.openRecording(paths[0], paths[1]);
            });
          }).then(function (state) {
            openings--; recordingOpening = null;
            if (opening.cancelled) throw recordingError('cancelled', 'Playback was cancelled.');
            recordingPlaying = opening.id; return state;
          }, function (error) {
            openings--; recordingOpening = null; throw error;
          });
        }
        if (action === 'playback.stop' && recordingOpening) recordingOpening.cancelled = true;
        if (dvr && (recordingStarting || dvr.isRecording()) &&
            /^(playback\.(play|preview)|sources\.(load|cancel|add|update|remove|demo)|profiles\.(select|create|delete)|pairing\.(pull|selectProfile|download|unpair))$/.test(action)) throw recordingBusy();
        if (action === 'backup.files.list' || action === 'backup.import.read' || action === 'backup.export.save') {
          if (!backupFiles) { var unavailable = new Error('Backup files are unavailable.'); unavailable.code = 'backup_unavailable'; throw unavailable; }
          if (action === 'backup.files.list') return args.path ? backupFiles.listDirectory(args.path) : backupFiles.listStorages().then(function (storages) { return { storages: storages }; });
          if (action === 'backup.import.read') return backupFiles.chooseImport(args.path).then(function (bytes) { return { bytes: bytes }; });
          return backupFiles.saveExport(args.bytes, args.filename, args.directoryPath);
        }
        return library.query(action, args).then(function (value) {
          if (action === 'playback.stop') recordingPlaying = null;
          if (dvr && value && value.capabilities) value.capabilities.recording = true;
          if (action === 'sources.load' && dvr) dvr.tick().catch(function () {});
          return value;
        });
      });
    },
    getState: publicState,
    onState: function (listener) {
      if (typeof listener !== 'function') throw new TypeError('onState expects a function.');
      listeners.push(listener);
      listener(publicState());
      return function () {
        var index = listeners.indexOf(listener);
        if (index >= 0) listeners.splice(index, 1);
      };
    },
    playPause: function () { return safe(function () { return player.playPause(); }); },
    seek: function (seconds) { return safe(function () { return player.seek(seconds); }); },
    exit: function () {
      return safe(function () {
        return Promise.all([library.query('cache.flush'), library.query('playback.stop'), dvr ? dvr.stop(true) : null]).then(function () {
          if (typeof injected.exit === 'function') return injected.exit();
          if (!environment.tizen || !environment.tizen.application ||
              typeof environment.tizen.application.getCurrentApplication !== 'function') {
            throw new Error('Nie można zamknąć aplikacji.');
          }
          environment.tizen.application.getCurrentApplication().exit();
        });
      });
    }
  };
}));
