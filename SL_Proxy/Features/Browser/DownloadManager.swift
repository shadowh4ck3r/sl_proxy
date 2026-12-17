import SwiftUI
import WebKit

/// One download that is in progress.
final class DownloadItem: ObservableObject, Identifiable {
    enum State {
        case downloading, finished, failed
    }

    let id = UUID()
    let filename: String
    let fileURL: URL
    @Published var progress = 0.0
    @Published var state = State.downloading

    init(filename: String, fileURL: URL) {
        self.filename = filename
        self.fileURL = fileURL
    }
}

/// Saves the files the browser downloads into the app's Downloads folder.
final class DownloadManager: NSObject, ObservableObject, WKDownloadDelegate {
    static let shared = DownloadManager()

    @Published private(set) var active: [DownloadItem] = []
    @Published private(set) var saved: [URL] = []
    /// Called with short messages such as "Saved report.pdf".
    var onEvent: ((String) -> Void)?

    private var items: [ObjectIdentifier: DownloadItem] = [:]
    private var observers: [ObjectIdentifier: NSKeyValueObservation] = [:]

    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    private override init() {
        super.init()
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        reload()
    }

    func attach(_ download: WKDownload) {
        download.delegate = self
    }

    func reload() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: Self.folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
        }
        saved = urls.sorted { date($0) > date($1) }
    }

    func size(of url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        reload()
    }

    func deleteAll() {
        for url in saved { try? FileManager.default.removeItem(at: url) }
        reload()
    }

    /// A free file name in the Downloads folder: "name (1).ext" when "name.ext" is taken.
    private func uniqueURL(for suggested: String) -> URL {
        var name = suggested.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if name.isEmpty { name = "download" }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = Self.folder.appendingPathComponent(name)
        var number = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base) (\(number))" : "\(base) (\(number)).\(ext)"
            candidate = Self.folder.appendingPathComponent(next)
            number += 1
        }
        return candidate
    }

    // MARK: WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let target = uniqueURL(for: suggestedFilename)
        let item = DownloadItem(filename: target.lastPathComponent, fileURL: target)
        let key = ObjectIdentifier(download)
        items[key] = item
        active.append(item)
        observers[key] = download.progress.observe(\.fractionCompleted) { progress, _ in
            let value = progress.fractionCompleted
            DispatchQueue.main.async { item.progress = value }
        }
        onEvent?("Downloading \(item.filename)")
        completionHandler(target)
    }

    func downloadDidFinish(_ download: WKDownload) {
        finish(download, state: .finished)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        finish(download, state: .failed)
    }

    private func finish(_ download: WKDownload, state: DownloadItem.State) {
        let key = ObjectIdentifier(download)
        observers[key] = nil
        guard let item = items.removeValue(forKey: key) else { return }
        item.state = state
        if state == .finished {
            item.progress = 1
            onEvent?("Saved \(item.filename)")
        } else {
            try? FileManager.default.removeItem(at: item.fileURL)
            onEvent?("Download failed: \(item.filename)")
        }
        active.removeAll { $0.id == item.id }
        reload()
    }
}
