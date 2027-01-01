// Run on macOS with swiftc KinFxManga/MangaModelsAndStore.swift Tests/ReaderRegression.swift -o build/ReaderRegression && build/ReaderRegression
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
        print("Reader regression checks passed")
    }
}
