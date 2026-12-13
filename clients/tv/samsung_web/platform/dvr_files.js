(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = { create: factory };
  else root.TVBroSamsungDvrFiles = { create: factory };
}(typeof window !== 'undefined' ? window : this, function (environment) {
  'use strict';
  var tizen = environment.tizen, name = 'tvbro_dvr_v1', virtualDirectory = 'wgt-private/' + name;
  var permitted = /^rec-[0-9]+-[0-9]+$/, blockSize = 188 * 128;
  var directoryFlight;
  var later = environment.setTimeout || setTimeout, clear = environment.clearTimeout || clearTimeout;

  function available() {
    return !!(tizen && tizen.filesystem && typeof tizen.filesystem.resolve === 'function' &&
      tizen.systeminfo && typeof tizen.systeminfo.getPropertyValue === 'function');
  }
  function ioError() {
    var error = new Error('Recording storage could not be opened.');
    error.code = 'dvr_storage'; return error;
  }
  function isMissing(error) { return error && error.name === 'NotFoundError'; }
  function native(operation, disposeLate) {
    return new Promise(function (resolve, reject) {
      var done = false;
      var timer = later(function () { complete(ioError()); }, 5000);
      function complete(error, value) {
        if (done) { if (!error && disposeLate) disposeLate(value); return; }
        done = true; clear(timer);
        if (error) reject(error); else resolve(value);
      }
      try { operation(function (value) { complete(null, value); }, function () { complete(ioError()); }); }
      catch (_) { complete(ioError()); }
    });
  }
  function directory() {
    if (!available()) return Promise.reject(ioError());
    if (directoryFlight) return directoryFlight;
    directoryFlight = native(function (ok, fail) {
      tizen.filesystem.resolve('wgt-private', ok, fail, 'rw');
    }).then(function (base) {
      var dir;
      try { dir = base.resolve(name); } catch (error) {
        if (!isMissing(error)) throw ioError();
        dir = base.createDirectory(name);
      }
      if (!dir || !dir.isDirectory) throw ioError();
      return dir;
    }).catch(function (error) { directoryFlight = null; throw error; });
    return directoryFlight;
  }
  function filename(id) {
    if (typeof id !== 'string' || !permitted.test(id) || id.length > 50) throw ioError();
    return id + '.ts';
  }
  function file(id, create) {
    return directory().then(function (dir) {
      var target = filename(id), found;
      try { found = dir.resolve(target); }
      catch (error) { if (create && isMissing(error)) found = dir.createFile(target); else throw ioError(); }
      if (!found || found.isDirectory || found.name !== target) throw ioError();
      return found;
    });
  }
  function close(stream) { try { stream.close(); } catch (_) {} }
  function append(id, buffer) {
    var data = new Uint8Array(buffer);
    if (!data.length || data.length % 188) return Promise.reject(ioError());
    return file(id, true).then(function (target) {
      return native(function (ok, fail) { target.openStream('a', ok, fail); }, close);
    }).then(function (stream) {
      return new Promise(function (resolve, reject) {
        var offset = 0;
        function write() {
          try {
            var chunk = data.subarray(offset, offset + blockSize);
            stream.writeBytes(Array.prototype.slice.call(chunk));
            offset += chunk.length;
            if (offset >= data.length) { stream.close(); resolve(); }
            else later(write, 0);
          } catch (_) { close(stream); reject(ioError()); }
        }
        write();
      });
    });
  }
  function validUri(uri) {
    if (typeof uri !== 'string' || !/^file:\/{3}/i.test(uri) || /[?#\\]/.test(uri)) throw ioError();
    return uri;
  }
  return {
    available: available,
    append: append,
    size: function (id) { return file(id, false).then(function (target) { return Number(target.fileSize) || 0; }); },
    url: function (id) { return file(id, false).then(function (target) { return validUri(target.toURI()); }); },
    directoryUrl: function () { return directory().then(function (dir) { return validUri(dir.toURI()); }); },
    remove: function (id) {
      return directory().then(function (dir) {
        var target = filename(id);
        try { dir.resolve(target); } catch (error) {
          if (isMissing(error)) return;
          throw ioError();
        }
        return native(function (ok, fail) { dir.deleteFile(virtualDirectory + '/' + target, ok, fail); });
      });
    },
    free: function () {
      return native(function (ok, fail) { tizen.systeminfo.getPropertyValue('STORAGE', ok, fail); }).then(function (storage) {
        var internal = (storage.units || []).filter(function (unit) { return unit.type === 'INTERNAL' && !unit.isRemovable; })[0];
        var bytes = internal && Number(internal.availableCapacity);
        return isFinite(bytes) && bytes >= 0 ? bytes : null;
      }).catch(function () { return null; });
    }
  };
}));
