import Foundation

/// Reads and writes cookies in the formats people copy around: JSON (browser extensions), a
/// "Cookie:" header string, and Netscape cookies.txt.
enum CookieCodec {
    enum Format: String, CaseIterable, Identifiable {
        case json = "JSON"
        case header = "Header"
        case netscape = "Netscape"
        var id: String { rawValue }
    }

    /// Whether `cookie` is sent to `host` (a cookie for ".example.com" also covers "a.example.com").
    static func matches(_ cookie: HTTPCookie, host: String) -> Bool {
        let wanted = host.lowercased()
        let domain = String(cookie.domain.lowercased().drop { $0 == "." })
        return !domain.isEmpty && (wanted == domain || wanted.hasSuffix("." + domain))
    }

    static func makeCookie(name: String, value: String, domain: String, path: String,
                           expires: Date?, secure: Bool, httpOnly: Bool) -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path.isEmpty ? "/" : path
        ]
        if let expires {
            properties[.expires] = expires
        } else {
            properties[.discard] = "TRUE"
        }
        if secure { properties[.secure] = "TRUE" }
        if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: properties)
    }

    // MARK: Export

    static func export(_ cookies: [HTTPCookie], as format: Format) -> String {
        switch format {
        case .json: return exportJSON(cookies)
        case .header: return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        case .netscape: return exportNetscape(cookies)
        }
    }

    private static func exportJSON(_ cookies: [HTTPCookie]) -> String {
        let rows: [[String: Any]] = cookies.map { cookie in
            var row: [String: Any] = [
                "name": cookie.name, "value": cookie.value, "domain": cookie.domain, "path": cookie.path,
                "secure": cookie.isSecure, "httpOnly": cookie.isHTTPOnly,
                "hostOnly": !cookie.domain.hasPrefix("."), "session": cookie.expiresDate == nil,
                "sameSite": "unspecified"
            ]
            if let date = cookie.expiresDate { row["expirationDate"] = Int(date.timeIntervalSince1970) }
            return row
        }
        let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private static func exportNetscape(_ cookies: [HTTPCookie]) -> String {
        var lines = ["# Netscape HTTP Cookie File"]
        for cookie in cookies {
            let domain = (cookie.isHTTPOnly ? "#HttpOnly_" : "") + cookie.domain
            let subdomains = cookie.domain.hasPrefix(".") ? "TRUE" : "FALSE"
            let expires = cookie.expiresDate.map { String(Int($0.timeIntervalSince1970)) } ?? "0"
            let fields = [domain, subdomains, cookie.path, cookie.isSecure ? "TRUE" : "FALSE",
                          expires, cookie.name, cookie.value]
            lines.append(fields.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Import

    static func detect(_ text: String) -> Format {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") { return .json }
        if trimmed.hasPrefix("# Netscape") || trimmed.contains("\t") { return .netscape }
        return .header
    }

    /// `format` nil means detect it. Header strings carry no domain, so `defaultHost` is used.
    static func parse(_ text: String, as format: Format?, defaultHost: String) -> [HTTPCookie] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch format ?? detect(trimmed) {
        case .json: return parseJSON(trimmed, defaultHost: defaultHost)
        case .header: return parseHeader(trimmed, defaultHost: defaultHost)
        case .netscape: return parseNetscape(trimmed)
        }
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    private static func parseJSON(_ text: String, defaultHost: String) -> [HTTPCookie] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rows: [[String: Any]]
        if let array = object as? [[String: Any]] {
            rows = array
        } else if let single = object as? [String: Any] {
            rows = [single]
        } else {
            return []
        }
        return rows.compactMap { row -> HTTPCookie? in
            guard let name = row["name"] as? String else { return nil }
            var expires: Date?
            for key in ["expirationDate", "expires", "expiry", "expirationTime"] {
                if let seconds = number(row[key]), seconds > 0 {
                    expires = Date(timeIntervalSince1970: seconds > 1e11 ? seconds / 1000 : seconds)
                    break
                }
            }
            if (row["session"] as? Bool) == true { expires = nil }
            return makeCookie(name: name, value: (row["value"] as? String) ?? "",
                              domain: (row["domain"] as? String) ?? (row["host"] as? String) ?? defaultHost,
                              path: (row["path"] as? String) ?? "/", expires: expires,
                              secure: (row["secure"] as? Bool) ?? false,
                              httpOnly: (row["httpOnly"] as? Bool) ?? false)
        }
    }

    private static func parseHeader(_ text: String, defaultHost: String) -> [HTTPCookie] {
        var body = text
        if body.lowercased().hasPrefix("cookie:") { body = String(body.dropFirst(7)) }
        return body.split(whereSeparator: { $0 == ";" || $0 == "\n" }).compactMap { piece -> HTTPCookie? in
            let pair = piece.trimmingCharacters(in: .whitespaces)
            guard let equals = pair.firstIndex(of: "="), equals != pair.startIndex else { return nil }
            return makeCookie(name: String(pair[..<equals]), value: String(pair[pair.index(after: equals)...]),
                              domain: defaultHost, path: "/", expires: nil, secure: false, httpOnly: false)
        }
    }

    private static func parseNetscape(_ text: String) -> [HTTPCookie] {
        text.components(separatedBy: .newlines).compactMap { raw -> HTTPCookie? in
            var line = raw.trimmingCharacters(in: .whitespaces)
            var httpOnly = false
            if line.hasPrefix("#HttpOnly_") {
                httpOnly = true
                line = String(line.dropFirst(10))
            } else if line.isEmpty || line.hasPrefix("#") {
                return nil
            }
            var fields = line.components(separatedBy: "\t")
            if fields.count < 7 {
                fields = line.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: true).map(String.init)
            }
            guard fields.count >= 7 else { return nil }
            let seconds = Double(fields[4]) ?? 0
            return makeCookie(name: fields[5], value: fields[6...].joined(separator: "\t"),
                              domain: fields[0], path: fields[2],
                              expires: seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil,
                              secure: fields[3].uppercased() == "TRUE", httpOnly: httpOnly)
        }
    }
}
