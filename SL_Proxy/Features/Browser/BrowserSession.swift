import SwiftUI
import WebKit

/// Keys of the browser's settings (stored in UserDefaults).
enum BrowserPref {
    static let homePage = "browser.homePage"
    static let engine = "browser.engine"
    static let userAgent = "browser.userAgent"
    static let customUA = "browser.customUserAgent"
    static let desktop = "browser.desktopByDefault"
    static let spoofGPS = "browser.spoofGPS"
    static let webRTC = "browser.protectWebRTC"
    static let timezone = "browser.matchTimezone"
    static let savePasswords = "browser.savePasswords"
}

/// The open tabs and everything shared between them. Lives as long as the app, so tabs stay open
/// when the user leaves the browser screen and comes back.
final class BrowserSession: ObservableObject {
    static let shared = BrowserSession()

    #if targetEnvironment(macCatalyst)
    static let defaultDesktop = true
    #else
    static let defaultDesktop = false
    #endif

    static let presets: [UserAgentPreset] = [
        .safariMobile, .chromeAndroid, .chromeDesktop, .safariDesktop, .firefoxDesktop, .edgeDesktop
    ]

    static let engines: [(id: String, title: String, base: String)] = [
        ("duckduckgo", "DuckDuckGo", "https://duckduckgo.com/?q="),
        ("google", "Google", "https://www.google.com/search?q="),
        ("bing", "Bing", "https://www.bing.com/search?q=")
    ]

    @Published var tabs: [BrowserTab] = []
    @Published var currentID: UUID?
    @Published var exitInfo: ExitLocation?
    @Published var isDetecting = false
    @Published var toast: String?
    @Published var pendingLogin: PendingLogin?

    private let defaults = UserDefaults.standard
    private var randomPreset: UserAgentPreset = BrowserSession.presets.randomElement() ?? .safariMobile
    private var started = false
    private var appliedSignature = ""

    init() {
        defaults.register(defaults: [
            BrowserPref.homePage: "https://duckduckgo.com",
            BrowserPref.engine: "duckduckgo",
            BrowserPref.userAgent: "system",
            BrowserPref.customUA: "",
            BrowserPref.desktop: BrowserSession.defaultDesktop,
            BrowserPref.spoofGPS: true,
            BrowserPref.webRTC: true,
            BrowserPref.timezone: true,
            BrowserPref.savePasswords: true
        ])
        appliedSignature = signature()
        DownloadManager.shared.onEvent = { [weak self] message in
            self?.showToast(message)
        }
        VaultMessageHandler.shared.onLogin = { [weak self] webView, host, username, password in
            self?.offerToSave(from: webView, host: host, username: username, password: password)
        }
    }

    var current: BrowserTab? {
        tabs.first { $0.id == currentID }
    }

    var homePage: String {
        defaults.string(forKey: BrowserPref.homePage) ?? "https://duckduckgo.com"
    }

    /// Turns what was typed into a page address, or into a search.
    static func resolve(_ text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.contains("://"), let url = URL(string: value) { return url }
        if !value.contains(" "), value.contains("."), let url = URL(string: "https://" + value) { return url }
        let id = UserDefaults.standard.string(forKey: BrowserPref.engine) ?? "duckduckgo"
        let base = engines.first { $0.id == id }?.base ?? engines[0].base
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        let query = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
        return URL(string: base + query)
    }

    // MARK: Start-up and exit lookup

    @MainActor
    func bootstrap() async {
        guard !started else { return }
        started = true
        // Find the exit's location first so the very first page already sees it.
        if defaults.bool(forKey: BrowserPref.spoofGPS) || defaults.bool(forKey: BrowserPref.timezone) {
            await detectExit()
        }
        openTab(homePage)
    }

    @MainActor
    func detectExit() async {
        isDetecting = true
        exitInfo = await ExitLocation.detect()
        isDetecting = false
        refreshScripts()
    }

    // MARK: Tabs

    @discardableResult
    func openTab(_ address: String? = nil, isPrivate: Bool = false,
                 configuration: WKWebViewConfiguration? = nil) -> BrowserTab {
        let config = configuration ?? makeConfiguration(isPrivate: isPrivate)
        if configuration != nil {
            install(on: config.userContentController, desktop: defaults.bool(forKey: BrowserPref.desktop))
        }
        let tab = BrowserTab(configuration: config, isPrivate: isPrivate,
                             desktop: defaults.bool(forKey: BrowserPref.desktop), session: self)
        applyAgent(to: tab)
        tabs.append(tab)
        currentID = tab.id
        if let address, !address.isEmpty { tab.load(address) }
        return tab
    }

    func select(_ tab: BrowserTab) {
        currentID = tab.id
    }

    func close(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        if tabs.isEmpty {
            openTab(homePage)
        } else if currentID == tab.id {
            currentID = tabs[min(index, tabs.count - 1)].id
        }
    }

    func closeAll() {
        tabs.removeAll()
        openTab(homePage)
    }

    func toggleDesktop(_ tab: BrowserTab) {
        tab.desktopMode.toggle()
        applyAgent(to: tab)
        refreshScripts()
        tab.webView.reloadFromOrigin()
    }

    // MARK: Zoom and translation

    func zoom(_ tab: BrowserTab, direction: Int) {
        guard let host = tab.webView.url?.host, !host.isEmpty else { return }
        let level = PageZoom.step(from: PageZoom.level(for: host), direction: direction)
        PageZoom.save(level, for: host)
        tab.webView.pageZoom = CGFloat(level)
        showToast("Zoom \(Int((level * 100).rounded()))%")
    }

