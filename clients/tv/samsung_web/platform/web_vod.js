(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = { create: factory };
  else root.TVBroSamsungWebVod = { create: factory };
}(typeof window !== 'undefined' ? window : this, function (environment, native, admit) {
  'use strict';
  var fractional = [0.5, 0.75, 1.25, 1.5], browserRates = [0.5, 0.75, 1, 1.25, 1.5, 2];
  var document = environment.document, surface = document && document.getElementById('native-player');
  if (!surface || !document.body || typeof document.createElement !== 'function') return native;
  var video = document.createElement('video'), appcommon = environment.webapis && environment.webapis.appcommon;
  if (!video.canPlayType || !video.canPlayType('video/mp4')) return native;
  video.hidden = true;
  video.setAttribute('aria-hidden', 'true');
  video.setAttribute('tabindex', '-1');
  video.style.cssText = 'position:fixed;top:0;left:0;width:100%;height:100%;object-fit:contain;background:#000';
  document.body.insertBefore(video, surface.nextSibling);
  var listener = null, stream = null, browser = false, switching = null, openingState = null;
  var pendingLoad = null, error = null, generation = 0, mode = 'PLAYER_DISPLAY_MODE_LETTER_BOX', saverOff = false;
  var bridge = Object.assign({}, native), later = environment.setTimeout || setTimeout, clear = environment.clearTimeout || clearTimeout;

  function failure() {
    var reason = new Error('Fractional speed is unavailable for this stream.');
    reason.name = 'NotSupportedError'; reason.code = 'vod_speed_unavailable'; return reason;
  }
  function available() {
    if (!stream || stream.options.isLive !== false || Object.keys(stream.options.headers || {}).length) return false;
    try {
      var url = new URL(stream.url);
      if (!/^https?:$/.test(url.protocol) || !/\.m(?:p4|4v)$/i.test(url.pathname)) return false;
    } catch (_) { return false; }
    if (browser || openingState) return true;
    var state = native.getState(), tracks;
    try { tracks = native.getTracks(); } catch (_) { return false; }
    return !!(state && Number(state.duration) > 0 && Array.isArray(tracks) &&
      tracks.filter(function (track) { return track.type === 'AUDIO'; }).length <= 1 &&
      !tracks.some(function (track) { return track.type === 'TEXT'; }));
  }
  function snapshot() {
    if (openingState) return Object.assign({}, openingState, { playing: false, buffering: true, completed: false });
    if (!browser) return error ? Object.assign({}, native.getState(), { error: error }) : native.getState();
    return {
      playing: !video.paused && !video.ended && !error, position: video.currentTime,
      duration: isFinite(video.duration) ? video.duration : null,
      buffering: !video.paused && video.readyState < 3 && !video.ended && !error,
      completed: video.ended, error: error, nativeState: video.ended ? 'IDLE' : video.paused ? 'PAUSED' : 'PLAYING',
      speed: video.playbackRate, displayMode: mode, subtitlesEnabled: false, engine: 'html5'
    };
  }
  function screenSaver(off) {
    if (saverOff === off) return;
    saverOff = off;
    if (!appcommon || typeof appcommon.setScreenSaver !== 'function' || !appcommon.AppCommonScreenSaverState) return;
    var setting = appcommon.AppCommonScreenSaverState[off ? 'SCREEN_SAVER_OFF' : 'SCREEN_SAVER_ON'];
    try { appcommon.setScreenSaver(setting, function () {}, function () {}); } catch (_) {}
  }
  function notify() { if (listener) listener(snapshot()); }
  function handleVideo(event) {
    if (!browser || openingState) return;
    if (event.type === 'error') error = failure();
    screenSaver(!video.paused && !video.ended && !error); notify();
  }
  ['playing', 'pause', 'timeupdate', 'waiting', 'seeked', 'ended', 'error'].forEach(function (name) { video.addEventListener(name, handleVideo); });
  native.onState(function (state) { if (!browser && !openingState && listener) listener(state); });

  function reset() {
    generation++;
    if (pendingLoad) pendingLoad();
    if (browser || openingState) {
      browser = false; openingState = null;
      video.pause(); video.removeAttribute('src'); video.load();
      video.hidden = true; surface.hidden = false; screenSaver(false);
    }
    switching = null; stream = null; error = null;
  }
  function waitForMetadata() {
    return new Promise(function (resolve, reject) {
      var timeout = later(failed, 10000);
      function finish(error) {
        clear(timeout); pendingLoad = null;
        video.removeEventListener('loadedmetadata', loaded); video.removeEventListener('error', failed);
        if (error) reject(error); else resolve();
      }
      function loaded() { finish(); }
      function failed() { finish(failure()); }
      pendingLoad = failed;
      video.addEventListener('loadedmetadata', loaded); video.addEventListener('error', failed);
    });
  }
  function useBrowser(rate) {
    if (switching) return switching.then(function () { return bridge.setSpeed(rate); });
    var expected = generation, source = stream, state;
    switching = Promise.resolve().then(function () {
      if (admit) return admit(source.url);
    }).then(function () {
      if (expected !== generation) throw failure();
      state = native.getState();
      openingState = state; error = null; notify();
      return native.stop();
    }).then(function () {
      if (expected !== generation) throw failure();
      var loaded = waitForMetadata();
      video.src = source.url; video.load();
      return loaded;
    }).then(function () {
      if (expected !== generation || !isFinite(video.duration) || video.duration <= 0) throw failure();
      video.currentTime = Math.max(0, Math.min(Number(state.position) || 0, video.duration - 0.1));
      video.playbackRate = rate;
      if (video.playbackRate !== rate) throw failure();
      browser = true; video.hidden = false; surface.hidden = true;
      return state.playing ? video.play() : undefined;
    }).then(function () {
      if (expected !== generation) throw failure();
      openingState = null; switching = null; screenSaver(!video.paused); notify(); return snapshot();
    }).catch(function (reason) {
      if (expected !== generation) throw failure();
      if (!openingState) { switching = null; throw reason; }
      reset(); error = failure(); notify(); throw error;
    });
    return switching;
  }

  bridge.onState = function (callback) { listener = callback; notify(); };
  bridge.getState = snapshot;
  bridge.open = function (url, options) {
    reset(); stream = { url: url, options: options || {} }; return native.open(url, options);
  };
  if (typeof native.openRecording === 'function') bridge.openRecording = function (uri, dir) {
    reset(); return native.openRecording(uri, dir);
  };
  bridge.stop = function () { reset(); return native.stop(); };
  bridge.playPause = function () {
    if (!browser) return native.playPause();
    if (video.paused) return Promise.resolve(video.play()).then(snapshot);
    video.pause(); return Promise.resolve(snapshot());
  };
  bridge.seek = function (seconds) {
    if (!browser) return native.seek(seconds);
    if (!isFinite(seconds)) return Promise.reject(failure());
    video.currentTime = Math.max(0, Math.min(Number(seconds), video.duration));
    notify(); return Promise.resolve(snapshot());
  };
  bridge.getSpeedOptions = function () {
    var speeds = native.getCapabilities().playbackSpeeds || [];
    if (browser) return browserRates.slice();
    return available() ? speeds.concat(fractional).filter(function (value, index, list) {
      return list.indexOf(value) === index;
    }).sort(function (a,b) { return a-b; }) : speeds.slice();
  };
  bridge.setSpeed = function (rate) {
    if (browser) {
      if (browserRates.indexOf(rate) < 0) return Promise.reject(failure());
      video.playbackRate = rate;
      if (video.playbackRate !== rate) return Promise.reject(failure());
      notify(); return Promise.resolve(snapshot());
    }
    if (fractional.indexOf(rate) >= 0) return available() ? useBrowser(rate) : Promise.reject(failure());
    return native.setSpeed(rate);
  };
  bridge.getTracks = function () { return browser ? [] : native.getTracks(); };
  bridge.selectTrack = function (type, index) { return browser ? Promise.reject(failure()) : native.selectTrack(type, index); };
  bridge.setSubtitlesEnabled = function (enabled) { return browser && !enabled ? Promise.resolve(snapshot()) : native.setSubtitlesEnabled(enabled); };
  bridge.setDisplayMode = function (value) {
    mode = value; video.style.objectFit = value === 'PLAYER_DISPLAY_MODE_FULL_SCREEN' ? 'cover' : 'contain';
    return browser ? Promise.resolve(value) : native.setDisplayMode(value);
  };
  bridge.setRect = function (x, y, width, height) {
    var result = native.setRect(x, y, width, height);
    video.style.left = x + 'px'; video.style.top = y + 'px';
    video.style.width = width + 'px'; video.style.height = height + 'px';
    return result;
  };
  if (typeof native.getQualityOptions === 'function') bridge.getQualityOptions = function () {
    return browser ? [{ value:'auto', label:'Auto' }] : native.getQualityOptions();
  };
  if (typeof native.setQuality === 'function') bridge.setQuality = function (quality) {
    return browser ? quality === 'auto' ? Promise.resolve(snapshot()) : Promise.reject(failure()) : native.setQuality(quality);
  };
  return bridge;
}));
