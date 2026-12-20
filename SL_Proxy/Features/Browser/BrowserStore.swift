import Foundation
import WebKit

struct Bookmark: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
}

struct HistoryEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var date: Date
}

/// Bookmarks and history are kept in a JSON file. Cookies and other site data stay in WebKit's
/// own store, which keeps them between launches until the user clears them.
final class BrowserStore: ObservableObject {
    static let shared = BrowserStore()

    @Published private(set) var bookmarks: [Bookmark] = []
    @Published private(set) var history: [HistoryEntry] = []

    private struct Snapshot: Codable {
        var bookmarks: [Bookmark]
        var history: [HistoryEntry]
    }

    private let fileURL: URL

    private init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("browser.json")
        if let data = try? Data(contentsOf: fileURL),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            bookmarks = snapshot.bookmarks
            history = snapshot.history
        }
    }

    private func save() {
        let snapshot = Snapshot(bookmarks: bookmarks, history: history)
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    // MARK: Bookmarks

    func isBookmarked(_ url: String) -> Bool {
        bookmarks.contains { $0.url == url }
    }

    func toggleBookmark(title: String, url: String) {
        if let index = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.insert(Bookmark(title: title.isEmpty ? url : title, url: url), at: 0)
        }
        save()
    }

    func removeBookmarks(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where index < bookmarks.count {
            bookmarks.remove(at: index)
        }
        save()
    }

    // MARK: History

    func record(title: String, url: String) {
        guard url.hasPrefix("http") else { return }
        let entry = HistoryEntry(title: title.isEmpty ? url : title, url: url, date: Date())
        if let first = history.first, first.url == url {
            history[0] = entry
        } else {
            history.insert(entry, at: 0)
        }
        if history.count > 1000 { history.removeLast(history.count - 1000) }
        save()
    }

    func removeHistory(_ id: UUID) {
        history.removeAll { $0.id == id }
        save()
    }

    /// Removes everything visited on the same day as `day`.
    func clearHistory(on day: Date) {
        let calendar = Calendar.current
        history.removeAll { calendar.isDate($0.date, inSameDayAs: day) }
        save()
    }

    /// Removes the history from `date` until now, or all of it when `date` is nil.
    func clearHistory(since date: Date? = nil) {
        if let date {
            history.removeAll { $0.date >= date }
        } else {
            history.removeAll()
        }
        save()
    }

    // MARK: Cookies and site data

    enum DataKind {
        case cookies, cache, everything
    }

    @MainActor
    func clearWebsiteData(_ kind: DataKind) async {
        let types: Set<String>
        switch kind {
        case .cookies:
            types = [WKWebsiteDataTypeCookies]
        case .cache:
            types = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                     WKWebsiteDataTypeOfflineWebApplicationCache]
        case .everything:
            types = WKWebsiteDataStore.allWebsiteDataTypes()
        }
        await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
    }
}
