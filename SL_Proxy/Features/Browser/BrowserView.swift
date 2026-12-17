import SwiftUI
import WebKit

private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// Settings > Browser
struct BrowserView: View {
    @ObservedObject private var session = BrowserSession.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Brand.background.ignoresSafeArea()
            if let tab = session.current {
                BrowserScreen(session: session, tab: tab, close: { dismiss() })
                    .id(tab.id)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(session.isDetecting ? "Detecting exit IP…" : "Opening browser…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task { await session.bootstrap() }
    }
}

// MARK: - Main screen

private struct BrowserScreen: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var store = BrowserStore.shared
    let close: () -> Void

    @State private var addressText = ""
    @FocusState private var addressFocused: Bool
    @State private var showTabs = false
    @State private var showMenu = false
    @State private var showBookmarks = false
    @State private var showHistory = false
    @State private var showSettings = false
    @State private var showClear = false

    var body: some View {
        VStack(spacing: 0) {
            addressBar
            ZStack(alignment: .top) {
                WebViewHost(webView: tab.webView)
                if tab.isLoading {
                    ProgressView(value: tab.progress)
                        .tint(Brand.orange)
                }
            }
            bottomBar
        }
        .onAppear { addressText = tab.urlString }
        .onChange(of: tab.urlString) { newValue in
            if !addressFocused { addressText = newValue }
        }
        .sheet(isPresented: $showTabs) { TabsSheet(session: session) }
        .sheet(isPresented: $showMenu) { menuSheet }
        .sheet(isPresented: $showBookmarks) { BookmarksSheet(tab: tab) }
        .sheet(isPresented: $showHistory) { HistorySheet(tab: tab) }
        .sheet(isPresented: $showSettings, onDismiss: { session.applySettings() }) {
            BrowserSettingsView(session: session)
        }
    }

    // MARK: Bars

    private var addressBar: some View {
        HStack(spacing: 10) {
            Button { close() } label: { Image(systemName: "chevron.left") }
                .tint(Brand.orange)
            HStack(spacing: 6) {
                Image(systemName: tab.isPrivate ? "eye.slash" : (tab.urlString.hasPrefix("https") ? "lock.fill" : "globe"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Search or enter address", text: $addressText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.webSearch)
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit {
                        tab.load(addressText)
                        addressFocused = false
                    }
                if tab.isLoading {
                    Button { tab.webView.stopLoading() } label: { Image(systemName: "xmark") }
                        .tint(Brand.orange)
                } else {
                    Button { reloadPage() } label: { Image(systemName: "arrow.clockwise") }
                        .tint(Brand.orange)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var bottomBar: some View {
        HStack {
            barButton("chevron.backward", disabled: !tab.canGoBack) { tab.webView.goBack() }
            barButton("chevron.forward", disabled: !tab.canGoForward) { tab.webView.goForward() }
            if let url = URL(string: tab.urlString), url.scheme?.hasPrefix("http") == true {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.title3)
                        .frame(maxWidth: .infinity)
                }
                .tint(Brand.orange)
            } else {
                barButton("square.and.arrow.up", disabled: true) {}
            }
            barButton("book") { showBookmarks = true }
            Button { showTabs = true } label: {
                ZStack {
                    Image(systemName: "square.on.square").font(.title3)
                    Text("\(session.tabs.count)")
                        .font(.system(size: 9, weight: .bold))
                        .offset(x: 1, y: 1)
                }
                .frame(maxWidth: .infinity)
            }
            .tint(Brand.orange)
            barButton("ellipsis") { showMenu = true }
        }
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private func barButton(_ symbol: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(maxWidth: .infinity)
        }
        .tint(Brand.orange)
        .disabled(disabled)
    }

    private func reloadPage() {
        if tab.webView.url == nil {
            tab.load(addressText)
        } else {
            tab.webView.reloadFromOrigin()
        }
    }

    // MARK: Menu

    private var menuSheet: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        store.toggleBookmark(title: tab.title, url: tab.urlString)
                        showMenu = false
                    } label: {
                        Label(store.isBookmarked(tab.urlString) ? "Remove Bookmark" : "Add Bookmark",
                              systemImage: store.isBookmarked(tab.urlString) ? "bookmark.slash" : "bookmark")
                    }
                    .disabled(!tab.urlString.hasPrefix("http"))
                    Button {
                        session.toggleDesktop(tab)
                        showMenu = false
                    } label: {
                        Label(tab.desktopMode ? "Request Mobile Website" : "Request Desktop Website",
                              systemImage: tab.desktopMode ? "iphone" : "desktopcomputer")
                    }
                }
                Section {
                    Button {
                        showMenu = false
                        session.openTab(session.homePage)
                    } label: { Label("New Tab", systemImage: "plus.square") }
                    Button {
                        showMenu = false
                        session.openTab(session.homePage, isPrivate: true)
                    } label: { Label("New Private Tab", systemImage: "eye.slash") }
                }
                Section {
                    Button { switchSheet { showBookmarks = true } } label: { Label("Bookmarks", systemImage: "book") }
                    Button { switchSheet { showHistory = true } } label: { Label("History", systemImage: "clock") }
                }
                Section {
                    Button(role: .destructive) { showClear = true } label: {
                        Label("Clear Browsing Data…", systemImage: "trash")
                    }
                    Button { switchSheet { showSettings = true } } label: {
                        Label("Browser Settings", systemImage: "gearshape")
                    }
                }
            }
            .navigationTitle("Menu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { showMenu = false }
                        .tint(Brand.orange)
                }
            }
            .confirmationDialog("Clear browsing data", isPresented: $showClear, titleVisibility: .visible) {
                Button("History", role: .destructive) { store.clearHistory() }
                Button("Cookies", role: .destructive) {
                    Task { await store.clearWebsiteData(.cookies) }
                }
                Button("Cache", role: .destructive) {
                    Task { await store.clearWebsiteData(.cache) }
                }
                Button("Everything", role: .destructive) {
                    store.clearHistory()
                    Task { await store.clearWebsiteData(.everything) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Closes the menu, then opens another sheet once the first one has gone.
    private func switchSheet(_ next: @escaping () -> Void) {
        showMenu = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { next() }
    }
}

// MARK: - Tabs

private struct TabsSheet: View {
    @ObservedObject var session: BrowserSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(session.tabs) { tab in
                        TabCard(tab: tab, selected: tab.id == session.currentID,
                                select: {
                                    session.select(tab)
                                    dismiss()
                                },
                                close: { session.close(tab) })
                    }
                }
                .padding()
            }
            .navigationTitle("\(session.tabs.count) Tabs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button { session.openTab(session.homePage, isPrivate: true); dismiss() } label: {
                            Label("New Private Tab", systemImage: "eye.slash")
                        }
                        Button(role: .destructive) { session.closeAll(); dismiss() } label: {
                            Label("Close All Tabs", systemImage: "xmark.square")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .tint(Brand.orange)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                        .tint(Brand.orange)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button { session.openTab(session.homePage); dismiss() } label: {
                        Label("New Tab", systemImage: "plus")
                    }
                    .tint(Brand.orange)
                }
            }
        }
    }
}

