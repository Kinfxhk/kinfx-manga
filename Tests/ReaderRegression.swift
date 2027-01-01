// Run on macOS with mkdir -p build && swiftc KinFxManga/MangaModelsAndStore.swift Tests/ReaderRegression.swift -o build/ReaderRegression && build/ReaderRegression
import Foundation

@main
struct ReaderRegression {
    static func main() throws {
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
        let server = URL(string: "https://example.org/proxy/?key=abc")!
        let page = MangaURL.join(server, "/images/ch%2F1.jpg?src=a%26b")
        precondition(page?.absoluteString == "https://example.org/proxy/images/ch%2F1.jpg?key=abc&src=a%26b")
        let unescaped = MangaURL.join(server, "img?q=漫畫 100%")
        precondition(unescaped?.query(percentEncoded: false) == "key=abc&q=漫畫 100%")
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
        print("Reader regression checks passed")
    }
}
