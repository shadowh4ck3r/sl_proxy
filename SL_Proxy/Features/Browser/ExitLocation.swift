import Foundation

/// Where the proxy's exit IP is, looked up through the same route the browser uses.
struct ExitLocation: Equatable {
    let ip: String
    let city: String
    let country: String
    let timeZoneID: String
    let latitude: Double
    let longitude: Double

    var place: String {
        [city, country].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Current local time at the exit.
    var localTimeText: String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: timeZoneID)
        formatter.dateFormat = "EEE d MMM yyyy, HH:mm"
        return formatter.string(from: Date())
    }

    static func detect() async -> ExitLocation? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        for endpoint in ["https://ipwho.is/", "https://ipapi.co/json/"] {
            guard let url = URL(string: endpoint),
                  let (data, _) = try? await session.data(from: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let found = parse(object) else { continue }
            return found
        }
        return nil
    }

    private static func parse(_ object: [String: Any]) -> ExitLocation? {
        let ip = (object["ip"] as? String) ?? ""
        var zoneID: String?
        if let zone = object["timezone"] as? [String: Any] {
            zoneID = zone["id"] as? String
        } else if let zone = object["timezone"] as? String {
            zoneID = zone
        }
        guard !ip.isEmpty, let id = zoneID, TimeZone(identifier: id) != nil else { return nil }
        let city = (object["city"] as? String) ?? ""
        let country = (object["country"] as? String) ?? (object["country_name"] as? String) ?? ""
        let latitude = (object["latitude"] as? Double) ?? 0
        let longitude = (object["longitude"] as? Double) ?? 0
        return ExitLocation(ip: ip, city: city, country: country, timeZoneID: id,
                            latitude: latitude, longitude: longitude)
    }

    /// JavaScript run in every page before its own scripts, so the page sees the exit's time zone
    /// and date instead of the phone's.
    var spoofScript: String {
        Self.scriptTemplate.replacingOccurrences(of: "__TZ__", with: timeZoneID)
    }

    var hasCoordinates: Bool { latitude != 0 || longitude != 0 }

    /// JavaScript that answers the page's location requests with the exit IP's position.
    var geoScript: String {
        Self.geoTemplate
            .replacingOccurrences(of: "__LAT__", with: String(latitude))
            .replacingOccurrences(of: "__LON__", with: String(longitude))
    }

    /// JavaScript that stops WebRTC from revealing the phone's real address: only relayed
    /// connections are allowed, so no local or public address is gathered.
    static let webRTCScript = #"""
(function () {
  try {
    ["RTCPeerConnection", "webkitRTCPeerConnection"].forEach(function (name) {
      var Orig = window[name];
      if (!Orig) { return; }
      var Wrapped = function (config, constraints) {
        var c = {};
        if (config) { for (var k in config) { c[k] = config[k]; } }
        c.iceTransportPolicy = "relay";
        return new Orig(c, constraints);
      };
      Wrapped.prototype = Orig.prototype;
      Wrapped.generateCertificate = Orig.generateCertificate;
      window[name] = Wrapped;
    });
  } catch (e) {}
})();
"""#

    private static let geoTemplate = #"""
(function () {
  var LAT = __LAT__, LON = __LON__;
  try {
    var jitter = function () { return (Math.random() - 0.5) * 0.0004; };
    var position = function () {
      return {
        coords: { latitude: LAT + jitter(), longitude: LON + jitter(), accuracy: 30, altitude: null, altitudeAccuracy: null, heading: null, speed: null },
        timestamp: Date.now()
      };
    };
    var geo = {
      getCurrentPosition: function (ok) {
        if (typeof ok === "function") { setTimeout(function () { ok(position()); }, 60); }
      },
      watchPosition: function (ok) {
        if (typeof ok === "function") { setTimeout(function () { ok(position()); }, 60); }
        return setInterval(function () { if (typeof ok === "function") { ok(position()); } }, 5000);
      },
      clearWatch: function (id) { clearInterval(id); }
    };
    Object.defineProperty(navigator, "geolocation", { get: function () { return geo; }, configurable: true });
    if (navigator.permissions && navigator.permissions.query) {
      var query = navigator.permissions.query.bind(navigator.permissions);
      navigator.permissions.query = function (d) {
        if (d && d.name === "geolocation") { return Promise.resolve({ state: "granted", onchange: null }); }
        return query(d);
      };
    }
  } catch (e) {}
})();
"""#

    private static let scriptTemplate = #"""
