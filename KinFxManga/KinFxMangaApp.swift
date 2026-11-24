import SwiftUI

enum MangaZone: String, CaseIterable, Identifiable, Hashable {
    case bookshelf
    case explore
    case search
    case downloads
    case cookies

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bookshelf: return "書櫃"
        case .explore: return "探索"
        case .search: return "全域搜尋"
        case .downloads: return "離線書倉"
        case .cookies: return "圖源與備份"
        }
    }

    var symbol: String {
        switch self {
        case .bookshelf: return "books.vertical.fill"
        case .explore: return "safari.fill"
        case .search: return "magnifyingglass"
        case .downloads: return "arrow.down.circle.fill"
        case .cookies: return "shield.lefthalf.filled"
        }
    }

    static func fromLaunchArguments() -> MangaZone {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-initialTab"), index + 1 < args.count,
           let zone = MangaZone(rawValue: args[index + 1]) {
            return zone
        }
        if let raw = args.first(where: { $0.hasPrefix("-initialTab=") }) {
            let value = String(raw.dropFirst("-initialTab=".count))
            if let zone = MangaZone(rawValue: value) { return zone }
        }
        return .bookshelf
    }
}

@main
struct KinFxMangaApp: App {
    var body: some Scene {
        WindowGroup {
            KinFxMangaRoot()
                .environmentObject(MangaAPIClient.shared)
                .environmentObject(MangaLibraryStore.shared)
                .environmentObject(MangaDownloadManager.shared)
                .preferredColorScheme(.dark)
        }
    }
}

struct KinFxMangaRoot: View {
    @State private var selectedTab = MangaZone.fromLaunchArguments()
    @ObservedObject private var api = MangaAPIClient.shared
    @ObservedObject private var downloads = MangaDownloadManager.shared
    @ObservedObject private var router = MangaSearchRouter.shared

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab(MangaZone.bookshelf.title, systemImage: MangaZone.bookshelf.symbol, value: MangaZone.bookshelf) {
                NavigationStack {
                    MangaBookshelfView()
                }
            }

            Tab(MangaZone.explore.title, systemImage: MangaZone.explore.symbol, value: MangaZone.explore) {
                NavigationStack {
                    MangaExploreView()
                }
            }

            Tab(MangaZone.search.title, systemImage: MangaZone.search.symbol, value: MangaZone.search) {
                NavigationStack {
                    MangaGlobalSearchView()
                }
            }

            Tab(MangaZone.downloads.title, systemImage: MangaZone.downloads.symbol, value: MangaZone.downloads) {
                NavigationStack {
                    MangaDownloadsZoneView()
                }
            }
            .badge(downloads.downloads.count)

            Tab(MangaZone.cookies.title, systemImage: MangaZone.cookies.symbol, value: MangaZone.cookies) {
                NavigationStack {
                    CloudflareCookieBrowserView()
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(MangaReaderPalette.accent)
        .background(MangaReaderPalette.obsidian.ignoresSafeArea())
        .task {
            await api.discover()
        }
        .onChange(of: router.token) { _, token in
            guard token > 0 else { return }
            selectedTab = .search
        }
    }
}
