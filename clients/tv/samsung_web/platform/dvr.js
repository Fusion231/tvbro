(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory;
  else root.TVBroSamsungDvr = factory;
}(typeof window !== 'undefined' ? window : this, (function () {
  'use strict';
  var mib = 1024 * 1024, reserve = 64 * mib, quota = 2 * 1024 * mib, maximumSegment = 8 * mib;
  var recordingId = /^rec-[0-9]+-[0-9]+$/;
  var scheduleId = /^sch-[0-9]+-[0-9]+$/;

  function failure(code, message) {
    var error = new Error(message); error.code = code; return error;
  }
  function mediaUrl(text, base) {
    var url = new URL(text, base);
    if (!/^https?:$/.test(url.protocol) || url.username || url.password) throw failure('dvr_format', 'Unsupported recording URL.');
    url.hash = '';
    return url;
  }
  function parsePlaylist(body, base) {
    if (typeof body !== 'string' || body.length > 512 * 1024 || !/^\s*#EXTM3U(?:\s|$)/.test(body)) {
      throw failure('dvr_format', 'Recording requires an HLS playlist with MPEG-TS audio and video.');
    }
    var lines = body.split(/\r?\n/), sequence = 0, target = 6, complete = false, duration = null, bandwidth = null;
    var segments = [], variants = [];
    lines.forEach(function (line) {
      line = line.trim();
      if (!line || line === '#EXTM3U') return;
      if (line.indexOf('#EXT-X-KEY:') === 0 && !/^#EXT-X-KEY:METHOD=NONE(?:,|$)/.test(line)) {
        throw failure('dvr_format', 'Encrypted streams cannot be recorded on this TV.');
      }
      if (/^#EXT-X-(?:MAP|BYTERANGE|PART|SKIP):/.test(line) || line === '#EXT-X-DISCONTINUITY' ||
          /^#EXT-X-MEDIA:.*\bTYPE=AUDIO(?:,|$)/.test(line)) {
        throw failure('dvr_format', 'This HLS recording format is unsupported on this TV.');
      }
      if (line.indexOf('#EXT-X-MEDIA-SEQUENCE:') === 0) sequence = Number(line.slice(22));
      else if (line.indexOf('#EXT-X-TARGETDURATION:') === 0) target = Number(line.slice(22));
      else if (line.indexOf('#EXT-X-STREAM-INF:') === 0) bandwidth = Number((/(?:[:,])BANDWIDTH=(\d+)/.exec(line) || [])[1]) || Infinity;
      else if (line.indexOf('#EXTINF:') === 0) duration = Number(line.slice(8).split(',')[0]);
      else if (line === '#EXT-X-ENDLIST') complete = true;
      else if (line.charAt(0) !== '#') {
        var url = mediaUrl(line, base).href;
        if (bandwidth !== null) { variants.push({ bandwidth: bandwidth, url: url }); bandwidth = null; }
        else if (duration > 0 && isFinite(duration) && duration <= 600 && Number.isSafeInteger(sequence) && sequence >= 0) {
          segments.push({ id: sequence++, duration: duration, url: url }); duration = null;
        } else throw failure('dvr_format', 'Invalid MPEG-TS recording segment.');
      }
    });
    if (variants.length && !segments.length) {
      variants.sort(function (a, b) { return a.bandwidth - b.bandwidth; });
      return { variant: variants[0].url };
    }
    if (!segments.length || segments.length > 1000 || !(target > 0) || !isFinite(target)) throw failure('dvr_format', 'Invalid recording playlist.');
    return { segments: segments, target: Math.max(2, Math.min(60, target)), complete: complete };
  }

  function create(options) {
    var time = options.now || Date.now, later = options.setTimeout || setTimeout, clear = options.clearTimeout || clearTimeout;
    var storage = options.storage, capture = null, starting = false, timer = null, counter = 0, state, initialized;
    var work = Promise.resolve();
    function enqueue(operation) {
      var result = work.then(operation);
      work = result.catch(function () {});
      return result;
    }
    function copy(value) { return JSON.parse(JSON.stringify(value)); }
    function save() { return Promise.resolve(options.saveState(copy(state))); }
    function now() { return Math.floor(time()); }
    function ownerId() {
      var context = options.context();
      return context && typeof context.id === 'string' && context.id || null;
    }
    function nextId(prefix) {
      var ids = state.recordings.concat(state.schedules).map(function (row) { return row.id; }), id;
      do { id = prefix + '-' + now() + '-' + (++counter); } while (ids.indexOf(id) >= 0);
      return id;
    }
    function boundedText(value, length) { return typeof value === 'string' && value.length <= length ? value : ''; }
    function identity(input, owner) {
      if (!owner || !boundedText(input.sourceId, 200) || !boundedText(input.channelId, 300)) throw failure('dvr_channel', 'Select a channel to record.');
      return { owner: owner, sourceId: input.sourceId, channelId: input.channelId, title: boundedText(input.title, 160) || 'Recording' };
    }
    function initialize() {
      if (initialized) return initialized;
      initialized = Promise.resolve(options.getState()).then(function (saved) {
        state = { recordings: [], schedules: [] };
        saved = saved || {};
        state.recordings = (Array.isArray(saved.recordings) ? saved.recordings : []).filter(function (row) { return row && recordingId.test(row.id); });
        state.schedules = (Array.isArray(saved.schedules) ? saved.schedules : []).filter(function (row) { return row && scheduleId.test(row.id); });
        var repairs = state.recordings.filter(function (row) { return row.status === 'recording'; }).map(function (row) {
          return storage.size(row.id).catch(function () { return 0; }).then(function (bytes) {
            row.bytes = Math.floor(bytes / 188) * 188; row.status = row.bytes ? 'interrupted' : 'failed';
          });
        });
        state.schedules.forEach(function (row) {
          if (row.status === 'recording') { row.status = 'interrupted'; repairs.push(Promise.resolve()); }
        });
        return repairs.length ? Promise.all(repairs).then(save) : undefined;
      });
      return initialized;
    }
    function arm() {
      if (timer !== null) clear(timer);
      timer = null;
      if (!state || !storage.available()) return;
      var deadline = capture ? Math.min(capture.next, capture.schedule ? capture.schedule.endAt : Infinity) : Infinity;
      var owner = ownerId();
      state.schedules.forEach(function (row) {
        if (row.owner === owner && row.status === 'scheduled') deadline = Math.min(deadline, row.startAt);
      });
      if (isFinite(deadline)) timer = later(function () {
        timer = null; tick().catch(function () {});
      }, Math.max(1, Math.min(2147483647, deadline - now())));
    }
    function safeHeaders(stream, target) {
      var headers = stream.headers || {};
      if (Object.keys(headers).length && mediaUrl(stream.url).origin !== mediaUrl(target).origin) return {};
      return headers;
    }
    function request(session, url, binary, stream) {
      return options.request(url, { binary: binary, stream: stream === true, limit: binary ? maximumSegment : 512 * 1024,
        headers: safeHeaders(session.stream, url) }).then(function (response) {
        var status = response && response.status;
        if (status >= 400) throw failure('dvr_network', 'The recording request failed (HTTP ' + status + ').');
        if (!response || response.errorKind || (stream ? !response.bodyStream : binary ? !response.bodyBuffer : typeof response.body !== 'string')) {
          throw failure('dvr_network', 'The recording request did not complete.');
        }
        return response;
      });
    }
    function allBytes() { return state.recordings.reduce(function (total, row) { return total + (row.bytes || 0); }, 0); }
    function availableBytes(used, free) {
      return free === null ? 0 : Math.max(0, Math.min(quota - used, free - reserve));
    }
    function appendPackets(session, bytes) {
      if (!bytes.length || bytes.length > maximumSegment || bytes.length % 188) throw failure('dvr_format', 'This stream does not use 188-byte MPEG-TS packets.');
      for (var index = 0; index < bytes.length; index += 188) {
        if (bytes[index] !== 0x47 || bytes[index + 3] & 0xc0) throw failure('dvr_format', 'Invalid or scrambled MPEG-TS recording segment.');
      }
      return storage.free().then(function (free) {
        if (bytes.length > availableBytes(allBytes(), free)) {
          throw failure('dvr_space', 'Recording stopped because the TV is low on storage.');
        }
        var buffer = bytes.byteOffset === 0 && bytes.byteLength === bytes.buffer.byteLength ? bytes.buffer :
          bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
        return storage.append(session.row.id, buffer).then(function () {
          session.row.bytes += bytes.length;
        });
      });
    }
    function append(session, segment) {
      return request(session, segment.url, true).then(function (result) {
        return appendPackets(session, new Uint8Array(result.bodyBuffer)).then(function () {
          session.row.duration += segment.duration; session.last = segment.id;
        });
      });
    }
    function repeat(schedule) {
      if (!schedule.repeat.length) return;
      var next = new Date(schedule.startAt), duration = schedule.endAt - schedule.startAt;
      while (next.getTime() <= now() || schedule.repeat.indexOf(next.getDay()) < 0 || next.getTime() === schedule.startAt) {
        next.setDate(next.getDate() + 1);
      }
      state.schedules.push(Object.assign({}, schedule, { id: nextId('sch'), startAt: next.getTime(), endAt: next.getTime() + duration,
        status: 'scheduled', recordingId: null }));
    }
    function closeBody(session) {
      if (session.body && !session.bodyClosed) {
        session.bodyClosed = true; session.body.close();
      }
    }
    function notifyCapture(active) {
      if (typeof options.onCapture !== 'function') return;
      try { options.onCapture(active); } catch (_) {}
    }
    function end(session, status, error) {
      session.ended = true;
      if (capture === session) capture = null;
      closeBody(session); session.body = null;
      session.row.status = session.row.bytes ? status : status === 'complete' ? 'failed' : status;
      if (error) session.row.reason = error.code || 'dvr_network';
      if (session.schedule) {
        session.schedule.status = session.row.status;
        repeat(session.schedule);
      }
      notifyCapture(false);
      return save().catch(save);
    }
    function appendNext(session) {
      if (session.stopStatus) return end(session, session.stopStatus);
      var segment = session.pending.shift();
      return (segment ? append(session, segment) : Promise.resolve()).then(function () {
        if (session.stopStatus) return end(session, session.stopStatus);
        if (session.schedule && now() >= session.schedule.endAt || session.complete && !session.pending.length) return end(session, 'complete');
        session.next = session.pending.length ? now() : now() + session.target * 1000;
      });
    }
    function cycle(session, variants) {
      if (session.pending.length) return appendNext(session);
      return request(session, session.url, false).then(function (response) {
        var parsed = parsePlaylist(response.body, response.url || session.url);
        if (parsed.variant) {
          if (variants >= 1) throw failure('dvr_format', 'Nested HLS variants are unavailable for recordings.');
          session.url = parsed.variant; return cycle(session, variants + 1);
        }
        // A live start begins at the latest complete segment. The HLS root
        // catalogue and the source are not reloaded while recording.
        var segments = session.last === null && !parsed.complete ? parsed.segments.slice(-1) : parsed.segments.filter(function (seg) {
          return session.last === null || seg.id > session.last;
        });
        if (segments.length && session.last !== null && segments[0].id !== session.last + 1) {
          throw failure('dvr_gap', 'The recording was interrupted by a gap in the stream.');
        }
        session.pending = segments;
        session.complete = parsed.complete;
        session.target = parsed.target;
        return appendNext(session);
      });
    }
    function tsCycle(session) {
      var ready = session.body ? Promise.resolve() : request(session, session.url, true, true).then(function (response) {
        session.body = response.bodyStream;
      });
      return ready.then(function () { return session.body.next(); }).then(function (chunk) {
        if (!chunk) return end(session, 'complete');
        if (!(chunk instanceof Uint8Array) || chunk.length + session.remaining.length > maximumSegment) {
          throw failure('dvr_format', 'Invalid MPEG-TS recording stream.');
        }
        var merged = new Uint8Array(session.remaining.length + chunk.length);
        merged.set(session.remaining); merged.set(chunk, session.remaining.length);
        var packets = merged.length - merged.length % 188;
        session.remaining = merged.slice(packets);
        return (packets ? appendPackets(session, merged.subarray(0, packets)) : Promise.resolve()).then(function () {
          session.row.duration = Math.max(0, (now() - session.row.startedAt) / 1000);
          session.next = now();
        });
      });
    }
    function updateCapture(session) {
      return (session.isTs ? tsCycle(session) : cycle(session, 0)).catch(function (error) {
        if (session.ended) throw error;
        if (session.stopStatus) return end(session, session.stopStatus);
        return end(session, session.row.bytes ? 'interrupted' : 'failed', error).then(function () { throw error; });
      });
    }
    function startFor(input, owner, schedule) {
      if (capture) throw failure('dvr_busy', 'A recording is already active.');
      if (!storage.available()) throw failure('dvr_unavailable', 'Recording storage is unavailable on this TV.');
      var channel = identity(input, owner);
      if (ownerId() !== owner) throw failure('dvr_channel', 'The recording profile is unavailable.');
      if (state.recordings.length >= 100) throw failure('dvr_space', 'Delete a recording before making another.');
      starting = true;
      return storage.free().then(function (free) {
        if (availableBytes(allBytes(), free) < 188) throw failure('dvr_space', 'There is not enough space to start a recording.');
        if (options.beforeCapture) return options.beforeCapture(!!schedule);
      }).then(function () {
        return options.resolve(channel.sourceId, channel.channelId, owner, !!schedule);
      }).then(function (stream) {
        if (!stream || !stream.url || ownerId() !== owner) throw failure('dvr_channel', 'The recording channel is unavailable.');
        var url = mediaUrl(stream.url);
        var row = Object.assign(channel, { id: nextId('rec'), startedAt: now(), status: 'recording', bytes: 0, duration: 0 });
        var session = { row: row, url: url.href, last: null, next: now(), stream: stream, schedule: schedule || null,
          isTs: /\.ts$/i.test(url.pathname), body: null, remaining: new Uint8Array(0), pending: [] };
        state.recordings.push(row);
        if (schedule) { schedule.status = 'recording'; schedule.recordingId = row.id; }
        capture = session;
        return save().catch(function (error) {
          capture = null; state.recordings.pop();
          if (schedule) { schedule.status = 'scheduled'; schedule.recordingId = null; }
          throw error;
        }).then(function () {
          notifyCapture(true);
          return updateCapture(session);
        }).then(function () { return copy(row); });
      }).then(function (value) {
        starting = false; return value;
      }, function (error) {
        starting = false; throw error;
      });
    }
    function tick() {
      return enqueue(function () {
        return initialize().then(function () {
          if (capture && capture.schedule && now() >= capture.schedule.endAt) return end(capture, 'complete');
          if (capture && now() >= capture.next) return updateCapture(capture).catch(function () {});
          var owner = ownerId();
          var next = state.schedules.filter(function (row) { return row.owner === owner && row.status === 'scheduled' && row.startAt <= now(); })
            .sort(function (a, b) { return a.startAt - b.startAt; })[0];
          if (!next) return;
          if (next.endAt <= now() || capture) {
            next.status = next.endAt <= now() ? 'missed' : 'conflict'; repeat(next); return save();
          }
          return Promise.resolve(next.repeat.length ? options.canRepeat() : true).then(function (allowed) {
            if (!allowed) throw failure('dvr_repeat', 'Recurring recordings require Supporter.');
            return startFor(next, owner, next);
          }).catch(function (error) {
            if (next.status !== 'scheduled') return;
            next.status = error.code === 'dvr_busy' ? 'conflict' : 'failed'; next.reason = error.code || 'dvr_network';
            if (error.code !== 'dvr_repeat') repeat(next);
            return save();
          });
        }).then(arm, function (error) { arm(); throw error; });
      });
    }
    function owned(rows, id) {
      var owner = ownerId();
      var row = rows.filter(function (item) { return owner && item.owner === owner && item.id === id; })[0];
      if (!row) throw failure('dvr_unavailable', 'This recording is unavailable.');
      return row;
    }
    function run(action) {
      return enqueue(function () {
        return initialize().then(action).then(function (value) { arm(); return value; }, function (error) { arm(); throw error; });
      });
    }
    return {
      available: storage.available,
      tick: tick,
      list: function () { return run(function () {
        var owner = ownerId();
        return storage.free().then(function (free) {
          var used = allBytes();
          return copy({ recordings:state.recordings.filter(function (row) { return row.owner === owner; }).reverse(),
            schedules:state.schedules.filter(function (row) { return row.owner === owner; }).reverse(),
            quota:{usedBytes:used,limitBytes:used + availableBytes(used, free)} });
        });
      }); },
      start: function (input) { return run(function () { return startFor(input, ownerId(), null); }); },
      stop: function (interrupted) {
        if (capture && (interrupted || ownerId() === capture.row.owner)) {
          capture.stopStatus = interrupted || capture.schedule ? 'interrupted' : 'complete';
          closeBody(capture);
        }
        return run(function () {
          if (!capture) return;
          if (!interrupted && ownerId() !== capture.row.owner) throw failure('dvr_unavailable', 'This recording is unavailable.');
          return end(capture, interrupted || capture.schedule ? 'interrupted' : 'complete');
        });
      },
      isRecording: function () { return starting || !!capture; },
      playbackUrl: function (id) { return run(function () {
        var row = owned(state.recordings, id);
        if (row.status === 'recording' || !row.bytes) throw failure('dvr_unavailable', 'This recording is not ready.');
        return storage.url(row.id);
      }); },
      remove: function (id) { return run(function () {
        var row = owned(state.recordings, id);
        if (row.status === 'recording') throw failure('dvr_busy', 'Stop the recording before deleting it.');
        return storage.remove(row.id).then(function () { state.recordings.splice(state.recordings.indexOf(row), 1); return save(); });
      }); },
      schedule: function (input) { return run(function () {
        if (!storage.available()) throw failure('dvr_unavailable', 'Recording storage is unavailable on this TV.');
        var channel = identity(input, ownerId()), startAt = Number(input.startAt), endAt = Number(input.endAt);
        var days = Array.isArray(input.repeat) ? input.repeat.filter(function (day, index, list) {
          return Number.isInteger(day) && day >= 0 && day <= 6 && list.indexOf(day) === index;
        }) : [];
        if (!Number.isSafeInteger(startAt) || !Number.isSafeInteger(endAt) || startAt < now() ||
            endAt <= startAt || endAt - startAt > 12 * 3600000 || startAt - now() > 366 * 86400000) {
          throw failure('dvr_schedule', 'Choose a future recording time and an end time after it.');
        }
        if (state.schedules.some(function (row) {
          return row.status === 'scheduled' && row.startAt < endAt && row.endAt > startAt;
        })) throw failure('dvr_overlap', 'Recording schedules overlap.');
        if (state.schedules.filter(function (row) { return row.status === 'scheduled'; }).length >= 50) {
          throw failure('dvr_schedule', 'There are too many scheduled recordings.');
        }
        return Promise.resolve(days.length ? options.canRepeat() : true).then(function (allowed) {
          if (!allowed) throw failure('dvr_repeat', 'Recurring recordings require Supporter.');
          var row = Object.assign(channel, { id: nextId('sch'), startAt: startAt, endAt: endAt, repeat: days, status: 'scheduled', recordingId: null });
          state.schedules.push(row); return save().then(function () { return copy(row); });
        });
      }); },
      cancel: function (id) { return run(function () {
        var row=owned(state.schedules,id);
        if (row.status === 'recording') throw failure('dvr_busy', 'Stop the recording before cancelling its schedule.');
        row.status='cancelled'; return save();
      }); }
    };
  }
  return { create: create, parsePlaylist: parsePlaylist };
}())));
