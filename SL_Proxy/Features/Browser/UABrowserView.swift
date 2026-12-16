import SwiftUI
import WebKit

/// Settings > UA Browser
///
/// A small built-in browser whose User-Agent is chosen in the app (a preset, a random one, or a
/// custom string). The value is applied to the WKWebView itself, so both the `User-Agent` header
/// the website receives and `navigator.userAgent` in the page's JavaScript show it. A proxy cannot
/// do that for HTTPS traffic, because the header is encrypted inside the connection.
/// Network traffic goes the same way as the rest of the device: through the carrier profile's
/// proxy while connected.
final class UABrowserModel: ObservableObject {
    let webView: WKWebView
    @Published var isLoading = false
    @Published var currentURL = ""
    private var observers: [NSKeyValueObservation] = []

    init() {
        let configuration = WKWebViewConfiguration()
        // Private session: cookies and cache are not shared with Safari or between app launches.
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        observers.append(webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            self?.isLoading = view.isLoading
        })
        observers.append(webView.observe(\.url, options: [.new]) { [weak self] view, _ in
            self?.currentURL = view.url?.absoluteString ?? ""
        })
    }

    func load(_ text: String) {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if !value.contains("://") { value = "https://" + value }
        guard let url = URL(string: value) else { return }
        webView.load(URLRequest(url: url))
    }
}

private struct UAWebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct UABrowserView: View {
    @StateObject private var model = UABrowserModel()
    @AppStorage("browserUAChoice") private var choice = "random"
    @AppStorage("browserUACustom") private var customUA = ""
    @State private var randomUA = UABrowserView.pickRandom()
    @State private var addressText = "https://whoer.net"
    @State private var didLoad = false
    @State private var showUASheet = false

    private static let presets: [UserAgentPreset] = [
        .safariMobile, .chromeAndroid, .chromeDesktop, .safariDesktop, .firefoxDesktop, .edgeDesktop
    ]

    private static func pickRandom() -> String {
        presets.randomElement()?.value ?? ""
    }

    /// The User-Agent string in use right now.
    private var resolvedUA: String {
        let fallback = UserAgentPreset.safariMobile.value ?? ""
        switch choice {
        case "random":
            return randomUA
        case "custom":
            let trimmed = customUA.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? fallback : trimmed
        default:
            return UserAgentPreset(rawValue: choice)?.value ?? fallback
        }
    }

    var body: some View {
        ZStack {
            Brand.background
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    TextField("Address", text: $addressText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit { model.load(addressText) }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    Button {
                        if model.webView.url == nil {
                            model.load(addressText)
                        } else {
                            model.webView.reloadFromOrigin()
                        }
                    } label: {
                        Image(systemName: model.isLoading ? "hourglass" : "arrow.clockwise")
                    }
                    .tint(Brand.orange)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                UAWebViewHost(webView: model.webView)
            }
        }
        .navigationTitle("UA Browser")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showUASheet = true
                } label: {
                    Image(systemName: "person.text.rectangle")
                }
                .tint(Brand.orange)
            }
        }
        .sheet(isPresented: $showUASheet) { uaSheet }
        .onAppear {
            applyUserAgent(reload: false)
            if !didLoad {
                didLoad = true
                model.load(addressText)
            }
        }
        .onChange(of: choice) { _ in applyUserAgent(reload: true) }
        .onChange(of: customUA) { _ in applyUserAgent(reload: true) }
        .onChange(of: randomUA) { _ in applyUserAgent(reload: true) }
        .onChange(of: model.currentURL) { newValue in
            if !newValue.isEmpty { addressText = newValue }
        }
    }

    private var uaSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("User-Agent", selection: $choice) {
                        Text("Random").tag("random")
                        ForEach(Self.presets) { preset in
                            Text(preset.title).tag(preset.rawValue)
                        }
                        Text("Custom").tag("custom")
                    }
                    if choice == "random" {
                        Button("Pick another random User-Agent") {
                            randomUA = Self.pickRandom()
                        }
                        .tint(Brand.orange)
                    }
                    if choice == "custom" {
                        TextField("Custom User-Agent string", text: $customUA, axis: .vertical)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .lineLimit(2...6)
                    }
                } footer: {
                    Text("Applies to every page opened in this browser, and the page reloads when you change it. Random keeps one User-Agent until you pick another, so logins are not broken by a changing browser.")
                        .font(.caption2)
                }

                Section {
                    Text(resolvedUA)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                } header: {
                    Text("In use")
                }

                Section {
                    Button("whoer.net") { open("https://whoer.net") }
                    Button("httpbin.org/user-agent (header the server received)") {
                        open("https://httpbin.org/user-agent")
                    }
                } header: {
                    Text("Check it")
                } footer: {
                    Text("Only pages opened in this browser use this User-Agent. Other apps and Safari keep their own.")
                        .font(.caption2)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("User-Agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { showUASheet = false }
                        .tint(Brand.orange)
                }
            }
        }
    }

    private func open(_ address: String) {
        addressText = address
        showUASheet = false
        model.load(address)
    }

    private func applyUserAgent(reload: Bool) {
        model.webView.customUserAgent = resolvedUA
        if reload, model.webView.url != nil {
            model.webView.reloadFromOrigin()
        }
    }
}
