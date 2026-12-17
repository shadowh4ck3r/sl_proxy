import SwiftUI
import WebKit

/// One browser tab: a web view plus the state the interface shows for it.
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let webView: WKWebView
    let isPrivate: Bool
    @Published var title = "New Tab"
    @Published var urlString = ""
    @Published var isLoading = false
    @Published var progress = 0.0
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var desktopMode: Bool
    @Published var hasLoginForm = false
    @Published var loginChoices: [SavedLogin] = []
    weak var session: BrowserSession?
    private var observers: [NSKeyValueObservation] = []

    init(configuration: WKWebViewConfiguration, isPrivate: Bool, desktop: Bool, session: BrowserSession) {
        self.isPrivate = isPrivate
        self.desktopMode = desktop
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        self.session = session
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        observers = [
            webView.observe(\.title) { [weak self] view, _ in
                let text = view.title ?? ""
                self?.title = text.isEmpty ? (view.url?.host ?? "New Tab") : text
            },
            webView.observe(\.url) { [weak self] view, _ in
                self?.urlString = view.url?.absoluteString ?? ""
            },
            webView.observe(\.isLoading) { [weak self] view, _ in
                self?.isLoading = view.isLoading
            },
            webView.observe(\.estimatedProgress) { [weak self] view, _ in
                self?.progress = view.estimatedProgress
            },
            webView.observe(\.canGoBack) { [weak self] view, _ in
                self?.canGoBack = view.canGoBack
            },
            webView.observe(\.canGoForward) { [weak self] view, _ in
                self?.canGoForward = view.canGoForward
            }
        ]
    }

    func load(_ text: String) {
        guard let url = BrowserSession.resolve(text) else { return }
        webView.load(URLRequest(url: url))
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        // Links such as tel: or mailto: are handed to the system instead of failing.
        if navigationAction.targetFrame?.isMainFrame ?? true,
           let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           !["http", "https", "about", "data", "blob", "file", "javascript"].contains(scheme) {
            UIApplication.shared.open(url)
            decisionHandler(.cancel, preferences)
            return
        }
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }
        preferences.preferredContentMode = desktopMode ? .desktop : .mobile
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        hasLoginForm = false
        loginChoices = []
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !isPrivate {
            BrowserStore.shared.record(title: webView.title ?? "", url: webView.url?.absoluteString ?? "")
        }
        refreshLoginState()
    }

    /// Looks for a login form and for saved logins that match this site.
    func refreshLoginState() {
        webView.evaluateJavaScript("!!document.querySelector('input[type=password]')") { [weak self] result, _ in
            guard let self else { return }
            let found = (result as? Bool) ?? false
            self.hasLoginForm = found
            self.loginChoices = found ? PasswordVault.shared.logins(for: self.webView.url?.host ?? "") : []
        }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().hasPrefix("attachment") {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        DownloadManager.shared.attach(download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        DownloadManager.shared.attach(download)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let session else { return nil }
        return session.openTab(isPrivate: isPrivate, configuration: configuration).webView
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: webView.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, fallback: completionHandler)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: webView.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert) { completionHandler(false) }
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: webView.url?.host, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        present(alert) { completionHandler(nil) }
    }

    private func present(_ alert: UIAlertController, fallback: () -> Void) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        if let top {
            top.present(alert, animated: true)
        } else {
            fallback()
        }
    }
}
