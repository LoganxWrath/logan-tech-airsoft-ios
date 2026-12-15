import Foundation

enum InjectedBridgeJS {
    static func buildScript(isCIMode: Bool, isCIAdvanced: Bool, ciLanguage: String?) -> String {
        let ciFlag = isCIMode ? "true" : "false"
        let ciModeValue = isCIAdvanced ? "adv" : "base"
        let ciLangJS: String
        if let lang = ciLanguage, !lang.isEmpty {
            ciLangJS = "localStorage.setItem('lt_lang', '\(lang)');"
        } else {
            ciLangJS = ""
        }

        return """
        (function() {
          'use strict';
          if (window.__LT_IOS_NATIVE__) return;
          window.__LT_IOS_NATIVE__ = true;

          function postNative(payload) {
            try {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.loganBridge) {
                window.webkit.messageHandlers.loganBridge.postMessage(payload);
              }
            } catch (_) {}
          }

          // 1. CI safe mode: never touch the production Firebase database during automated Simulator runs.
          var IS_CI = \(ciFlag);
          try {
            if (IS_CI) {
              localStorage.setItem('lt_onboarded', '1');
              localStorage.setItem('lt_fb', 'https://ci.invalid');
              localStorage.setItem('lt_callsign', 'VIPER-IOS');
              localStorage.setItem('lt_room', 'CI-SIM');
              localStorage.setItem('lt_team', 'ALPHA');
              localStorage.setItem('lt_mode', '\(ciModeValue)');
              \(ciLangJS)
            }
            // Hide the Safari-only permission banner inside the native iOS app.
            localStorage.setItem('lt_iostip', '1');
            localStorage.setItem('lt_compass', 'granted');
          } catch (_) {}

          function injectHideStyle() {
            var root = document.head || document.documentElement;
            if (!root || document.getElementById('__lt_ios_style')) return;
            var st = document.createElement('style');
            st.id = '__lt_ios_style';
            st.textContent = '#permTip { display: none !important; }';
            root.appendChild(st);
          }
          injectHideStyle();
          document.addEventListener('DOMContentLoaded', injectHideStyle, { once: true });

          // 2. Native GPS bridge replacing navigator.geolocation (no repeated Safari prompts, works in background).
          var geoWatchers = {};
          var geoOnceQueue = [];
          var nextWatchId = 1;
          var lastPosition = null;

          function makePosition(d) {
            return {
              coords: {
                latitude: d.lat,
                longitude: d.lng,
                accuracy: d.acc || 5,
                altitude: d.alt != null ? d.alt : null,
                altitudeAccuracy: null,
                heading: (d.heading != null && d.heading >= 0) ? d.heading : null,
                speed: (d.speed != null && d.speed >= 0) ? d.speed : null
              },
              timestamp: d.ts || Date.now()
            };
          }

          window.__ltNativeGeoFix = function(lat, lng, acc, alt, heading, speed, ts) {
            var pos = makePosition({ lat: lat, lng: lng, acc: acc, alt: alt, heading: heading, speed: speed, ts: ts });
            lastPosition = pos;
            while (geoOnceQueue.length > 0) {
              var cb = geoOnceQueue.shift();
              try { cb(pos); } catch (_) {}
            }
            var ids = Object.keys(geoWatchers);
            for (var i = 0; i < ids.length; i++) {
              var w = geoWatchers[ids[i]];
              if (w && typeof w.ok === 'function') {
                try { w.ok(pos); } catch (_) {}
              }
            }
          };

          window.__ltNativeGeoError = function(code, message) {
            var err = { code: code || 2, message: message || 'Location unavailable', PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 };
            var ids = Object.keys(geoWatchers);
            for (var i = 0; i < ids.length; i++) {
              var w = geoWatchers[ids[i]];
              if (w && typeof w.err === 'function') {
                try { w.err(err); } catch (_) {}
              }
            }
          };

          var nativeGeolocation = {
            getCurrentPosition: function(success, error, _opts) {
              if (typeof success !== 'function') return;
              if (lastPosition && (Date.now() - lastPosition.timestamp < 8000)) {
                setTimeout(function() { try { success(lastPosition); } catch (_) {} }, 0);
                postNative({ type: 'geoOnce' });
                return;
              }
              geoOnceQueue.push(success);
              postNative({ type: 'geoOnce' });
              setTimeout(function() {
                var idx = geoOnceQueue.indexOf(success);
                if (idx !== -1) {
                  geoOnceQueue.splice(idx, 1);
                  if (lastPosition) {
                    try { success(lastPosition); } catch (_) {}
                  } else if (typeof error === 'function') {
                    try { error({ code: 3, message: 'Timeout' }); } catch (_) {}
                  }
                }
              }, 9500);
            },
            watchPosition: function(success, error, _opts) {
              var id = nextWatchId++;
              geoWatchers[id] = { ok: success, err: error };
              var saver = false;
              try { saver = localStorage.getItem('lt_saver') === '1'; } catch (_) {}
              postNative({ type: 'geoStart', saver: saver });
              if (lastPosition && typeof success === 'function') {
                setTimeout(function() { try { success(lastPosition); } catch (_) {} }, 0);
              }
              return id;
            },
            clearWatch: function(id) {
              delete geoWatchers[id];
            }
          };

          try {
            Object.defineProperty(navigator, 'geolocation', {
              get: function() { return nativeGeolocation; },
              configurable: true
            });
          } catch (_) {
            navigator.geolocation = nativeGeolocation;
          }

          // 3. Compass & Motion: remove requestPermission so web-pwa starts listening immediately without pop-ups,
          //    and trigger the saved native WebKit permission hook on first tap (auto-granted by WKUIDelegate).
          var origOrientReq = (typeof DeviceOrientationEvent !== 'undefined' && typeof DeviceOrientationEvent.requestPermission === 'function')
            ? DeviceOrientationEvent.requestPermission.bind(DeviceOrientationEvent)
            : null;
          var origMotionReq = (typeof DeviceMotionEvent !== 'undefined' && typeof DeviceMotionEvent.requestPermission === 'function')
            ? DeviceMotionEvent.requestPermission.bind(DeviceMotionEvent)
            : null;

          try {
            if (typeof DeviceOrientationEvent !== 'undefined' && 'requestPermission' in DeviceOrientationEvent) {
              delete DeviceOrientationEvent.requestPermission;
            }
          } catch (_) {}
          try {
            if (typeof DeviceMotionEvent !== 'undefined' && 'requestPermission' in DeviceMotionEvent) {
              delete DeviceMotionEvent.requestPermission;
            }
          } catch (_) {}

          var motionActivated = false;
          function activateMotionOnFirstGesture() {
            if (motionActivated) return;
            motionActivated = true;
            ['touchend', 'pointerdown', 'click'].forEach(function(ev) {
              window.removeEventListener(ev, activateMotionOnFirstGesture, true);
            });
            if (origOrientReq) { try { origOrientReq().catch(function() {}); } catch (_) {} }
            if (origMotionReq) { try { origMotionReq().catch(function() {}); } catch (_) {} }
          }
          ['touchend', 'pointerdown', 'click'].forEach(function(ev) {
            window.addEventListener(ev, activateMotionOnFirstGesture, true);
          });

          // Native CLHeading fallback so the player's cone points accurately even before the first screen tap.
          window.__ltNativeHeading = function(deg) {
            if (typeof deg !== 'number' || isNaN(deg) || deg < 0) return;
            if (typeof window.applyHeading === 'function') {
              try { window.applyHeading(deg); } catch (_) {}
            }
          };

          // 4. Tactical vibration polyfill (Core Haptics on iPhone).
          navigator.vibrate = function(pattern) {
            var arr = [];
            if (typeof pattern === 'number') {
              arr = [Math.max(0, Math.round(pattern))];
            } else if (Array.isArray(pattern)) {
              for (var i = 0; i < pattern.length; i++) {
                arr.push(Math.max(0, Math.round(Number(pattern[i]) || 0)));
              }
            }
            if (arr.length > 0) {
              postNative({ type: 'vibrate', pattern: arr });
            }
            return true;
          };

          // 5. Battery polyfill so squadmates see the iPhone operator's battery percentage.
          var batteryObj = {
            level: 1.0,
            charging: false,
            _listeners: [],
            addEventListener: function(type, fn) {
              if ((type === 'levelchange' || type === 'chargingchange') && typeof fn === 'function') {
                this._listeners.push(fn);
              }
            },
            removeEventListener: function(_type, fn) {
              this._listeners = this._listeners.filter(function(f) { return f !== fn; });
            }
          };
          window.__ltNativeBattery = function(level, charging) {
            if (typeof level === 'number' && level >= 0 && level <= 1) {
              batteryObj.level = level;
            }
            batteryObj.charging = !!charging;
            for (var i = 0; i < batteryObj._listeners.length; i++) {
              try { batteryObj._listeners[i](); } catch (_) {}
            }
          };
          navigator.getBattery = function() {
            postNative({ type: 'batteryQuery' });
            return Promise.resolve(batteryObj);
          };

          // 6. Session sync to Swift so background GPS + SOS/Order notifications use the exact room & token.
          function syncSessionToNative() {
            try {
              postNative({
                type: 'syncSession',
                lt_room: localStorage.getItem('lt_room') || 'ALFA-42',
                lt_pid: localStorage.getItem('lt_pid') || '',
                lt_callsign: localStorage.getItem('lt_callsign') || 'GHOST',
                lt_team: localStorage.getItem('lt_team') || 'ALPHA',
                lt_refresh: localStorage.getItem('lt_refresh') || '',
                lt_fb: localStorage.getItem('lt_fb') || '',
                lt_saver: localStorage.getItem('lt_saver') || '0',
                lt_lang: localStorage.getItem('lt_lang') || 'en'
              });
            } catch (_) {}
          }

          try {
            var origSetItem = Storage.prototype.setItem;
            Storage.prototype.setItem = function(k, v) {
              origSetItem.call(this, k, v);
              if (typeof k === 'string' && k.indexOf('lt_') === 0) {
                syncSessionToNative();
              }
            };
          } catch (_) {}

          document.addEventListener('DOMContentLoaded', syncSessionToNative);
          setInterval(syncSessionToNative, 5000);
        })();
        """
    }
}