private struct TabCard: View {
    @ObservedObject var tab: BrowserTab
    let selected: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: tab.isPrivate ? "eye.slash" : "globe")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            Text(tab.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text(URL(string: tab.urlString)?.host ?? "")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(height: 110, alignment: .topLeading)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.orange : Color.clear, lineWidth: 2))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture(perform: select)
    }
}

// MARK: - Bookmarks and history

private struct BookmarksSheet: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var store = BrowserStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if store.bookmarks.isEmpty {
                    Text("No bookmarks yet. Open a page and choose Add Bookmark in the menu.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.bookmarks) { bookmark in
                    Button {
                        tab.load(bookmark.url)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bookmark.title).lineLimit(1)
                            Text(bookmark.url)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .onDelete { store.removeBookmarks(at: $0) }
            }
            .navigationTitle("Bookmarks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { EditButton().tint(Brand.orange) }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                        .tint(Brand.orange)
                }
            }
        }
    }
}

private struct HistorySheet: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var store = BrowserStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var showClear = false

    private var groups: [(day: Date, items: [HistoryEntry])] {
        let text = query.trimmingCharacters(in: .whitespaces).lowercased()
        let matching = text.isEmpty ? store.history : store.history.filter {
            $0.title.lowercased().contains(text) || $0.url.lowercased().contains(text)
        }
        let calendar = Calendar.current
        let byDay = Dictionary(grouping: matching) { calendar.startOfDay(for: $0.date) }
        return byDay.keys.sorted(by: >).map { (day: $0, items: byDay[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                if store.history.isEmpty {
                    Text("No history.").foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.day) { group in
                    Section {
                        ForEach(group.items) { entry in
                            Button {
                                tab.load(entry.url)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title).lineLimit(1)
                                    Text(entry.url)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    } header: {
                        Text(group.day, style: .date)
                    }
                }
            }
            .searchable(text: $query)
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Clear") { showClear = true }
                        .tint(Brand.orange)
                        .disabled(store.history.isEmpty)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                        .tint(Brand.orange)
                }
            }
            .confirmationDialog("Clear history", isPresented: $showClear, titleVisibility: .visible) {
                Button("Last hour", role: .destructive) {
                    store.clearHistory(since: Date().addingTimeInterval(-3600))
                }
                Button("Today", role: .destructive) {
                    store.clearHistory(since: Calendar.current.startOfDay(for: Date()))
                }
                Button("All time", role: .destructive) { store.clearHistory() }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

// MARK: - Settings

private struct BrowserSettingsView: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject private var store = BrowserStore.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BrowserPref.homePage) private var homePage = "https://duckduckgo.com"
    @AppStorage(BrowserPref.engine) private var engine = "duckduckgo"
    @AppStorage(BrowserPref.userAgent) private var userAgent = "system"
    @AppStorage(BrowserPref.customUA) private var customUA = ""
    @AppStorage(BrowserPref.desktop) private var desktop = false
    @AppStorage(BrowserPref.spoofGPS) private var spoofGPS = true
    @AppStorage(BrowserPref.webRTC) private var webRTC = true
    @AppStorage(BrowserPref.timezone) private var matchTimezone = true
    @State private var notice = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Home page", text: $homePage)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Picker("Search engine", selection: $engine) {
                        ForEach(BrowserSession.engines, id: \.id) { item in
                            Text(item.title).tag(item.id)
                        }
                    }
                } header: {
                    Text("General")
                }

                Section {
                    Toggle("Request desktop sites by default", isOn: $desktop)
                    Picker("User-Agent", selection: $userAgent) {
                        Text("System default").tag("system")
                        Text("Random").tag("random")
                        ForEach(BrowserSession.presets) { preset in
                            Text(preset.title).tag(preset.rawValue)
                        }
                        Text("Custom").tag("custom")
                    }
                    if userAgent == "random" {
                        Button("Pick another random User-Agent") { session.reshuffleUserAgent() }
                            .tint(Brand.orange)
                    }
                    if userAgent == "custom" {
                        TextField("Custom User-Agent string", text: $customUA, axis: .vertical)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .lineLimit(2...6)
                    }
                } header: {
                    Text("Websites")
                } footer: {
                    Text("The User-Agent applies to pages opened in this browser only. In desktop mode a mobile User-Agent is swapped for its desktop twin.")
                        .font(.caption2)
                }

                Section {
                    Toggle("Spoof GPS to the exit IP", isOn: $spoofGPS)
                    Toggle("Match time zone to the exit IP", isOn: $matchTimezone)
                    Toggle("WebRTC protection", isOn: $webRTC)
                    if let info = session.exitInfo {
                        LabeledContent("IP", value: info.ip)
                        if !info.place.isEmpty { LabeledContent("Location", value: info.place) }
                        LabeledContent("Time zone", value: info.timeZoneID)
                        LabeledContent("Local time", value: info.localTimeText)
                    } else {
                        Text(session.isDetecting ? "Detecting…" : "Could not detect the exit IP.")
                            .foregroundStyle(.secondary)
                    }
                    Button(session.isDetecting ? "Detecting…" : "Detect again") {
                        Task {
                            await session.detectExit()
                            session.reloadCurrent()
                        }
                    }
                    .disabled(session.isDetecting)
                    .tint(Brand.orange)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Pages see the exit IP's position and time instead of yours. WebRTC protection allows only relayed connections, so video calls that need a direct link may not connect. With the proxy off, the lookup shows your real location.")
                        .font(.caption2)
                }

                Section {
                    Button("Clear history") {
                        store.clearHistory()
                        notice = "History cleared."
                    }
                    Button("Clear cookies") {
                        Task {
                            await store.clearWebsiteData(.cookies)
                            notice = "Cookies cleared."
                        }
                    }
                    Button("Clear cache") {
                        Task {
                            await store.clearWebsiteData(.cache)
                            notice = "Cache cleared."
                        }
                    }
                    Button("Clear everything", role: .destructive) {
                        store.clearHistory()
                        Task {
                            await store.clearWebsiteData(.everything)
                            notice = "All browsing data cleared."
                        }
                    }
                } header: {
                    Text("Storage and Data")
                } footer: {
                    Text(notice.isEmpty ? "Cookies and logins are kept between launches until you clear them." : notice)
                        .font(.caption2)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Browser Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                        .tint(Brand.orange)
                }
            }
        }
    }
}