(function () {
  var TZ = "__TZ__";
  try {
    var DTF = Intl.DateTimeFormat;
    var FMT = new DTF("en-US", { timeZone: TZ, hourCycle: "h23", weekday: "short", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric" });
    var NAME = new DTF("en-US", { timeZone: TZ, timeZoneName: "long" });
    var DAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
    var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    var DP = Date.prototype;
    var time = function (d) { return DP.getTime.call(d); };
    var pad = function (n, w) { var s = String(Math.abs(n)); while (s.length < (w || 2)) { s = "0" + s; } return s; };
    var wall = function (d) {
      var o = {};
      FMT.formatToParts(d).forEach(function (p) { o[p.type] = p.value; });
      return { y: +o.year, mo: +o.month - 1, d: +o.day, h: +o.hour % 24, mi: +o.minute, s: +o.second, wd: DAYS.indexOf(o.weekday) };
    };
    var offset = function (d) {
      var w = wall(d);
      var t = Math.floor(time(d) / 1000) * 1000;
      return Math.round((t - Date.UTC(w.y, w.mo, w.d, w.h, w.mi, w.s)) / 60000);
    };
    var define = function (name, fn) {
      var orig = DP[name];
      DP[name] = function () { return time(this) !== time(this) ? orig.apply(this, arguments) : fn(this); };
    };
    define("getTimezoneOffset", function (d) { return offset(d); });
    define("getFullYear", function (d) { return wall(d).y; });
    define("getMonth", function (d) { return wall(d).mo; });
    define("getDate", function (d) { return wall(d).d; });
    define("getDay", function (d) { return wall(d).wd; });
    define("getHours", function (d) { return wall(d).h; });
    define("getMinutes", function (d) { return wall(d).mi; });
    define("getSeconds", function (d) { return wall(d).s; });
    var zone = function (d) {
      var m = -offset(d), a = Math.abs(m), label = "";
      NAME.formatToParts(d).forEach(function (p) { if (p.type === "timeZoneName") { label = p.value; } });
      return "GMT" + (m < 0 ? "-" : "+") + pad(Math.floor(a / 60)) + pad(a % 60) + " (" + label + ")";
    };
    var dateText = function (d) { var w = wall(d); return DAYS[w.wd] + " " + MONTHS[w.mo] + " " + pad(w.d) + " " + pad(w.y, 4); };
    var timeText = function (d) { var w = wall(d); return pad(w.h) + ":" + pad(w.mi) + ":" + pad(w.s) + " " + zone(d); };
    define("toDateString", dateText);
    define("toTimeString", timeText);
    define("toString", function (d) { return dateText(d) + " " + timeText(d); });
    var withZone = function (options) {
      var o = {};
      if (options) { for (var k in options) { o[k] = options[k]; } }
      if (o.timeZone === undefined) { o.timeZone = TZ; }
      return o;
    };
    ["toLocaleString", "toLocaleDateString", "toLocaleTimeString"].forEach(function (name) {
      var orig = DP[name];
      DP[name] = function (locales, options) { return orig.call(this, locales, withZone(options)); };
    });
    var Wrapped = function (locales, options) { return new DTF(locales, withZone(options)); };
    Wrapped.prototype = DTF.prototype;
    Wrapped.supportedLocalesOf = DTF.supportedLocalesOf;
    Intl.DateTimeFormat = Wrapped;
  } catch (e) {}
})();
"""#
}
