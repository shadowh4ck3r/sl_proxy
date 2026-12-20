import SwiftUI
import WebKit

/// Page zoom (text size) with a separate level remembered for each site.
enum PageZoom {
    static let steps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
    private static let key = "browser.zoomByHost"

    private static func stored() -> [String: Double] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:]
    }

    static func level(for host: String) -> Double {
        stored()[host.lowercased()] ?? 1.0
    }

    static func save(_ level: Double, for host: String) {
        var all = stored()
        if abs(level - 1.0) < 0.001 {
            all.removeValue(forKey: host.lowercased())
        } else {
            all[host.lowercased()] = level
        }
        UserDefaults.standard.set(all, forKey: key)
    }

    /// The next step up (direction 1) or down (direction -1) from `level`.
    static func step(from level: Double, direction: Int) -> Double {
        var nearest = 0
        for (index, value) in steps.enumerated() where abs(value - level) < abs(steps[nearest] - level) {
            nearest = index
        }
        return steps[max(0, min(steps.count - 1, nearest + direction))]
    }

    /// Applies the saved level for the page's site.
    static func apply(to webView: WKWebView) {
        let host = webView.url?.host ?? ""
        webView.pageZoom = CGFloat(host.isEmpty ? 1.0 : level(for: host))
    }
}
