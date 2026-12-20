import SwiftUI
import WebKit

struct CookieDraft: Identifiable {
    let id = UUID()
    var original: HTTPCookie?
    var name = ""
    var value = ""
    var domain = ""
    var path = "/"
    var secure = false
    var httpOnly = false
    var hasExpiry = false
    var expires = Date().addingTimeInterval(60 * 60 * 24 * 30)

    init(host: String) {
        domain = host
    }

    init(cookie: HTTPCookie) {
        original = cookie
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        secure = cookie.isSecure
        httpOnly = cookie.isHTTPOnly
        if let date = cookie.expiresDate {
            hasExpiry = true
            expires = date
        }
    }
}

/// Modal sheet that lists, searches, adds, edits, deletes, imports and exports the cookies of the open site.
struct CookieManagerView: View {
    let webView: WKWebView

    @Environment(\.dismiss) private var dismiss
    @State private var cookies: [HTTPCookie] = []
    @State private var query = ""
    @State private var editor: CookieDraft?
    @State private var message: String?
    @State private var confirmClear = false

    private var host: String { webView.url?.host?.lowercased() ?? "" }
    private var store: WKHTTPCookieStore { webView.configuration.websiteDataStore.httpCookieStore }

    private var filtered: [HTTPCookie] {
        let text = query.trimmingCharacters(in: .whitespaces).lowercased()
        let sorted = cookies.sorted { ($0.domain, $0.name) < ($1.domain, $1.name) }
        guard !text.isEmpty else { return sorted }
        return sorted.filter {
            $0.name.lowercased().contains(text) || $0.value.lowercased().contains(text)
                || $0.domain.lowercased().contains(text)
        }
    }

    private static func title(_ format: CookieCodec.Format) -> String {
        format == .header ? "Header String" : format.rawValue
    }

    var body: some View {
        NavigationStack {
            List {
                if filtered.isEmpty {
                    Text(cookies.isEmpty ? "No cookies for \(host.isEmpty ? "this page" : host)." : "No matches.")
                        .foregroundStyle(.secondary)
                }
                ForEach(filtered, id: \.self) { cookie in
                    Button {
                        editor = CookieDraft(cookie: cookie)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(cookie.name).font(.headline).foregroundStyle(.primary)
                            Text(cookie.value.isEmpty ? "(empty)" : cookie.value)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Text(detail(cookie)).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .contextMenu {
                        Button("Copy Value") { UIPasteboard.general.string = cookie.value }
                        Button("Delete", role: .destructive) { remove(cookie) }
                    }
                    .swipeActions {
                        Button(role: .destructive) { remove(cookie) } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search cookies")
            .navigationTitle(host.isEmpty ? "Cookies" : host)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack {
                        Button { editor = CookieDraft(host: host) } label: { Image(systemName: "plus") }
                        Menu {
                            Menu("Import from Clipboard") {
                                ForEach(CookieCodec.Format.allCases) { format in
                                    Button(Self.title(format)) { importCookies(format) }
                                }
                                Button("Auto-detect") { importCookies(nil) }
                            }
                            Menu("Export to Clipboard") {
                                ForEach(CookieCodec.Format.allCases) { format in
                                    Button(Self.title(format)) { exportCookies(format) }
                                }
                            }
                            Button("Delete All", role: .destructive) { confirmClear = true }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .confirmationDialog("Delete all \(cookies.count) cookies for \(host)?", isPresented: $confirmClear,
                                titleVisibility: .visible) {
                Button("Delete All", role: .destructive) {
                    let count = cookies.count
                    for cookie in cookies { store.delete(cookie) }
                    notify("Deleted \(count) cookies")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { load() }
                }
            }
            .overlay(alignment: .bottom) {
                if let message {
                    Text(message)
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 20)
                        .transition(.opacity)
                }
            }
            .animation(.default, value: message)
            .sheet(item: $editor) { draft in
                CookieEditor(draft: draft) { saved in save(saved) }
            }
            .onAppear { load() }
        }
    }

    private func detail(_ cookie: HTTPCookie) -> String {
        var parts = [cookie.domain, cookie.path]
        if cookie.isSecure { parts.append("Secure") }
        if cookie.isHTTPOnly { parts.append("HttpOnly") }
        if let date = cookie.expiresDate {
            parts.append("expires " + date.formatted(date: .abbreviated, time: .shortened))
        } else {
            parts.append("session")
        }
        return parts.joined(separator: " · ")
    }

    private func notify(_ text: String) {
        message = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if message == text { message = nil }
        }
    }

    private func load() {
        let current = host
        store.getAllCookies { all in
            DispatchQueue.main.async {
                cookies = all.filter { CookieCodec.matches($0, host: current) }
            }
        }
    }

    private func remove(_ cookie: HTTPCookie) {
        store.delete(cookie) {
            DispatchQueue.main.async { load() }
        }
    }

    private func save(_ draft: CookieDraft) {
        guard let cookie = CookieCodec.makeCookie(name: draft.name, value: draft.value, domain: draft.domain,
                                                  path: draft.path, expires: draft.hasExpiry ? draft.expires : nil,
                                                  secure: draft.secure, httpOnly: draft.httpOnly) else {
            notify("Invalid cookie")
            return
        }
        let apply = {
            store.setCookie(cookie) {
                DispatchQueue.main.async {
                    load()
                    notify("Saved \(cookie.name)")
                }
            }
        }
        if let old = draft.original {
            store.delete(old) { DispatchQueue.main.async(execute: apply) }
        } else {
            apply()
        }
    }

    private func exportCookies(_ format: CookieCodec.Format) {
        guard !cookies.isEmpty else {
            notify("Nothing to export")
            return
        }
        UIPasteboard.general.string = CookieCodec.export(cookies, as: format)
        notify("Copied \(cookies.count) cookies as \(Self.title(format))")
    }

    private func importCookies(_ format: CookieCodec.Format?) {
        guard let text = UIPasteboard.general.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            notify("Clipboard is empty")
            return
        }
        let parsed = CookieCodec.parse(text, as: format, defaultHost: host)
        guard !parsed.isEmpty else {
            notify("No cookies found in clipboard")
            return
        }
        let group = DispatchGroup()
        for cookie in parsed {
            group.enter()
            store.setCookie(cookie) { group.leave() }
        }
        group.notify(queue: .main) {
            load()
            notify("Imported \(parsed.count) cookies")
        }
    }
}

private struct CookieEditor: View {
    @State var draft: CookieDraft
    let onSave: (CookieDraft) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Cookie") {
                    TextField("Name", text: $draft.name)
                    TextField("Value", text: $draft.value, axis: .vertical).lineLimit(1...6)
                    TextField("Domain", text: $draft.domain)
                    TextField("Path", text: $draft.path)
                }
                Section("Flags") {
                    Toggle("Secure", isOn: $draft.secure)
                    Toggle("HttpOnly", isOn: $draft.httpOnly)
                    Toggle("Expires", isOn: $draft.hasExpiry)
                    if draft.hasExpiry {
                        DatePicker("Date", selection: $draft.expires)
                    }
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(draft.original == nil ? "New Cookie" : "Edit Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") {
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty
                              || draft.domain.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
