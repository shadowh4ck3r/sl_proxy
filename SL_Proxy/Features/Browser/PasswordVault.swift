import Foundation
import LocalAuthentication
import Security
import WebKit

struct SavedLogin: Identifiable, Equatable {
    let host: String
    let username: String
    var id: String { host + "|" + username }
}

/// A login the browser has seen and may offer to save.
struct PendingLogin: Identifiable {
    let id = UUID()
    let host: String
    let username: String
    let password: String
}

/// Saved website logins, kept in the iOS Keychain on this device only. The browser asks for
/// Face ID (or the passcode) before it fills a password or shows the list.
final class PasswordVault: ObservableObject {
    static let shared = PasswordVault()

    @Published private(set) var logins: [SavedLogin] = []
    private let service = "com.slproxy.browser.logins"

    private init() {
        reload()
    }

    static func normalized(_ host: String) -> String {
        let lower = host.lowercased()
        return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
    }

    private func baseQuery(_ login: SavedLogin) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: login.id]
    }

    func reload() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let rows = result as? [[String: Any]] else {
            logins = []
            return
        }
        let found: [SavedLogin] = rows.compactMap { row in
            guard let account = row[kSecAttrAccount as String] as? String else { return nil }
            let parts = account.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard let host = parts.first else { return nil }
            return SavedLogin(host: String(host), username: parts.count > 1 ? String(parts[1]) : "")
        }
        logins = found.sorted { $0.id < $1.id }
    }

    func logins(for host: String) -> [SavedLogin] {
        let key = Self.normalized(host)
        return logins.filter { $0.host == key }
    }

    func save(host: String, username: String, password: String) {
        let login = SavedLogin(host: Self.normalized(host), username: username)
        let data = Data(password.utf8)
        let status = SecItemUpdate(baseQuery(login) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(login)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
        reload()
    }

    func password(for login: SavedLogin) -> String? {
        var query = baseQuery(login)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func hasSame(host: String, username: String, newPassword: String) -> Bool {
        let login = SavedLogin(host: Self.normalized(host), username: username)
        return self.password(for: login) == newPassword
    }

    func delete(_ login: SavedLogin) {
        SecItemDelete(baseQuery(login) as CFDictionary)
        reload()
    }

    /// Asks for Face ID, falling back to the passcode. False when declined or when the phone has
    /// no passcode set.
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }
}

/// Receives "a login form was submitted" messages from pages.
final class VaultMessageHandler: NSObject, WKScriptMessageHandler {
    static let shared = VaultMessageHandler()
    static let name = "slvault"
    var onLogin: ((WKWebView?, String, String, String) -> Void)?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let password = body["password"] as? String, !password.isEmpty else { return }
        // The host comes from the page's real origin, not from anything the page wrote itself.
        let host = message.frameInfo.securityOrigin.host
        guard !host.isEmpty else { return }
        onLogin?(message.webView, host, (body["username"] as? String) ?? "", password)
    }
}

enum VaultScripts {
    /// Reports a password field's value (and the username typed before it) when a form is sent.
    static let capture = #"""
(function () {
  try {
    var send = function (pw) {
      if (!pw || !pw.value) { return; }
      var scope = pw.form || document;
      var inputs = Array.prototype.slice.call(scope.querySelectorAll("input"));
      var user = "";
      for (var i = inputs.indexOf(pw) - 1; i >= 0; i--) {
        var t = (inputs[i].type || "text").toLowerCase();
        if ((t === "text" || t === "email" || t === "tel") && inputs[i].value) { user = inputs[i].value; break; }
      }
      window.webkit.messageHandlers.slvault.postMessage({ username: user, password: pw.value });
    };
    document.addEventListener("submit", function (e) {
      var form = e.target;
      if (form && form.querySelector) { send(form.querySelector("input[type=password]")); }
    }, true);
    document.addEventListener("click", function (e) {
      var el = e.target && e.target.closest ? e.target.closest("button, input[type=submit], input[type=button], [role=button]") : null;
      if (!el || el.form) { return; }
      var label = (el.innerText || el.value || "").toLowerCase();
      if (!/log|sign|submit|continue|next/.test(label)) { return; }
      var pw = document.querySelector("input[type=password]");
      if (pw && pw.value) { send(pw); }
    }, true);
  } catch (e) {}
})();
"""#

    private static let fillBody = #"""
var setValue = function (el, value) {
  var desc = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), "value");
  if (desc && desc.set) { desc.set.call(el, value); } else { el.value = value; }
  el.dispatchEvent(new Event("input", { bubbles: true }));
  el.dispatchEvent(new Event("change", { bubbles: true }));
};
var pw = document.querySelector("input[type=password]");
if (!pw) { return false; }
var scope = pw.form || document;
var inputs = Array.prototype.slice.call(scope.querySelectorAll("input"));
var user = null;
for (var i = inputs.indexOf(pw) - 1; i >= 0; i--) {
  var t = (inputs[i].type || "text").toLowerCase();
  if (t === "text" || t === "email" || t === "tel") { user = inputs[i]; break; }
}
if (user && v[0]) { setValue(user, v[0]); }
setValue(pw, v[1]);
return true;
"""#

    /// Script that fills the page's login form. The values are passed as JSON, never pasted in raw.
    static func fillScript(username: String, password: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [username, password])
        let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\",\"\"]"
        return "(function (v) {" + fillBody + "})(" + json + ");"
    }
}
