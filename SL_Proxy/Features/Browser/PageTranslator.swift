import SwiftUI
import WebKit

struct TranslationLanguage: Identifiable {
    let code: String
    let name: String
    var id: String { code }
}

/// Translates the open page in place: the page's text is collected by a script, translated in
/// batches by Microsoft's Edge translation service, and written back into the same text nodes.
/// The page's text is sent to that service. "Show Original" puts everything back.
enum PageTranslator {
    static let languages: [TranslationLanguage] = [
        TranslationLanguage(code: "en", name: "English"), TranslationLanguage(code: "es", name: "Spanish"),
        TranslationLanguage(code: "fr", name: "French"), TranslationLanguage(code: "de", name: "German"),
        TranslationLanguage(code: "it", name: "Italian"), TranslationLanguage(code: "pt", name: "Portuguese"),
        TranslationLanguage(code: "ru", name: "Russian"), TranslationLanguage(code: "ar", name: "Arabic"),
        TranslationLanguage(code: "zh-Hans", name: "Chinese (Simplified)"),
        TranslationLanguage(code: "zh-Hant", name: "Chinese (Traditional)"),
        TranslationLanguage(code: "ja", name: "Japanese"), TranslationLanguage(code: "ko", name: "Korean"),
        TranslationLanguage(code: "hi", name: "Hindi"), TranslationLanguage(code: "tr", name: "Turkish"),
        TranslationLanguage(code: "nl", name: "Dutch"), TranslationLanguage(code: "pl", name: "Polish"),
        TranslationLanguage(code: "id", name: "Indonesian"), TranslationLanguage(code: "vi", name: "Vietnamese"),
        TranslationLanguage(code: "th", name: "Thai"), TranslationLanguage(code: "sw", name: "Swahili"),
        TranslationLanguage(code: "yo", name: "Yoruba"), TranslationLanguage(code: "ig", name: "Igbo"),
        TranslationLanguage(code: "ha", name: "Hausa")
    ]

    static let targetKey = "browser.translateTarget"

    static var defaultTarget: String {
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        return languages.contains { $0.code == code } ? code : "en"
    }

    static var target: String {
        UserDefaults.standard.string(forKey: targetKey) ?? defaultTarget
    }

    static func name(for code: String) -> String {
        languages.first { $0.code == code }?.name ?? code
    }

    enum Failure: Error {
        case unavailable, noText
    }

    /// Collects the page's text, translates it and writes it back, a batch at a time.
    @MainActor
    static func translate(_ webView: WKWebView, to code: String) async throws {
        let json = try await evaluate(webView, collectScript)
        guard let data = json.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let start = object["start"] as? Int,
              let texts = object["texts"] as? [String], !texts.isEmpty else { throw Failure.noText }
        let token = try await authToken()
        var index = 0
        while index < texts.count {
            var batch: [String] = []
            var size = 0
            while index + batch.count < texts.count, batch.count < 50 {
                let next = texts[index + batch.count]
                if !batch.isEmpty, size + next.count > 4_000 { break }
                batch.append(next)
                size += next.count
            }
            let translated = try await request(batch, to: code, token: token)
            let payload = String(data: try JSONSerialization.data(withJSONObject: translated), encoding: .utf8) ?? "[]"
            webView.evaluateJavaScript("window.__slTranslate.apply(\(start + index), \(payload));") { _, _ in }
            index += batch.count
        }
    }

    static func restore(_ webView: WKWebView) {
        webView.evaluateJavaScript("window.__slTranslate && window.__slTranslate.restore(); true;") { _, _ in }
    }

    @MainActor
    private static func evaluate(_ webView: WKWebView, _ script: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { result, error in
                if let text = result as? String {
                    continuation.resume(returning: text)
                } else {
                    continuation.resume(throwing: error ?? Failure.unavailable)
                }
            }
        }
    }

    private static func authToken() async throws -> String {
        guard let url = URL(string: "https://edge.microsoft.com/translate/auth") else { throw Failure.unavailable }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let token = String(data: data, encoding: .utf8), !token.isEmpty else { throw Failure.unavailable }
        return token
    }

    private static func request(_ texts: [String], to code: String, token: String) async throws -> [String] {
        var components = URLComponents(string: "https://api-edge.cognitive.microsofttranslator.com/translate")
        components?.queryItems = [URLQueryItem(name: "api-version", value: "3.0"), URLQueryItem(name: "to", value: code)]
        guard let url = components?.url else { throw Failure.unavailable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: texts.map { ["Text": $0] })
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              rows.count == texts.count else { throw Failure.unavailable }
        return rows.map { row in
            ((row["translations"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        }
    }

    private static let collectScript = #"""
(function () {
  var skip = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, TEXTAREA: 1, CODE: 1, PRE: 1, SVG: 1, TEMPLATE: 1, IFRAME: 1 };
  var store = window.__slTranslate;
  if (!store) {
    store = { nodes: [], originals: [], seen: new WeakSet() };
    store.apply = function (start, texts) {
      for (var i = 0; i < texts.length; i++) {
        var node = store.nodes[start + i];
        if (!node || typeof texts[i] !== "string" || !texts[i]) { continue; }
        var original = store.originals[start + i];
        node.nodeValue = original.match(/^\s*/)[0] + texts[i].trim() + original.match(/\s*$/)[0];
      }
    };
    store.restore = function () {
      for (var i = 0; i < store.nodes.length; i++) { store.nodes[i].nodeValue = store.originals[i]; }
      store.nodes = [];
      store.originals = [];
      store.seen = new WeakSet();
    };
    Object.defineProperty(window, "__slTranslate", { value: store, enumerable: false, configurable: true });
  }
  var start = store.nodes.length, texts = [];
  var walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT);
  var node;
  while ((node = walker.nextNode()) && texts.length < 1500) {
    var parent = node.parentElement;
    if (!parent || skip[String(parent.tagName).toUpperCase()] || parent.isContentEditable) { continue; }
    if (store.seen.has(node)) { continue; }
    var text = node.nodeValue;
    if (!text || !/\S/.test(text) || !/[A-Za-z\u00C0-\uFFFF]/.test(text) || text.length > 3000) { continue; }
    store.seen.add(node);
    store.nodes.push(node);
    store.originals.push(text);
    texts.push(text.trim());
  }
  return JSON.stringify({ start: start, texts: texts });
})();
"""#
}