    func resetZoom(_ tab: BrowserTab) {
        guard let host = tab.webView.url?.host, !host.isEmpty else { return }
        PageZoom.save(1.0, for: host)
        tab.webView.pageZoom = 1.0
        showToast("Zoom 100%")
    }

    @MainActor
    func translate(_ tab: BrowserTab) async {
        showToast("Translating to \(PageTranslator.name(for: PageTranslator.target))…")
        do {
            try await PageTranslator.translate(tab.webView, to: PageTranslator.target)
        } catch PageTranslator.Failure.noText {
            showToast("No text to translate")
        } catch {
            showToast("Translation unavailable")
        }
    }

    func showOriginal(_ tab: BrowserTab) {
        PageTranslator.restore(tab.webView)
        showToast("Original page restored")
    }

    // MARK: Messages and saved passwords

    func showToast(_ message: String) {
        toast = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.toast == message { self?.toast = nil }
        }
    }

    /// Offers to save a login the page just sent (never from a private tab).
    func offerToSave(from webView: WKWebView?, host: String, username: String, password: String) {
        guard defaults.bool(forKey: BrowserPref.savePasswords) else { return }
        if let tab = tabs.first(where: { $0.webView === webView }), tab.isPrivate { return }
        if PasswordVault.shared.hasSame(host: host, username: username, newPassword: password) { return }
        pendingLogin = PendingLogin(host: host, username: username, password: password)
    }

    /// Fills the saved login into the open page after Face ID or the passcode.
    @MainActor
    func fill(_ login: SavedLogin, in tab: BrowserTab) async {
        let pageHost = PasswordVault.normalized(tab.webView.url?.host ?? "")
        guard pageHost == login.host else { return }
        let allowed = await PasswordVault.authenticate(reason: "Fill your saved password for \(login.host)")
        guard allowed, let password = PasswordVault.shared.password(for: login) else { return }
        tab.webView.evaluateJavaScript(VaultScripts.fillScript(username: login.username, password: password)) { _, _ in }
    }

    // MARK: Settings

    /// Applies changed settings to every tab, and reloads the open page when something changed.
    func applySettings() {
        let now = signature()
        guard now != appliedSignature else { return }
        appliedSignature = now
        for tab in tabs { applyAgent(to: tab) }
        refreshScripts()
        reloadCurrent()
    }

    func reloadCurrent() {
        if let tab = current, tab.webView.url != nil { tab.webView.reloadFromOrigin() }
    }

    func reshuffleUserAgent() {
        randomPreset = BrowserSession.presets.randomElement() ?? randomPreset
        for tab in tabs { applyAgent(to: tab) }
        reloadCurrent()
    }

    private func signature() -> String {
        [BrowserPref.userAgent, BrowserPref.customUA, BrowserPref.spoofGPS,
         BrowserPref.webRTC, BrowserPref.timezone, BrowserPref.desktop, BrowserPref.savePasswords,
         FingerprintShield.enabledKey, FingerprintShield.seedKey]
            .map { "\(defaults.object(forKey: $0) ?? "")" }
            .joined(separator: "|")
    }

    // MARK: User-Agent and page scripts

    func applyAgent(to tab: BrowserTab) {
        tab.webView.customUserAgent = userAgentString(desktop: tab.desktopMode)
    }

    private func userAgentString(desktop: Bool) -> String? {
        let choice = defaults.string(forKey: BrowserPref.userAgent) ?? "system"
        if choice == "system" { return nil }
        if choice == "custom" {
            let text = (defaults.string(forKey: BrowserPref.customUA) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        var preset: UserAgentPreset? = choice == "random" ? randomPreset : UserAgentPreset(rawValue: choice)
        if desktop, let chosen = preset {
            switch chosen {
            case .safariMobile: preset = .safariDesktop
            case .chromeAndroid: preset = .chromeDesktop
            default: break
            }
        }
        return preset?.value
    }

    private func makeConfiguration(isPrivate: Bool) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = isPrivate ? WKWebsiteDataStore.nonPersistent() : WKWebsiteDataStore.default()
        configuration.allowsInlineMediaPlayback = true
        install(on: configuration.userContentController, desktop: defaults.bool(forKey: BrowserPref.desktop))
        return configuration
    }

    func refreshScripts() {
        for tab in tabs { install(on: tab.webView.configuration.userContentController, desktop: tab.desktopMode) }
    }

    private func install(on controller: WKUserContentController, desktop: Bool = false) {
        controller.removeAllUserScripts()
        controller.removeScriptMessageHandler(forName: VaultMessageHandler.name)
        if defaults.bool(forKey: BrowserPref.savePasswords) {
            controller.add(VaultMessageHandler.shared, name: VaultMessageHandler.name)
            controller.addUserScript(WKUserScript(source: VaultScripts.capture,
                                                  injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true))
        }
        var sources: [String] = []
        var timeZoneSource: String?
        if defaults.bool(forKey: BrowserPref.webRTC) { sources.append(ExitLocation.webRTCScript) }
        if let info = exitInfo {
            if defaults.bool(forKey: BrowserPref.timezone) {
                timeZoneSource = info.spoofScript
                sources.append(info.spoofScript)
            }
            if defaults.bool(forKey: BrowserPref.spoofGPS), info.hasCoordinates { sources.append(info.geoScript) }
        }
        // Last, so it can also make the scripts above look native, share the time zone with workers,
        // and re-run the same scripts inside script-created iframes.
        if let shield = FingerprintShield.script(userAgent: userAgentString(desktop: desktop), desktop: desktop,
                                                 timeZoneScript: timeZoneSource, extraScripts: sources) {
            sources.append(shield)
        }
        for source in sources {
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false))
        }
    }
}
