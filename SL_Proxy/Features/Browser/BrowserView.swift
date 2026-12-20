import SwiftUI
import WebKit

/// New Tab button in the tab switcher: the bottom bar on iPhone, the toolbar on Mac.
private let newTabPlacement: ToolbarItemPlacement = {
    #if targetEnvironment(macCatalyst)
    return .primaryAction
    #else
    return .bottomBar
    #endif
}()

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
    @ObservedObject private var downloads = DownloadManager.shared
    let close: () -> Void

    @State private var addressText = ""
    @FocusState private var addressFocused: Bool
    @State private var showTabs = false
    @State private var showMenu = false
    @State private var showBookmarks = false
    @State private var showHistory = false
    @State private var showSettings = false
    @State private var showClear = false
    @State private var showDownloads = false
    @State private var showPasswords = false
    @State private var showCookies = false

    var body: some View {
        VStack(spacing: 0) {
            addressBar
            if tab.hasLoginForm, !tab.loginChoices.isEmpty { autofillBar }
            ZStack(alignment: .top) {
                WebViewHost(webView: tab.webView)
                if tab.isLoading {
                    ProgressView(value: tab.progress)
                        .tint(Brand.orange)
                }
            }
            bottomBar
        }
        .overlay(alignment: .bottom) { toastView }
        .onAppear { addressText = tab.urlString }
        .onChange(of: tab.urlString) { newValue in
            if !addressFocused { addressText = newValue }
            PageZoom.apply(to: tab.webView)
        }
        .sheet(isPresented: $showTabs) { TabsSheet(session: session) }
        .sheet(isPresented: $showMenu) { menuSheet }
        .sheet(isPresented: $showBookmarks) { BookmarksSheet(tab: tab) }
        .sheet(isPresented: $showHistory) { HistorySheet(tab: tab) }
        .sheet(isPresented: $showDownloads) { DownloadsSheet() }
        .sheet(isPresented: $showPasswords) { PasswordsSheet() }
        .sheet(isPresented: $showCookies) { CookieManagerView(webView: tab.webView) }
        .alert("Save password?",
               isPresented: Binding(get: { session.pendingLogin != nil },
                                    set: { if !$0 { session.pendingLogin = nil } }),
               presenting: session.pendingLogin) { login in
            Button("Save") {
                PasswordVault.shared.save(host: login.host, username: login.username, password: login.password)
                session.pendingLogin = nil
            }
            Button("Not now", role: .cancel) { session.pendingLogin = nil }
        } message: { login in
            Text(login.username.isEmpty ? "Save the password for \(login.host)?"
                                        : "Save the password for \(login.username) on \(login.host)?")
        }
        .sheet(isPresented: $showSettings, onDismiss: { session.applySettings() }) {
            BrowserSettingsView(session: session)
        }
    }

    // MARK: Autofill and messages

    private var autofillBar: some View {
        Group {
            if tab.loginChoices.count == 1, let login = tab.loginChoices.first {
                Button { Task { await session.fill(login, in: tab) } } label: {
                    fillLabel("Fill password for \(login.username.isEmpty ? login.host : login.username)")
                }
            } else {
                Menu {
                    ForEach(tab.loginChoices) { login in
                        Button(login.username.isEmpty ? login.host : login.username) {
                            Task { await session.fill(login, in: tab) }
                        }
                    }
                } label: { fillLabel("Fill saved password") }
            }
        }
        .tint(Brand.orange)
        .padding(.bottom, 6)
    }

    private func fillLabel(_ title: String) -> some View {
        Label(title, systemImage: "key.fill")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.white.opacity(0.1)))
    }

    @ViewBuilder
    private var toastView: some View {
        if let message = session.toast {
            Text(message)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Capsule().fill(Color.black.opacity(0.85)))
                .overlay(Capsule().stroke(Color.orange.opacity(0.6), lineWidth: 1))
                .padding(.bottom, 74)
        }
    }

    // MARK: Bars

    private var addressBar: some View {
        HStack(spacing: 10) {
#if !targetEnvironment(macCatalyst)
            Button { close() } label: { Image(systemName: "chevron.left") }
                .tint(Brand.orange)
#endif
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
                    Button { switchSheet { showDownloads = true } } label: {
                        Label(downloads.active.isEmpty ? "Downloads" : "Downloads (\(downloads.active.count))",
                              systemImage: "arrow.down.circle")
                    }
                    Button { switchSheet { showPasswords = true } } label: { Label("Passwords", systemImage: "key") }
                    Button { switchSheet { showCookies = true } } label: { Label("Cookies", systemImage: "birthday.cake") }
                    Button {
                        showMenu = false
                        session.zoom(tab, direction: 1)
                    } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                    Button {
                        showMenu = false
                        session.zoom(tab, direction: -1)
                    } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                    Button {
                        showMenu = false
                        session.resetZoom(tab)
                    } label: { Label("Reset Zoom", systemImage: "1.magnifyingglass") }
                    Button {
                        showMenu = false
                        Task { await session.translate(tab) }
                    } label: { Label("Translate to \(PageTranslator.name(for: PageTranslator.target))", systemImage: "translate") }
                    Button {
                        showMenu = false
                        session.showOriginal(tab)
                    } label: { Label("Show Original", systemImage: "arrow.uturn.backward") }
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
                ToolbarItem(placement: newTabPlacement) {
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
    @State private var collapsed: Set<Date> = []
    @State private var dayToClear: Date?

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
                        if !collapsed.contains(group.day) {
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
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        store.removeHistory(entry.id)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Button {
                                if collapsed.contains(group.day) {
                                    collapsed.remove(group.day)
                                } else {
                                    collapsed.insert(group.day)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: collapsed.contains(group.day) ? "chevron.right" : "chevron.down")
                                        .font(.caption.weight(.bold))
                                    Text(group.day, style: .date)
                                    Text("(\(group.items.count))")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button { dayToClear = group.day } label: { Image(systemName: "trash") }
                        }
                        .textCase(nil)
                        .tint(Brand.orange)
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
            .confirmationDialog("Delete the history for this day?",
                                isPresented: Binding(get: { dayToClear != nil },
                                                     set: { if !$0 { dayToClear = nil } }),
                                titleVisibility: .visible) {
                Button("Delete day", role: .destructive) {
                    if let day = dayToClear { store.clearHistory(on: day) }
                    dayToClear = nil
                }
                Button("Cancel", role: .cancel) { dayToClear = nil }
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

// MARK: - Downloads and passwords

private struct DownloadRow: View {
    @ObservedObject var item: DownloadItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.filename).lineLimit(1)
            ProgressView(value: item.progress)
                .tint(Brand.orange)
        }
    }
}

private struct DownloadsSheet: View {
    @ObservedObject private var downloads = DownloadManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            List {
                if downloads.active.isEmpty && downloads.saved.isEmpty {
                    Text("No downloads yet. Files you download in the browser appear here.")
                        .foregroundStyle(.secondary)
                }
                if !downloads.active.isEmpty {
                    Section("In progress") {
                        ForEach(downloads.active) { item in DownloadRow(item: item) }
                    }
                }
                if !downloads.saved.isEmpty {
                    Section("Saved") {
                        ForEach(downloads.saved, id: \.self) { url in
                            ShareLink(item: url) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(url.lastPathComponent).lineLimit(1)
                                    Text(downloads.size(of: url))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { offsets in
                            let urls = offsets.map { downloads.saved[$0] }
                            urls.forEach { downloads.delete($0) }
                        }
                    }
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Delete all") { confirmDelete = true }
                        .tint(Brand.orange)
                        .disabled(downloads.saved.isEmpty)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                        .tint(Brand.orange)
                }
            }
            .confirmationDialog("Delete all downloaded files?", isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { downloads.deleteAll() }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

private struct PasswordsSheet: View {
    @ObservedObject private var vault = PasswordVault.shared
    @Environment(\.dismiss) private var dismiss
    @State private var unlocked = false
    @State private var notice = ""

    var body: some View {
        NavigationStack {
            Group {
                if unlocked { list } else { locked }
            }
            .navigationTitle("Passwords")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                        .tint(Brand.orange)
                }
            }
        }
        .task { unlocked = await PasswordVault.authenticate(reason: "Unlock your saved passwords") }
    }

    private var locked: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.largeTitle)
            Text("Your passwords are locked.")
            Button("Unlock") {
                Task { unlocked = await PasswordVault.authenticate(reason: "Unlock your saved passwords") }
            }
            .tint(Brand.orange)
        }
    }

    private var list: some View {
        List {
            if vault.logins.isEmpty {
                Text("No saved passwords. When you sign in to a site, the browser offers to save it.")
                    .foregroundStyle(.secondary)
            }
            ForEach(vault.logins) { login in
                Button { copy(login) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(login.host)
                        Text(login.username.isEmpty ? "No username" : login.username)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in
                let items = offsets.map { vault.logins[$0] }
                items.forEach { vault.delete($0) }
            }
            if !notice.isEmpty {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func copy(_ login: SavedLogin) {
        guard let password = vault.password(for: login) else { return }
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: password]],
                                      options: [.expirationDate: Date().addingTimeInterval(60),
                                                .localOnly: true])
        notice = "Password for \(login.host) copied. It leaves the clipboard in 60 seconds."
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
    @AppStorage(BrowserPref.savePasswords) private var savePasswords = true
    @AppStorage(FingerprintShield.enabledKey) private var antiFingerprint = true
    @State private var profileRenewed = false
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
                    Toggle("Offer to save passwords", isOn: $savePasswords)
                    Toggle("Anti-fingerprinting", isOn: $antiFingerprint)
                    Button(profileRenewed ? "New profile created" : "New fingerprint profile") {
                        FingerprintShield.newProfile()
                        profileRenewed = true
                    }
                    .disabled(!antiFingerprint || profileRenewed)
                    .tint(Brand.orange)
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
                    Text("Pages see the exit IP's position and time instead of yours. WebRTC protection allows only relayed connections, so video calls that need a direct link may not connect. With the proxy off, the lookup shows your real location. Anti-fingerprinting adds tiny fixed noise to canvas and WebGL output, matches platform, touch and graphics to the active User-Agent, and keeps Web Workers consistent. A new profile gives a new fingerprint. Some canvas-based sites may look slightly different.")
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
