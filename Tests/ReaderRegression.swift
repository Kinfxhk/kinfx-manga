// Run on macOS with mkdir -p build && swiftc KinFxManga/MangaModelsAndStore.swift Tests/ReaderRegression.swift -o build/ReaderRegression && build/ReaderRegression
import Foundation

@main
struct ReaderRegression {
    @MainActor
    static func main() async throws {
        for solo in [false, true] {
            for count in 0...100 {
                let layout = MangaSpreadLayout(pageCount: count, firstPageSolo: solo)
                var start = 0
                for spread in 0..<layout.count {
                    precondition(start < count && layout.firstPage(in: spread) == start)
                    let end = min(count, start + (solo && spread == 0 ? 1 : 2))
                    for page in start..<end {
                        precondition(layout.spread(for: page) == spread)
                    }
                    start = end
                }
                precondition(start == count)
            }
        }
        let server = URL(string: "https://example.org/proxy/?lang=zh")!
        let page = MangaURL.join(server, "/images/ch%2F1.jpg?src=a%26b")
        precondition(page?.absoluteString == "https://example.org/proxy/images/ch%2F1.jpg?lang=zh&src=a%26b")
        let unescaped = MangaURL.join(server, "img?q=漫畫 100%")
        precondition(unescaped?.query(percentEncoded: false) == "lang=zh&q=漫畫 100%")
        precondition(MangaURL.join(server, "  ") == nil)
        let keys = [
            MangaDownloadManager.storageKey(source: "site", comicID: "a|b", chapterID: "c"),
            MangaDownloadManager.storageKey(source: "site", comicID: "a", chapterID: "b|c"),
            MangaDownloadManager.storageKey(source: "site", comicID: "a%7Cb", chapterID: "c")
        ]
        precondition(Set(keys).count == keys.count)
        let book = MangaItem(id: "1", source: "site", title: "Test", subtitle: nil, cover: "", tags: nil, language: nil)
        let bookmark = BookmarkedManga(
            item: book, categoryFolder: "A", addedAt: Date(), lastChapterID: "c",
            lastPageIndex: .max, totalPages: 12, chapterProgress: ["b": -2, "c": .max]
        )
        let restored = try MangaJSON.decode(BookmarkedManga.self, from: MangaJSON.encode(bookmark))
        precondition(restored.savedPage(for: "a") == nil && restored.savedPage(for: "b") == 0)
        precondition(restored.lastPageNumber == 12 && restored.progressFraction == 1)
        var imported = restored
        imported.lastChapterID = nil
        imported.lastPageIndex = 7
        precondition(imported.resumePage(for: "a", pageCount: 12) == 7)
        precondition(imported.resumePage(for: "a", pageCount: 4) == 3)
        precondition(imported.resumePage(for: "b", pageCount: 12) == 0)
        precondition(restored.resumePage(for: "a", pageCount: 12) == 0)

        await checkDiscoveryRetry()
        for action in ["organize", "refresh-updates"] {
            try await checkLibrarySync(book, action: action)
        }
        print("Reader regression checks passed")
    }

    @MainActor
    private static func checkDiscoveryRetry() async {
        var attempts = 0
        let startup = RequestGate()
        let api = MangaAPIClient { candidates in
            attempts += 1
            if attempts == 1 {
                await startup.pause()
                return nil
            }
            return candidates.first
        }
        let first = Task { await api.discover() }
        await startup.waitUntilPaused()
        Task { startup.resume() }
        await api.discover()
        await first.value
        precondition(api.isOnline && attempts == 2)
        await api.discover()
        precondition(attempts == 2)
    }

    @MainActor
    private static func checkLibrarySync(_ book: MangaItem, action: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try MangaDisk.writeAtomic(MangaJSON.encode(["A"]), to: directory.appendingPathComponent("folders.json"))

        var servers = ["https://first.example.org", "https://second.example.org"]
        let api = MangaAPIClient { _ in URL(string: servers.removeFirst()) }
        let write = RequestGate()
        let staleRead = RequestGate()
        var snapshot = Data(#"{"bookmarks":[]}"#.utf8)
        var requests: [String] = []
        var failSync = false
        let store = MangaLibraryStore(directory: directory, api: api) { request in
            let url = request.url!
            requests.append(url.lastPathComponent)
            if url.lastPathComponent == "sync" {
                if failSync { throw URLError(.timedOut) }
                if requests.count == 1 { await write.pause() }
                snapshot = request.httpBody!
            } else if requests.count > 2 {
                await staleRead.pause()
                snapshot = Data(#"{"bookmarks":[]}"#.utf8)
            }
            return (snapshot, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        func performAction() async {
            if action == "organize" {
                await store.autoOrganizeViaServer()
            } else {
                await store.refreshLiveUpdates()
            }
        }

        store.updateProgress(for: book, chapterID: "c", chapterTitle: "C", pageIndex: 7, totalPages: 10)
        await write.waitUntilPaused()
        Task { write.resume() }
        await performAction()
        precondition(requests == ["sync", action])
        precondition(store.bookmark(for: book)?.lastPageIndex == 7)

        // A response from the previous server must not replace the current shelf.
        let oldRequest = Task { await performAction() }
        await staleRead.waitUntilPaused()
        await api.discover(force: true)
        staleRead.resume()
        await oldRequest.value
        precondition(store.bookmark(for: book)?.lastPageIndex == 7)

        // A failed write must not let a stale server snapshot undo a local rewind.
        requests.removeAll()
        failSync = true
        store.updateProgress(for: book, chapterID: "c", chapterTitle: "C", pageIndex: 2, totalPages: 10)
        await performAction()
        precondition(!requests.isEmpty && requests.allSatisfy { $0 == "sync" })
        precondition(store.bookmark(for: book)?.lastPageIndex == 2)
        let disk = try Data(contentsOf: directory.appendingPathComponent("bookmarks.json"))
        let saved = try MangaJSON.decode([BookmarkedManga].self, from: disk)
        precondition(saved.first?.lastPageIndex == 2)
    }
}

/// Hold a response until a second caller has entered the operation on the main actor.
@MainActor
private final class RequestGate {
    private var pending: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation { pending = $0 }
    }

    func waitUntilPaused() async {
        let deadline = ContinuousClock.now + .seconds(5)
        while pending == nil {
            precondition(ContinuousClock.now < deadline, "Expected request did not start")
            await Task.yield()
        }
    }

    func resume() {
        pending?.resume()
        pending = nil
    }
}
