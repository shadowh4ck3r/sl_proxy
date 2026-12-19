import Foundation

/// Anti-fingerprinting for the in-app browser. Everything here is injected as one user script
/// (document start, all frames) that is built from the active User-Agent, so the page sees one
/// consistent device: platform, touch support, graphics card, canvas and WebGL output, and the same
/// time zone and platform inside Web Workers.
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
    }

    static func identity(userAgent: String?, desktop: Bool) -> Identity {
        let ua = userAgent ?? (desktop ? "Macintosh" : "")
        var vendor: String?
        if ua.contains("Chrome") || ua.contains("Edg/") {
            vendor = "Google Inc."
        } else if ua.contains("Firefox") {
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
                            gpuVendor: "Google Inc. (Intel)",
                            gpuRenderer: "ANGLE (Intel, Intel(R) UHD Graphics 630 Direct3D11 vs_5_0 ps_5_0, D3D11)")
        }
        if ua.contains("Macintosh") {
            return Identity(platform: "MacIntel", touchPoints: 0, vendor: vendor,
                            gpuVendor: "Intel Inc.", gpuRenderer: "Intel Iris OpenGL Engine")
        }
        if ua.contains("Linux") || ua.contains("X11") {
            return Identity(platform: "Linux x86_64", touchPoints: 0, vendor: vendor,
                            gpuVendor: "Google Inc. (Intel)",
                            gpuRenderer: "ANGLE (Intel, Mesa Intel(R) UHD Graphics 620 (KBL GT2), OpenGL 4.6)")
        }
        return Identity(vendor: vendor)
    }

    private static func config(_ identity: Identity, noise: Bool, workers: Bool, tz: Bool,
                               prelude: String?) -> String {
        let null = NSNull()
        let object: [String: Any] = [
            "seed": Int(seedNumber()),
            "platform": identity.platform ?? null,
            "touch": identity.touchPoints ?? null,
            "vendor": identity.vendor ?? null,
            "gpuVendor": identity.gpuVendor ?? null,
            "gpuRenderer": identity.gpuRenderer ?? null,
            "noise": noise,
            "workers": workers,
            "tz": tz,
            "prelude": prelude ?? null
        ]
        let data = try? JSONSerialization.data(withJSONObject: object)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// The user script for the current identity, or nil when nothing needs to be changed.
    /// `timeZoneScript` is the existing exit-IP time zone script, so workers can run the same one.
    static func script(userAgent: String?, desktop: Bool, timeZoneScript: String?) -> String? {
        let on = isEnabled
        let identity = on ? identity(userAgent: userAgent, desktop: desktop) : Identity()
        let tz = timeZoneScript != nil
        let workers = tz || identity.platform != nil
        let hasIdentity = identity.platform != nil || identity.touchPoints != nil || identity.vendor != nil
            || identity.gpuVendor != nil
        guard on || workers || hasIdentity else { return nil }
        var prelude: String?
        if workers {
            let inner = config(identity, noise: false, workers: false, tz: tz, prelude: nil)
            prelude = (timeZoneScript ?? "") + "\n" + template.replacingOccurrences(of: "__CONFIG__", with: inner)
        }
        let outer = config(identity, noise: on, workers: workers, tz: tz, prelude: prelude)
        return template.replacingOccurrences(of: "__CONFIG__", with: outer)
    }

    private static let template = #"""
(function () {
  var C = __CONFIG__;
  var G = typeof window !== "undefined" ? window : self;
  try {
    var natives = new WeakMap();
    var origToString = Function.prototype.toString;
    var label = function (name) { return "function " + name + "() { [native code] }"; };
    var fakeToString = ({ toString() { var t = natives.get(this); return t !== undefined ? t : origToString.call(this); } }).toString;
    natives.set(fakeToString, label("toString"));
    Object.defineProperty(Function.prototype, "toString", { value: fakeToString, writable: true, configurable: true, enumerable: false });
    var method = function (name, length, impl) {
      var holder = { [name](...args) { return impl.apply(this, args); } };
      var fn = holder[name];
      Object.defineProperty(fn, "length", { value: length, configurable: true });
      natives.set(fn, label(name));
      return fn;
    };
    var getterFn = function (name, impl) {
      var holder = { get [name]() { return impl.call(this); } };
      var fn = Object.getOwnPropertyDescriptor(holder, name).get;
      natives.set(fn, "function get " + name + "() { [native code] }");
      return fn;
    };
    var replace = function (obj, key, impl, length) {
      var d = obj && Object.getOwnPropertyDescriptor(obj, key);
      if (!d || typeof d.value !== "function") { return; }
      var orig = d.value;
      var fn = method(key, length === undefined ? orig.length : length, function () { return impl.call(this, orig, arguments); });
      Object.defineProperty(obj, key, { value: fn, writable: d.writable, configurable: d.configurable, enumerable: d.enumerable });
    };
    var fixCtor = function (ctor, name, length) {
      if (typeof ctor !== "function") { return; }
      try {
        Object.defineProperty(ctor, "name", { value: name, configurable: true });
        Object.defineProperty(ctor, "length", { value: length, configurable: true });
      } catch (e) {}
      natives.set(ctor, label(name));
    };

    // Methods overridden by the time zone, WebRTC and location scripts: make them look native.
    if (C.tz) {
      ["getTimezoneOffset", "getFullYear", "getMonth", "getDate", "getDay", "getHours", "getMinutes", "getSeconds",
       "toDateString", "toTimeString", "toString", "toLocaleString", "toLocaleDateString", "toLocaleTimeString"
      ].forEach(function (k) { replace(Date.prototype, k, function (orig, args) { return orig.apply(this, args); }); });
      if (G.Intl) { fixCtor(Intl.DateTimeFormat, "DateTimeFormat", 0); }
    }
    ["RTCPeerConnection", "webkitRTCPeerConnection"].forEach(function (k) { if (G[k]) { fixCtor(G[k], k, 0); } });
    var geo = Object.getOwnPropertyDescriptor(G.navigator, "geolocation");
    if (geo && geo.get) { natives.set(geo.get, "function get geolocation() { [native code] }"); }
    var perms = G.navigator.permissions;
    if (perms && Object.prototype.hasOwnProperty.call(perms, "query")) { natives.set(perms.query, label("query")); }

    // Device identity.
    var navProto = Object.getPrototypeOf(G.navigator);
    var define = function (key, value) {
      if (!(key in navProto)) { return; }
      Object.defineProperty(navProto, key, { get: getterFn(key, function () { return value; }), set: undefined, enumerable: true, configurable: true });
    };
    if (C.platform !== null) { define("platform", C.platform); }
    if (C.touch !== null) {
      define("maxTouchPoints", C.touch);
      if (C.touch === 0) { try { delete G.TouchEvent; } catch (e) {} }
    }
    if (C.vendor !== null) { define("vendor", C.vendor); }

    // Seeded noise: the same pixels always get the same tiny change for one profile.
    var seed = C.seed | 0;
    var hash = function (n) {
      var x = (n + seed) | 0;
      x = Math.imul(x ^ (x >>> 16), 0x45d9f3b);
      x = Math.imul(x ^ (x >>> 16), 0x45d9f3b);
      return (x ^ (x >>> 16)) >>> 0;
    };
    var perturb = function (d) {
      for (var i = 0, n = d.length - 3; i < n; i += 4) {
        if (d[i + 3] === 0) { continue; }
        var h = hash(i >>> 2);
        if ((h & 15) !== 0) { continue; }
        var ch = ((h >>> 4) & 3) % 3;
        var delta = (h & 0x100000) ? 1 : -1;
        var v = d[i + ch] + delta;
        if (v < 0 || v > 255) { v = d[i + ch] - delta; }
        d[i + ch] = v;
      }
    };
    if (C.noise && G.CanvasRenderingContext2D && G.HTMLCanvasElement) {
      var cprot = CanvasRenderingContext2D.prototype;
      var origGet = cprot.getImageData;
      var noisy = function (src) {
        try {
          var w = src.width, h = src.height;
          if (!w || !h) { return src; }
          var c = document.createElement("canvas");
          c.width = w;
          c.height = h;
          var ctx = c.getContext("2d");
          ctx.drawImage(src, 0, 0);
          var img = origGet.call(ctx, 0, 0, w, h);
          perturb(img.data);
          ctx.putImageData(img, 0, 0);
          return c;
        } catch (e) { return src; }
      };
      replace(cprot, "getImageData", function (orig, args) {
        var img = orig.apply(this, args);
        try { perturb(img.data); } catch (e) {}
        return img;
      }, 4);
      var hprot = HTMLCanvasElement.prototype;
      var origURL = hprot.toDataURL, origBlob = hprot.toBlob;
      replace(hprot, "toDataURL", function (orig, args) { return origURL.apply(noisy(this), args); }, 0);
      replace(hprot, "toBlob", function (orig, args) { return origBlob.apply(noisy(this), args); }, 1);
    }
    [G.WebGLRenderingContext, G.WebGL2RenderingContext].forEach(function (Ctx) {
      if (!Ctx || !Ctx.prototype) { return; }
      if (C.gpuVendor !== null || C.gpuRenderer !== null) {
        replace(Ctx.prototype, "getParameter", function (orig, args) {
          var p = args[0];
          if (C.gpuVendor !== null && p === 37445) { return C.gpuVendor; }
          if (C.gpuRenderer !== null && p === 37446) { return C.gpuRenderer; }
          return orig.apply(this, args);
        }, 1);
      }
      if (C.noise) {
        replace(Ctx.prototype, "readPixels", function (orig, args) {
          var r = orig.apply(this, args);
          var px = args[6];
          if (px && (px instanceof Uint8Array || px instanceof Uint8ClampedArray) && args[4] === 6408) { perturb(px); }
          return r;
        }, 7);
      }
    });

    // Web Workers start with the same time zone and platform as the page.
    if (C.workers && C.prelude && G.Worker && typeof document !== "undefined") {
      var OrigWorker = G.Worker;
      var blobURL = function (text) { return URL.createObjectURL(new Blob([text], { type: "text/javascript" })); };
      var WrappedWorker = function (url, options) {
        if (!new.target) { return OrigWorker.apply(this, arguments); }
        try {
          var abs = new URL(String(url), document.baseURI).href;
          var boot;
          if (options && options.type === "module") {
            boot = "import " + JSON.stringify(blobURL(C.prelude)) + ";import " + JSON.stringify(abs) + ";";
          } else {
            boot = C.prelude + "\n;importScripts(" + JSON.stringify(abs) + ");";
          }
          return new OrigWorker(blobURL(boot), options);
        } catch (e) { return new OrigWorker(url, options); }
      };
      WrappedWorker.prototype = OrigWorker.prototype;
      fixCtor(WrappedWorker, "Worker", 1);
      G.Worker = WrappedWorker;
    }
  } catch (e) {}
})();
"""#
}
