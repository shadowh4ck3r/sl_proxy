import Foundation

/// Anti-fingerprinting for the in-app browser. Everything here is injected as one user script
/// (document start, all frames) that is built from the active User-Agent, so the page sees one
/// consistent device: platform, touch support, screen size, graphics card, canvas and WebGL output,
/// and the same time zone and platform inside Web Workers, Shared Workers and script-created iframes.
enum FingerprintShield {
    static let enabledKey = "browser.antiFingerprint"
    static let seedKey = "browser.fingerprintSeed"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// The profile's seed, created once and kept. Canvas and WebGL noise is derived from it, so the
    /// hash is the same on every reload and changes only when a new profile is created.
    static var seedText: String {
        if let stored = UserDefaults.standard.string(forKey: seedKey) { return stored }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: seedKey)
        return created
    }

    static func newProfile() {
        UserDefaults.standard.set(UUID().uuidString, forKey: seedKey)
    }

    private static func seedNumber() -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in seedText.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return hash
    }

    /// What the page should believe about the device, taken from the active User-Agent.
    struct Identity {
        var platform: String?
        var touchPoints: Int?
        var vendor: String?
        var gpuVendor: String?
        var gpuRenderer: String?
        var screenWidth: Int?
        var screenHeight: Int?
        var availHeight: Int?
    }

    static func identity(userAgent: String?, desktop: Bool) -> Identity {
        let ua = userAgent ?? (desktop ? "Macintosh" : "")
        let firefox = ua.contains("Firefox")
        let chromium = !firefox && (ua.contains("Chrome") || ua.contains("Edg/") || ua.contains("OPR/"))
        var vendor: String?
        if chromium {
            vendor = "Google Inc."
        } else if firefox {
            vendor = ""
        } else if ua.contains("Safari") {
            vendor = "Apple Computer, Inc."
        }
        if ua.contains("iPhone") || ua.contains("iPad") { return Identity() }
        if ua.contains("Android") {
            return Identity(platform: "Linux armv8l", touchPoints: nil, vendor: vendor)
        }
        if ua.contains("Windows") {
            return Identity(platform: "Win32", touchPoints: 0, vendor: vendor,
                            gpuVendor: chromium ? "Google Inc. (Intel)" : "Intel",
                            gpuRenderer: chromium
                                ? "ANGLE (Intel, Intel(R) UHD Graphics 630 Direct3D11 vs_5_0 ps_5_0, D3D11)"
                                : "ANGLE (Intel, Intel(R) UHD Graphics 630 Direct3D11 vs_5_0 ps_5_0)",
                            screenWidth: 1920, screenHeight: 1080, availHeight: 1040)
        }
        if ua.contains("Macintosh") {
            return Identity(platform: "MacIntel", touchPoints: 0, vendor: vendor,
                            gpuVendor: chromium ? "Google Inc. (Intel)" : "Intel Inc.",
                            gpuRenderer: chromium ? "ANGLE (Intel Inc., Intel Iris OpenGL Engine, OpenGL 4.1)"
                                                  : "Intel Iris OpenGL Engine",
                            screenWidth: 1440, screenHeight: 900, availHeight: 875)
        }
        if ua.contains("Linux") || ua.contains("X11") {
            return Identity(platform: "Linux x86_64", touchPoints: 0, vendor: vendor,
                            gpuVendor: chromium ? "Google Inc. (Intel)" : "Intel",
                            gpuRenderer: chromium
                                ? "ANGLE (Intel, Mesa Intel(R) UHD Graphics 620 (KBL GT2), OpenGL 4.6)"
                                : "Mesa Intel(R) UHD Graphics 620 (KBL GT2)",
                            screenWidth: 1920, screenHeight: 1080, availHeight: 1080)
        }
        return Identity(vendor: vendor)
    }

    /// Finds an IANA zone name ("America/New_York") inside the exit-IP time zone script.
    private static func zoneID(in script: String?) -> String? {
        guard let script,
              let regex = try? NSRegularExpression(pattern: #"["']([A-Za-z]+(?:/[A-Za-z0-9_+\-]+)+)["']"#) else {
            return nil
        }
        let range = NSRange(script.startIndex..., in: script)
        for match in regex.matches(in: script, range: range) {
            if let found = Range(match.range(at: 1), in: script) {
                let id = String(script[found])
                if TimeZone(identifier: id) != nil { return id }
            }
        }
        return nil
    }

    private static func config(_ identity: Identity, noise: Bool, workers: Bool, tz: Bool, tzid: String?,
                               prelude: String?, frames: [String]?) -> String {
        let null = NSNull()
        let object: [String: Any] = [
            "seed": Int(seedNumber()),
            "platform": identity.platform ?? null,
            "touch": identity.touchPoints ?? null,
            "vendor": identity.vendor ?? null,
            "gpuVendor": identity.gpuVendor ?? null,
            "gpuRenderer": identity.gpuRenderer ?? null,
            "screenW": identity.screenWidth ?? null,
            "screenH": identity.screenHeight ?? null,
            "availH": identity.availHeight ?? null,
            "noise": noise,
            "workers": workers,
            "tz": tz,
            "tzid": tzid ?? null,
            "prelude": prelude ?? null,
            "frameScripts": frames ?? null
        ]
        let data = try? JSONSerialization.data(withJSONObject: object)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// The user script for the current identity, or nil when nothing needs to be changed.
    /// `timeZoneScript` is the existing exit-IP time zone script, so workers can run the same one.
    /// `extraScripts` are the other page scripts (time zone, WebRTC, location); they are run again in
    /// iframes that are created from script (about:blank, srcdoc) so those frames get every override.
    /// `timeZoneID` is the exit's IANA zone; when nil it is read out of `timeZoneScript`.
    static func script(userAgent: String?, desktop: Bool, timeZoneScript: String?,
                       extraScripts: [String] = [], timeZoneID: String? = nil) -> String? {
        let on = isEnabled
        let identity = on ? identity(userAgent: userAgent, desktop: desktop) : Identity()
        let tz = timeZoneScript != nil
        let tzid = tz ? (timeZoneID ?? zoneID(in: timeZoneScript)) : nil
        let workers = tz || identity.platform != nil
        let hasIdentity = identity.platform != nil || identity.touchPoints != nil || identity.vendor != nil
            || identity.gpuVendor != nil || identity.screenWidth != nil
        guard on || workers || hasIdentity || !extraScripts.isEmpty else { return nil }
        var prelude: String?
        if workers {
            let inner = config(identity, noise: false, workers: false, tz: tz, tzid: tzid, prelude: nil, frames: nil)
            prelude = (timeZoneScript ?? "") + "\n" + template.replacingOccurrences(of: "__CONFIG__", with: inner)
        }
        let outer = config(identity, noise: on, workers: workers, tz: tz, tzid: tzid, prelude: prelude,
                           frames: extraScripts)
        return template.replacingOccurrences(of: "__CONFIG__", with: outer)
    }

    private static let template = #"""
(function () {
  var C = __CONFIG__;
  var G0 = typeof window !== "undefined" ? window : self;
  // Already-installed check shared between script instances: a registry symbol is passed to
  // Function.prototype.toString, which a native one rejects. Nothing is stored on any global.
  var PROBE = Symbol.for("sl.shield.probe");
  var PROBE_TAG = "sl";
  var natives = new WeakMap();
  var origToString = Function.prototype.toString;
  var label = function (name) { return "function " + name + "() { [native code] }"; };

  // Our own frames are named slx_*; they are removed from the stack of any error that passes through.
  var scrub = function (e) {
    try {
      if (e && typeof e.stack === "string" && e.stack.indexOf("slx_") !== -1) {
        var d = Object.getOwnPropertyDescriptor(e, "stack");
        if (d && "value" in d) {
          var kept = e.stack.split("\n").filter(function (l) { return l.indexOf("slx_") === -1; });
          Object.defineProperty(e, "stack", { value: kept.join("\n"), writable: d.writable, enumerable: d.enumerable, configurable: d.configurable });
        }
      }
    } catch (x) {}
    return e;
  };
  var fakeToString = ({ slx_toString() {
    "use strict";
    if (this === PROBE) { return PROBE_TAG; }
    var t = natives.get(this);
    if (t !== undefined) { return t; }
    try { return origToString.call(this); } catch (e) { throw scrub(e); }
  } }).slx_toString;
  Object.defineProperty(fakeToString, "name", { value: "toString", configurable: true });
  natives.set(fakeToString, label("toString"));

  var method = function (name, length, impl) {
    var key = "slx_" + name;
    var holder = { [key](...args) { try { return impl.apply(this, args); } catch (e) { throw scrub(e); } } };
    var fn = holder[key];
    Object.defineProperty(fn, "name", { value: name, configurable: true });
    Object.defineProperty(fn, "length", { value: length, configurable: true });
    natives.set(fn, label(name));
    return fn;
  };
  var getterFn = function (name, impl) {
    var key = "slx_" + name;
    var holder = { get [key]() { try { return impl.call(this); } catch (e) { throw scrub(e); } } };
    var fn = Object.getOwnPropertyDescriptor(holder, key).get;
    Object.defineProperty(fn, "name", { value: "get " + name, configurable: true });
    natives.set(fn, "function get " + name + "() { [native code] }");
    return fn;
  };
  var replace = function (obj, key, impl, length) {
    var d = obj && Object.getOwnPropertyDescriptor(obj, key);
    if (!d || typeof d.value !== "function") { return; }
    var orig = d.value;
    var fn = method(key, length === undefined ? orig.length : length, function slx_call() { return impl.call(this, orig, arguments); });
    Object.defineProperty(obj, key, { value: fn, writable: d.writable, configurable: d.configurable, enumerable: d.enumerable });
  };
  // Replaces an accessor but still runs the original getter first, so a wrong `this` throws the native error.
  var replaceGetter = function (proto, key, value) {
    var d = Object.getOwnPropertyDescriptor(proto, key);
    var og = d && d.get;
    if (!d && !(key in proto)) { return; }
    var fn = getterFn(key, function slx_get() { if (og) { og.call(this); } return value; });
    Object.defineProperty(proto, key, { get: fn, set: undefined, enumerable: d ? d.enumerable : true, configurable: d ? d.configurable : true });
  };
  var fixCtor = function (ctor, name, length) {
    if (typeof ctor !== "function") { return; }
    try {
      Object.defineProperty(ctor, "name", { value: name, configurable: true });
      Object.defineProperty(ctor, "length", { value: length, configurable: true });
    } catch (e) {}
    natives.set(ctor, label(name));
  };

  // Worker boot scripts are cached per script URL + type + seed, so one URL always maps to one blob.
  var bootCache = new Map();
  var preludeURL = null;
  var blobURL = function (text) { return G0.URL.createObjectURL(new G0.Blob([text], { type: "text/javascript" })); };
  var preludeBlob = function () {
    if (!preludeURL) { preludeURL = blobURL(C.prelude); }
    return preludeURL;
  };
  var bootFor = function (abs, type) {
    var key = abs + "|" + type + "|" + C.seed;
    var cached = bootCache.get(key);
    if (cached) { return cached; }
    var text;
    if (type === "module") {
      text = "import " + JSON.stringify(preludeBlob()) + ";import " + JSON.stringify(abs) + ";";
    } else {
      text = C.prelude + "\n;importScripts(" + JSON.stringify(abs) + ");";
    }
    var made = blobURL(text);
    bootCache.set(key, made);
    return made;
  };

  var installed = function (G) {
    try { return G.Function.prototype.toString.call(PROBE) === PROBE_TAG; } catch (e) { return false; }
  };

  var install = function (G) {
    if (installed(G)) { return; }
    try {
      Object.defineProperty(G.Function.prototype, "toString", { value: fakeToString, writable: true, configurable: true, enumerable: false });

      // Time zone: getTimezoneOffset is computed from the zone itself (shortOffset), so it always
      // agrees with the spoofed zone, in the page, in workers and in iframes.
      if (C.tz) {
        var origGetTime = G.Date.prototype.getTime;
        var fmt = null, fmtZone = null, shortOK = true;
        var zoneId = function () {
          if (C.tzid) { return C.tzid; }
          try { return new G.Intl.DateTimeFormat().resolvedOptions().timeZone || null; } catch (e) { return null; }
        };
        var parseOffset = function (text) {
          var m = /([+\-\u2212])(\d{1,2})(?::?(\d{2}))?/.exec(String(text));
          if (!m) { return 0; }
          var mins = parseInt(m[2], 10) * 60 + (m[3] ? parseInt(m[3], 10) : 0);
          return m[1] === "+" ? mins : -mins;
        };
        var viaParts = function (zone, ms) {
          var f = new G.Intl.DateTimeFormat("en-US", { timeZone: zone, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric" });
          var o = {};
          f.formatToParts(ms).forEach(function (p) { o[p.type] = parseInt(p.value, 10); });
          var asUTC = G.Date.UTC(o.year, o.month - 1, o.day, o.hour === 24 ? 0 : o.hour, o.minute, o.second);
          return Math.round((asUTC - Math.floor(ms / 1000) * 1000) / 60000);
        };
        var offsetMinutes = function (ms) {
          var zone = zoneId();
          if (!zone) { return null; }
          if (shortOK) {
            try {
              if (!fmt || fmtZone !== zone) {
                fmt = new G.Intl.DateTimeFormat("en-US", { timeZone: zone, timeZoneName: "shortOffset" });
                fmtZone = zone;
              }
              var parts = fmt.formatToParts(ms);
              for (var i = 0; i < parts.length; i++) {
                if (parts[i].type === "timeZoneName") { return parseOffset(parts[i].value); }
              }
            } catch (e) { shortOK = false; }
          }
          try { return viaParts(zone, ms); } catch (e) { return null; }
        };
        replace(G.Date.prototype, "getTimezoneOffset", function slx_tzo(orig, args) {
          var t = origGetTime.call(this);
          if (t !== t) { return NaN; }
          var off = offsetMinutes(t);
          if (off === null) { return orig.apply(this, args); }
          return 0 - off;
        }, 0);

        // Methods overridden by the time zone script: make them look native.
        ["getFullYear", "getMonth", "getDate", "getDay", "getHours", "getMinutes", "getSeconds",
         "toDateString", "toTimeString", "toString", "toLocaleString", "toLocaleDateString", "toLocaleTimeString"
        ].forEach(function (k) { replace(G.Date.prototype, k, function slx_date(orig, args) { return orig.apply(this, args); }); });
        if (G.Intl) { fixCtor(G.Intl.DateTimeFormat, "DateTimeFormat", 0); }
      }
      ["RTCPeerConnection", "webkitRTCPeerConnection"].forEach(function (k) { if (G[k]) { fixCtor(G[k], k, 0); } });
      var nav = G.navigator;
      var geo = nav && Object.getOwnPropertyDescriptor(nav, "geolocation");
      if (geo && geo.get) { natives.set(geo.get, "function get geolocation() { [native code] }"); }
      var perms = nav && nav.permissions;
      if (perms && Object.prototype.hasOwnProperty.call(perms, "query")) { natives.set(perms.query, label("query")); }

      // Device identity.
      var navProto = Object.getPrototypeOf(nav);
      if (C.platform !== null) { replaceGetter(navProto, "platform", C.platform); }
      if (C.touch !== null) {
        replaceGetter(navProto, "maxTouchPoints", C.touch);
        if (C.touch === 0) {
          try { delete G.TouchEvent; } catch (e) {}
          ["ontouchstart", "ontouchend", "ontouchmove", "ontouchcancel"].forEach(function (k) {
            [G, Object.getPrototypeOf(G), G.Document && G.Document.prototype, G.HTMLElement && G.HTMLElement.prototype,
             G.Element && G.Element.prototype].forEach(function (o) { try { if (o) { delete o[k]; } } catch (e) {} });
          });
        }
      }
      if (C.vendor !== null) { replaceGetter(navProto, "vendor", C.vendor); }

      // Screen size follows the desktop identity.
      if (C.screenW !== null && C.screenH !== null && G.screen) {
        var screenProto = Object.getPrototypeOf(G.screen);
        replaceGetter(screenProto, "width", C.screenW);
        replaceGetter(screenProto, "height", C.screenH);
        replaceGetter(screenProto, "availWidth", C.screenW);
        replaceGetter(screenProto, "availHeight", C.availH !== null ? C.availH : C.screenH);
      }

      // Seeded noise: the same pixel position always gets the same tiny change for one profile,
      // whichever way the pixels are read (getImageData, toDataURL, toBlob, readPixels).
      var seed = C.seed | 0;
      var hash = function (n) {
        var x = (n + seed) | 0;
        x = Math.imul(x ^ (x >>> 16), 0x45d9f3b);
        x = Math.imul(x ^ (x >>> 16), 0x45d9f3b);
        return (x ^ (x >>> 16)) >>> 0;
      };
      var perturb = function (d, w, ox, oy) {
        w = w > 0 ? w : 1;
        for (var i = 0, n = d.length - 3; i < n; i += 4) {
          if (d[i + 3] === 0) { continue; }
          var p = i >>> 2;
          var px = ox + (p % w), py = oy + ((p / w) | 0);
          var h = hash(Math.imul(py, 73856093) ^ Math.imul(px, 19349663));
          if ((h & 15) !== 0) { continue; }
          var ch = ((h >>> 4) & 3) % 3;
          var delta = (h & 0x100000) ? 1 : -1;
          var v = d[i + ch] + delta;
          if (v < 0 || v > 255) { v = d[i + ch] - delta; }
          d[i + ch] = v;
        }
      };
      if (C.noise && G.CanvasRenderingContext2D && G.HTMLCanvasElement && G.document) {
        var cprot = G.CanvasRenderingContext2D.prototype;
        var origGet = cprot.getImageData;
        var noisy = function (src) {
          try {
            var w = src.width, h = src.height;
            if (!w || !h) { return src; }
            var c = G.document.createElement("canvas");
            c.width = w;
            c.height = h;
            var ctx = c.getContext("2d");
            ctx.drawImage(src, 0, 0);
            var img = origGet.call(ctx, 0, 0, w, h);
            perturb(img.data, w, 0, 0);
            ctx.putImageData(img, 0, 0);
            return c;
          } catch (e) { return src; }
        };
        replace(cprot, "getImageData", function slx_gid(orig, args) {
          var img = orig.apply(this, args);
          try { perturb(img.data, img.width, args[0] | 0, args[1] | 0); } catch (e) {}
          return img;
        }, 4);
        var hprot = G.HTMLCanvasElement.prototype;
        var origURL = hprot.toDataURL, origBlob = hprot.toBlob;
        replace(hprot, "toDataURL", function slx_tdu(orig, args) { return origURL.apply(noisy(this), args); }, 0);
        replace(hprot, "toBlob", function slx_tbl(orig, args) { return origBlob.apply(noisy(this), args); }, 1);
      }
      [G.WebGLRenderingContext, G.WebGL2RenderingContext].forEach(function (Ctx) {
        if (!Ctx || !Ctx.prototype) { return; }
        if (C.gpuVendor !== null || C.gpuRenderer !== null) {
          replace(Ctx.prototype, "getParameter", function slx_gp(orig, args) {
            var p = args[0];
            if (C.gpuVendor !== null && p === 37445) { return C.gpuVendor; }
            if (C.gpuRenderer !== null && p === 37446) { return C.gpuRenderer; }
            return orig.apply(this, args);
          }, 1);
        }
        if (C.noise) {
          replace(Ctx.prototype, "readPixels", function slx_rp(orig, args) {
            var r = orig.apply(this, args);
            var px = args[6];
            if (px && (px instanceof Uint8Array || px instanceof Uint8ClampedArray) && args[4] === 6408) {
              perturb(px, args[2], args[0] | 0, args[1] | 0);
            }
            return r;
          }, 7);
        }
      });

      // Worker and SharedWorker start with the same time zone and platform as the page.
      if (C.workers && C.prelude && G.document) {
        var wrap = function (name) {
          var Orig = G[name];
          if (typeof Orig !== "function") { return; }
          var Wrapped = function slx_Wrapped(url, options) {
            if (!new.target) { return Orig.apply(this, arguments); }
            try {
              var type = (options && typeof options === "object" && options.type) || "classic";
              var abs = new G.URL(String(url), G.document.baseURI).href;
              return new Orig(bootFor(abs, type), options);
            } catch (e) {
              try { return new Orig(url, options); } catch (e2) { throw scrub(e2); }
            }
          };
          Wrapped.prototype = Orig.prototype;
          try { Object.defineProperty(Orig.prototype, "constructor", { value: Wrapped, writable: true, configurable: true, enumerable: false }); } catch (e) {}
          fixCtor(Wrapped, name, 1);
          Object.defineProperty(G, name, { value: Wrapped, writable: true, configurable: true, enumerable: false });
        };
        wrap("Worker");
        wrap("SharedWorker");
      }

      // Iframes made from script (about:blank, srcdoc) inherit every override.
      var IF = G.HTMLIFrameElement && G.HTMLIFrameElement.prototype;
      if (IF) {
        var inherits = function (el) {
          try {
            var src = el.getAttribute("src");
            return el.hasAttribute("srcdoc") || !src || src === "about:blank" || src.indexOf("javascript:") === 0;
          } catch (e) { return false; }
        };
        var ensure = function (win) {
          try {
            if (!win || installed(win)) { return; }
            void win.document;
            var scripts = C.frameScripts || [];
            for (var i = 0; i < scripts.length; i++) {
              try { win.eval(scripts[i]); } catch (e) {}
            }
            install(win);
          } catch (e) {}
        };
        ["contentWindow", "contentDocument"].forEach(function (key) {
          var d = Object.getOwnPropertyDescriptor(IF, key);
          if (!d || !d.get) { return; }
          var origGetter = d.get;
          Object.defineProperty(IF, key, {
            get: getterFn(key, function slx_frame() {
              var v = origGetter.call(this);
              try {
                if (v && inherits(this)) { ensure(key === "contentWindow" ? v : v.defaultView); }
              } catch (e) {}
              return v;
            }),
            set: d.set, enumerable: d.enumerable, configurable: d.configurable
          });
        });
      }
    } catch (e) {}
  };
  try { install(G0); } catch (e) {}
})();
"""#
}
