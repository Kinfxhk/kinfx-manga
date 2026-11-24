import SwiftUI

// MARK: - Chrome

extension View {
    func mangaGlass(radius: CGFloat = 22) -> some View {
        background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
    }

    func mangaScreen() -> some View {
        background(Color.obsidian.ignoresSafeArea())
            .preferredColorScheme(.dark)
    }
}

struct MangaWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

enum MangaGrid {
    static func columnCount(for width: CGFloat) -> Int {
        let saved = UserDefaults.standard.integer(forKey: "kinfx.manga.shelfColumns")
        if (2...6).contains(saved) { return saved }
        let inner = max(0, width - 40)
        if inner >= 1000 { return 5 }
        if inner >= 760 { return 4 }
        return 3
    }

    static func columns(for width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 16), count: columnCount(for: width))
    }

    static func columns(count: Int) -> [GridItem] {
        let clamped = min(6, max(2, count))
        let spacing: CGFloat = clamped >= 5 ? 10 : 16
        return Array(repeating: GridItem(.flexible(), spacing: spacing), count: clamped)
    }
}

struct MangaFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + (x > 0 ? spacing : 0)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct MangaPill: View {
    var title: String
    var selected: Bool
    var systemImage: String?

    init(_ title: String, selected: Bool, systemImage: String? = nil) {
        self.title = title
        self.selected = selected
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .foregroundStyle(selected ? Color.obsidian : Color.white)
        .background {
            if selected {
                Capsule().fill(Color.white)
            } else {
                Capsule().fill(.ultraThinMaterial)
            }
        }
        .overlay(Capsule().stroke(Color.white.opacity(selected ? 0 : 0.12), lineWidth: 1))
    }
}

struct MangaCoverImage: View {
    var url: URL?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.white.opacity(0.05)
                if let url {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                        switch phase {
                        case .empty:
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFill()
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                        case .failure:
                            placeholder
                        @unknown default:
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    private var placeholder: some View {
        Image(systemName: "book.closed")
            .font(.title3)
            .foregroundStyle(.secondary)
    }
}

struct MangaSheetItem: Identifiable, Hashable {
    var item: MangaItem
    var id: String { item.compositeID }
}

/// Reader contract lives in `ReaderAndCookieViews.swift`:
/// `ProMangaReaderView(comic: MangaItem, chapter: MangaChapter, initialPages: [URL])`.
/// `initialPages` are file URLs when the chapter is downloaded, otherwise proxied http URLs.
struct MangaReaderLaunch: Identifiable {
    let id = UUID()
    var comic: MangaItem
    var chapter: MangaChapter
    var chapters: [MangaChapter] = []
    var currentChapterIndex: Int = 0
    var initialPageIndex: Int = 0
    var initialPages: [URL]
}

enum MangaPageResolver {
    @MainActor
    static func urls(for item: MangaItem, chapter: MangaChapter) async throws -> [URL] {
        if let local = MangaDownloadManager.shared.localPageURLs(
            source: item.source,
            comicID: item.id,
            chapterID: chapter.id
        ), !local.isEmpty {
            return local
        }
        let relative = try await MangaAPIClient.shared.fetchPages(source: item.source, chapterID: chapter.id)
        let urls = relative.compactMap { MangaAPIClient.shared.fullURL(for: $0) }
        guard !urls.isEmpty else { throw MangaAPIError.emptyPages }
        return urls
    }
}

@MainActor
final class MangaSearchRouter: ObservableObject {
    static let shared = MangaSearchRouter()

    @Published var query = ""
    @Published var sourceID = ""
    @Published var useAllSources = true
    @Published private(set) var token = 0

    private init() {}

    func request(query: String, sourceID: String?, useAllSources: Bool) {
        self.query = query
        if let sourceID { self.sourceID = sourceID }
        self.useAllSources = useAllSources
        token += 1
    }
}

// MARK: - Poster

struct MangaPosterTile: View {
    var item: MangaItem
    var progress: Double?
    var width: CGFloat
    var showsSelection: Bool = false
    var selected: Bool = false
    var isBookmarked: Bool = false
    var bookmarkedFolder: String? = nil

    private var coverURL: URL? {
        if let local = MangaDownloadManager.shared.downloads.first(where: {
            $0.source == item.source && $0.comicID == item.id
        }), let cover = MangaDownloadManager.shared.localCoverURL(for: local) {
            return cover
        }
        return MangaAPIClient.shared.fullURL(for: item.cover)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay {
                    ZStack(alignment: .bottom) {
                        MangaCoverImage(url: coverURL)
                        if let progress, progress > 0 {
                            progressBar(progress)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 10)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .overlay(alignment: .topTrailing) {
                    Text(MangaCatalog.shortBadge(for: item.source))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(MangaCatalog.accent(for: item.source))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                        .padding(8)
                }
                .overlay(alignment: .topLeading) {
                    if showsSelection {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(selected ? Color.obsidian : Color.white)
                            .padding(6)
                            .background(selected ? Color.white : Color.black.opacity(0.35), in: Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.7), lineWidth: 1))
                            .padding(8)
                    } else if isBookmarked {
                        HStack(spacing: 4) {
                            Image(systemName: "bookmark.fill")
                                .font(.caption2.weight(.bold))
                            Text(bookmarkedFolder ?? "已收藏")
                                .font(.caption2.weight(.bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.90, green: 0.26, blue: 0.44).opacity(0.92), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
                        .padding(8)
                    }
                }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.white, lineWidth: 2)
                    } else if isBookmarked {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color(red: 0.90, green: 0.26, blue: 0.44).opacity(0.75), lineWidth: 1.5)
                    }
                }
                .shadow(color: .black.opacity(0.35), radius: 12, y: 8)

            Text(item.displayTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text((item.subtitle?.isEmpty == false) ? item.subtitle! : (item.updatedAt ?? " "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: width > 0 ? .infinity : nil, alignment: .topLeading)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.displayTitle)
        .accessibilityAddTraits(.isButton)
    }

    private func progressBar(_ fraction: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.45))
                Capsule().fill(Color.white)
                    .frame(width: max(4, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 3)
    }
}

struct MangaPosterGrid: View {
    var items: [MangaItem]
    var width: CGFloat
    var columnCount: Int? = nil
    var progress: (MangaItem) -> Double?
    var onSelect: (MangaItem) -> Void
    var onNearEnd: ((MangaItem) -> Void)?
    var folders: [String] = []
    var onMove: ((MangaItem, String) -> Void)?
    var onContinue: ((MangaItem) -> Void)?
    var onRemove: ((MangaItem) -> Void)?
    var selecting: Bool = false
    var selectedIDs: Set<String> = []
    var onToggleSelect: ((MangaItem) -> Void)?
    var showsBookmarkBadge: Bool = true
    @ObservedObject private var library = MangaLibraryStore.shared

    private var columns: [GridItem] {
        if let columnCount {
            return MangaGrid.columns(count: columnCount)
        }
        return MangaGrid.columns(for: width)
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 22) {
            ForEach(items, id: \.compositeID) { item in
                Button {
                    if selecting {
                        onToggleSelect?(item)
                    } else {
                        onSelect(item)
                    }
                } label: {
                    MangaPosterTile(
                        item: item,
                        progress: progress(item),
                        width: width,
                        showsSelection: selecting,
                        selected: selectedIDs.contains(item.compositeID),
                        isBookmarked: showsBookmarkBadge && library.isBookmarked(item),
                        bookmarkedFolder: showsBookmarkBadge ? library.bookmarkedFolder(for: item) : nil
                    )
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if onMove != nil || onContinue != nil || onRemove != nil {
                        if let onMove {
                            Menu {
                                ForEach(folders, id: \.self) { folder in
                                    Button(folder) { onMove(item, folder) }
                                }
                            } label: {
                                Label("移到分類", systemImage: "folder")
                            }
                            .accessibilityLabel("Move to Folder")
                        }
                        if let onContinue {
                            Button {
                                onContinue(item)
                            } label: {
                                Label("繼續閱讀", systemImage: "book")
                            }
                            .accessibilityLabel("Continue Reading")
                        }
                        if let onRemove {
                            Button(role: .destructive) {
                                onRemove(item)
                            } label: {
                                Label("移除收藏", systemImage: "trash")
                            }
                            .accessibilityLabel("Remove Bookmark")
                        }
                    }
                }
                .onAppear {
                    onNearEnd?(item)
                }
            }
        }
    }
}

// MARK: - Zone 1 · Bookshelf

private enum BookshelfHall: String, CaseIterable, Identifiable {
    case all = "all"
    case featured = "featured"
    case serial = "serial"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部館"
        case .featured: return "精選收藏"
        case .serial: return "追緊連載"
        }
    }

    var icon: String {
        switch self {
        case .all: return "books.vertical"
        case .featured: return "star.fill"
        case .serial: return "book.pages"
        }
    }

    func matches(folder: String) -> Bool {
        switch self {
        case .all: return true
        case .featured: return folder.contains("重點") || folder.contains("收藏") || folder.contains("經典")
        case .serial: return !folder.contains("重點") && !folder.contains("經典")
        }
    }

    func matches(bookmark: BookmarkedManga) -> Bool {
        matches(folder: bookmark.categoryFolder)
    }
}

private enum BookshelfReadFilter: String, CaseIterable, Identifiable {
    case all = "all"
    case reading = "reading"
    case unread = "unread"
    case finished = "finished"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部狀態"
        case .reading: return "續讀中"
        case .unread: return "未開荒"
        case .finished: return "已完結"
        }
    }

    func matches(_ b: BookmarkedManga) -> Bool {
        switch self {
        case .all:
            return true
        case .reading:
            return b.lastReadAt != nil || (b.lastChapterTitle != nil && !(b.lastChapterTitle ?? "").isEmpty) || b.lastPageIndex > 0
        case .unread:
            return b.lastReadAt == nil && (b.lastChapterTitle == nil || (b.lastChapterTitle ?? "").isEmpty) && b.lastPageIndex == 0
        case .finished:
            return (b.item.status ?? "").contains("已完結") || (b.item.tags ?? []).contains("已完結")
        }
    }
}

struct MangaBookshelfView: View {
    @ObservedObject private var library = MangaLibraryStore.shared
    @ObservedObject private var api = MangaAPIClient.shared
    @AppStorage("kinfx.manga.librarySort") private var sortRaw = MangaLibrarySort.latestUpdate.rawValue
    @AppStorage("kinfx.manga.shelfColumns") private var shelfColumns: Int = 4

    @State private var hall: BookshelfHall = .all
    @State private var readFilter: BookshelfReadFilter = .all
    @State private var selectedFolder: String?
    @State private var filter = ""
    @State private var gridWidth: CGFloat = 800
    @State private var selected: MangaSheetItem?
    @State private var launch: MangaReaderLaunch?
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: String?
    @State private var renameDraft = ""
    @State private var errorMessage: String?
    @State private var isOpening = false
    @State private var showingCoverSize = false
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var isRefreshingUpdates = false
    @State private var refreshBanner: String?
    @State private var pinchAnchor = MangaPinchAnchor()

    private var sort: MangaLibrarySort {
        MangaLibrarySort(rawValue: sortRaw) ?? .recentRead
    }

    private var columnCount: Int { min(6, max(2, shelfColumns)) }

    private var shelfGridSymbol: String {
        columnCount <= 3 ? "square.grid.2x2" : "square.grid.3x3"
    }

    private var hallFolders: [String] {
        library.folders.filter { hall.matches(folder: $0) }
    }

    private var visible: [BookmarkedManga] {
        library
            .bookmarks(in: selectedFolder, matching: filter, sort: sort)
            .filter { hall.matches(bookmark: $0) && readFilter.matches($0) }
    }

    private var selectedItems: [MangaItem] {
        library.bookmarks
            .filter { selectedIDs.contains($0.item.compositeID) }
            .map(\.item)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    hallAndStatusBar
                    if let refreshBanner {
                        HStack(spacing: 8) {
                            if isRefreshingUpdates {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                            Text(refreshBanner)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .mangaGlass(radius: 14)
                    }
                    statusRow
                    folderPills
                    filterField
                    if visible.isEmpty {
                        emptyState
                    } else {
                        MangaPosterGrid(
                            items: visible.map(\.item),
                            width: gridWidth,
                            columnCount: columnCount,
                            progress: { item in
                                let fraction = library.bookmark(for: item)?.progressFraction ?? 0
                                return fraction > 0 ? fraction : nil
                            },
                            onSelect: { selected = MangaSheetItem(item: $0) },
                            folders: library.folders,
                            onMove: { item, folder in library.move(item, to: folder) },
                            onContinue: { item in
                                guard let record = library.bookmark(for: item) else { return }
                                Task { await continueReading(record) }
                            },
                            onRemove: { item in library.removeBookmark(item) },
                            selecting: isSelecting,
                            selectedIDs: selectedIDs,
                            onToggleSelect: toggleSelection,
                            showsBookmarkBadge: false
                        )
                        .animation(MangaMotion.spring, value: columnCount)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .simultaneousGesture(shelfMagnify)
            }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: MangaWidthKey.self, value: geo.size.width)
                }
            }
            .onPreferenceChange(MangaWidthKey.self) { gridWidth = $0 }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelecting {
                    batchBar
                }
            }
            .mangaScreen()
            .navigationTitle("書架")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        if let randomBook = visible.randomElement() {
                            selected = MangaSheetItem(item: randomBook.item)
                        }
                    } label: {
                        Label("隨機抽書", systemImage: "dice")
                    }
                    .disabled(visible.isEmpty)
                    .accessibilityLabel("隨機抽書")

                    Button {
                        isSelecting.toggle()
                        if !isSelecting { selectedIDs.removeAll() }
                    } label: {
                        Label("批量管理", systemImage: isSelecting ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .accessibilityLabel("批量管理")

                    Button {
                        showingCoverSize = true
                    } label: {
                        Label("封面大細：2–6 欄", systemImage: shelfGridSymbol)
                    }
                    .accessibilityLabel("封面大細：2–6 欄")
                    .popover(isPresented: $showingCoverSize, arrowEdge: .top) {
                        MangaCoverSizeControl(columns: shelfColumnsBinding)
                            .presentationCompactAdaptation(.popover)
                    }

                    Button {
                        Task { await library.autoOrganizeViaServer() }
                    } label: {
                        Label("AI 自動分類", systemImage: "sparkles")
                    }
                    .accessibilityLabel("AI 自動分類")

                    Button {
                        Task { await triggerLiveRefresh() }
                    } label: {
                        Label("刷新最新章節", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(isRefreshingUpdates)
                    .accessibilityLabel("刷新最新章節")

                    Menu {
                        Picker("排序", selection: Binding(
                            get: { sort },
                            set: { sortRaw = $0.rawValue }
                        )) {
                            ForEach(MangaLibrarySort.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                    } label: {
                        Label(sort.label, systemImage: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("排序")
                }
            }
            .task {
                shelfColumns = columnCount
                await library.syncWithServer()
            }
            .refreshable {
                await triggerLiveRefresh()
            }
            .sheet(item: $selected) { selection in
                MangaDetailSheet(item: selection.item)
            }
            .fullScreenCover(item: $launch) { launch in
                ProMangaReaderView(
                    comic: launch.comic,
                    chapters: launch.chapters.isEmpty ? [launch.chapter] : launch.chapters,
                    currentChapterIndex: launch.currentChapterIndex,
                    initialPageIndex: launch.initialPageIndex,
                    seededPages: launch.initialPages
                )
            }
            .alert("新增分類", isPresented: $showingNewFolder) {
                TextField("分類名稱", text: $newFolderName)
                Button("取消", role: .cancel) { newFolderName = "" }
                Button("新增") {
                    if library.addFolder(newFolderName) {
                        selectedFolder = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        errorMessage = library.lastError
                    }
                    newFolderName = ""
                }
            } message: {
                Text("收藏會按分類出現喺書架頂部。")
            }
            .alert("重新命名分類", isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("分類名稱", text: $renameDraft)
                Button("取消", role: .cancel) { renameTarget = nil }
                Button("重新命名") {
                    commitRename()
                }
            } message: {
                Text("分類入面嘅書會一齊改名。")
            }
            .alert("書架", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .sensoryFeedback(.selection, trigger: sortRaw)
            .sensoryFeedback(.selection, trigger: selectedFolder)
            .sensoryFeedback(.selection, trigger: columnCount)
            .overlay {
                if isOpening {
                    ProgressView("開啟中")
                        .padding(22)
                        .mangaGlass(radius: 18)
                }
            }
        }
    }

    private var shelfColumnsBinding: Binding<Int> {
        Binding(
            get: { columnCount },
            set: { shelfColumns = min(6, max(2, $0)) }
        )
    }

    private var shelfMagnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchAnchor.origin == nil {
                    pinchAnchor.origin = columnCount
                }
                let origin = pinchAnchor.origin ?? columnCount
                let steps = Int(((value.magnification - 1) / 0.22).rounded(.towardZero))
                let next = min(6, max(2, origin - steps))
                if shelfColumns != next {
                    shelfColumns = next
                }
            }
            .onEnded { _ in
                pinchAnchor.origin = nil
                shelfColumns = columnCount
            }
    }

    private var hallAndStatusBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ForEach(BookshelfHall.allCases) { item in
                    let count = library.bookmarks.filter { item.matches(bookmark: $0) }.count
                    Button {
                        withAnimation(MangaMotion.spring) {
                            hall = item
                            if let sf = selectedFolder, !item.matches(folder: sf) {
                                selectedFolder = nil
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: item.icon)
                                .font(.caption.weight(.bold))
                            Text("\(item.label) \(count)")
                                .font(.subheadline.weight(.bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(hall == item ? Color.obsidian : Color.white)
                        .background {
                            if hall == item {
                                Capsule().fill(Color.white)
                            } else {
                                Capsule().fill(.ultraThinMaterial)
                            }
                        }
                        .overlay(Capsule().stroke(Color.white.opacity(hall == item ? 0 : 0.14), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MangaLibrarySort.allCases) { mode in
                        Button {
                            withAnimation(MangaMotion.spring) { sortRaw = mode.rawValue }
                        } label: {
                            MangaPill(mode.label, selected: sort == mode, systemImage: mode == .latestUpdate ? "clock.badge.checkmark" : "arrow.up.arrow.down")
                        }
                        .buttonStyle(.plain)
                    }
                    Divider().frame(height: 20).overlay(Color.white.opacity(0.2))
                    ForEach(BookshelfReadFilter.allCases) { rf in
                        let count = library.bookmarks.filter { hall.matches(bookmark: $0) && rf.matches($0) }.count
                        Button {
                            withAnimation(MangaMotion.spring) { readFilter = rf }
                        } label: {
                            MangaPill("\(rf.label) \(count)", selected: readFilter == rf)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            Text("\(visible.count) 本")
                .font(.subheadline.weight(.semibold))
            Text(sort.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
            Text("\(columnCount) 欄")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
            Spacer()
            Text(api.statusBadge)
                .font(.caption)
                .foregroundStyle(api.isOnline ? Color.white.opacity(0.72) : Color.orange)
        }
    }

    private var folderPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                let hallTotal = library.bookmarks.filter { hall.matches(bookmark: $0) && readFilter.matches($0) }.count
                Button {
                    selectedFolder = nil
                } label: {
                    MangaPill("全部 \(hallTotal)", selected: selectedFolder == nil)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全部 \(hallTotal)")
                ForEach(hallFolders, id: \.self) { folder in
                    let count = folderCount(folder)
                    Button {
                        selectedFolder = folder
                    } label: {
                        MangaPill("\(folder) \(count)", selected: selectedFolder == folder)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(folder) \(count)")
                    .contextMenu {
                        Button {
                            renameDraft = folder
                            renameTarget = folder
                        } label: {
                            Label("重新命名分類", systemImage: "pencil")
                        }
                        Button {
                            library.moveFolder(from: folder, direction: -1)
                        } label: {
                            Label("左移", systemImage: "arrow.left")
                        }
                        .disabled(library.folders.first == folder)
                        Button {
                            library.moveFolder(from: folder, direction: 1)
                        } label: {
                            Label("右移", systemImage: "arrow.right")
                        }
                        .disabled(library.folders.last == folder)
                        Button("刪除分類", systemImage: "trash", role: .destructive) {
                            library.removeFolder(folder)
                            if selectedFolder == folder { selectedFolder = nil }
                            selectedIDs.removeAll()
                        }
                    }
                }
                Button {
                    showingNewFolder = true
                } label: {
                    MangaPill("＋ 新增分類", selected: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("＋ 新增分類")
            }
            .padding(.vertical, 2)
        }
    }

    private var filterField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜尋書架", text: $filter)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !filter.isEmpty {
                Button {
                    filter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .mangaGlass(radius: 18)
    }

    private var batchBar: some View {
        HStack(spacing: 12) {
            Text("已選 \(selectedIDs.count)")
                .font(.subheadline.weight(.semibold))
            Spacer()
            Menu {
                ForEach(library.folders, id: \.self) { folder in
                    Button(folder) {
                        library.batchMove(items: selectedItems, to: folder)
                        selectedIDs.removeAll()
                        isSelecting = false
                    }
                }
            } label: {
                Label("移到分類", systemImage: "folder")
            }
            .disabled(selectedIDs.isEmpty)
            Button(role: .destructive) {
                library.batchRemove(items: selectedItems)
                selectedIDs.removeAll()
                isSelecting = false
            } label: {
                Label("移除收藏", systemImage: "trash")
            }
            .disabled(selectedIDs.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .mangaGlass(radius: 18)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "books.vertical")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(library.bookmarks.isEmpty ? "書架仲係空嘅" : "呢個分類冇符合嘅書")
                .font(.headline)
            Text("去探索收藏，或者換個分類。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .mangaGlass(radius: 22)
    }

    private func folderCount(_ name: String) -> Int {
        library.bookmarks.filter { $0.categoryFolder == name }.count
    }

    private func triggerLiveRefresh() async {
        guard !isRefreshingUpdates else { return }
        isRefreshingUpdates = true
        withAnimation(MangaMotion.spring) {
            refreshBanner = "正在向各大漫畫站查詢最新章節與更新日期…"
        }
        let n = await library.refreshLiveUpdates(folder: selectedFolder, hall: hall.rawValue, limit: 60)
        isRefreshingUpdates = false
        withAnimation(MangaMotion.spring) {
            refreshBanner = n > 0 ? "已刷新 \(n) 本漫畫嘅網站最新章節與更新日期" : "已同步最新書架狀態"
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            withAnimation(MangaMotion.spring) {
                if !isRefreshingUpdates { refreshBanner = nil }
            }
        }
    }

    private func toggleSelection(_ item: MangaItem) {
        if selectedIDs.contains(item.compositeID) {
            selectedIDs.remove(item.compositeID)
        } else {
            selectedIDs.insert(item.compositeID)
        }
    }

    private func commitRename() {
        guard let from = renameTarget else { return }
        let index = library.folders.firstIndex(of: from)
        if library.renameFolder(from: from, to: renameDraft) {
            if selectedFolder == from, let index, library.folders.indices.contains(index) {
                selectedFolder = library.folders[index]
            }
        } else {
            errorMessage = library.lastError
        }
        renameTarget = nil
    }

    private func continueReading(_ bookmark: BookmarkedManga) async {
        guard !isOpening else { return }
        isOpening = true
        defer { isOpening = false }
        do {
            let fetchedDetail = try? await api.fetchDetail(source: bookmark.item.source, id: bookmark.item.id)
            let allChapters = fetchedDetail?.chapters ?? []
            let chapter: MangaChapter
            var chIdx = 0
            if let id = bookmark.lastChapterID {
                if let idx = allChapters.firstIndex(where: { $0.id == id }) {
                    chapter = allChapters[idx]
                    chIdx = idx
                } else {
                    chapter = MangaChapter(id: id, title: bookmark.lastChapterTitle ?? "續讀")
                }
            } else {
                guard let first = allChapters.first else { throw MangaAPIError.emptyPages }
                chapter = first
                chIdx = 0
            }
            let pages = try await MangaPageResolver.urls(for: bookmark.item, chapter: chapter)
            launch = MangaReaderLaunch(
                comic: bookmark.item,
                chapter: chapter,
                chapters: allChapters.isEmpty ? [chapter] : allChapters,
                currentChapterIndex: chIdx,
                initialPageIndex: bookmark.lastPageIndex,
                initialPages: pages
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private final class MangaPinchAnchor {
    var origin: Int?
}

private struct MangaCoverSizeControl: View {
    @Binding var columns: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("封面大細：2–6 欄", systemImage: columns <= 3 ? "square.grid.2x2" : "square.grid.3x3")
                .font(.headline)
            HStack(spacing: 10) {
                Image(systemName: "square.grid.2x2")
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { Double(min(6, max(2, columns))) },
                        set: { columns = min(6, max(2, Int($0.rounded()))) }
                    ),
                    in: 2...6,
                    step: 1
                )
                Image(systemName: "square.grid.3x3")
                    .foregroundStyle(.secondary)
            }
            Stepper(value: Binding(
                get: { min(6, max(2, columns)) },
                set: { columns = min(6, max(2, $0)) }
            ), in: 2...6) {
                Text("\(min(6, max(2, columns))) 欄")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(18)
        .frame(width: 300)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Zone 2 · Explore

struct MangaExploreView: View {
    @ObservedObject private var api = MangaAPIClient.shared
    @ObservedObject private var library = MangaLibraryStore.shared

    @State private var sourceID = ""
    @State private var categoryID = "latest"
    @State private var items: [MangaItem] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var generation = 0
    @State private var gridWidth: CGFloat = 800
    @State private var selected: MangaSheetItem?
    @State private var errorMessage: String?

    private var categories: [MangaCategoryMeta] {
        MangaCatalog.categories(for: sourceID, loaded: api.sources)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sourcePills
                    categoryPills
                    if let banner = cookieBanner {
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .mangaGlass(radius: 18)
                    }
                    if isLoading, items.isEmpty {
                        ProgressView("載入圖源")
                            .tint(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else if items.isEmpty {
                        emptyState
                    } else {
                        MangaPosterGrid(
                            items: items,
                            width: gridWidth,
                            progress: { item in
                                let fraction = library.bookmark(for: item)?.progressFraction ?? 0
                                return fraction > 0 ? fraction : nil
                            },
                            onSelect: { selected = MangaSheetItem(item: $0) },
                            onNearEnd: { item in
                                guard item.compositeID == items.last?.compositeID else { return }
                                Task { await loadMore() }
                            }
                        )
                        if isLoadingMore {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: MangaWidthKey.self, value: geo.size.width)
                }
            }
            .onPreferenceChange(MangaWidthKey.self) { gridWidth = $0 }
            .refreshable { await reload() }
            .mangaScreen()
            .navigationTitle("探索")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await api.discover(force: true)
                            await reload()
                        }
                    } label: {
                        Label(api.statusBadge, systemImage: api.isOnline ? "antenna.radiowaves.left.and.right" : "wifi.slash")
                    }
                    .font(.caption)
                }
            }
            .sheet(item: $selected) { selection in
                MangaDetailSheet(item: selection.item)
            }
            .task {
                await api.discover()
                if api.sources.isEmpty {
                    _ = try? await api.fetchSources()
                }
                alignCategory()
                if items.isEmpty {
                    await reload()
                }
            }
            .onChange(of: sourceID) { _, _ in
                alignCategory()
                Task { await reload() }
            }
            .onChange(of: categoryID) { _, _ in
                Task { await reload() }
            }
            .sensoryFeedback(.selection, trigger: sourceID)
            .sensoryFeedback(.selection, trigger: categoryID)
        }
    }

    private var sourcePills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MangaCatalog.sourceIDs, id: \.self) { id in
                    Button {
                        sourceID = id
                    } label: {
                        MangaPill(MangaCatalog.pillTitle(for: id), selected: sourceID == id)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var categoryPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories) { category in
                    Button {
                        categoryID = category.id
                    } label: {
                        MangaPill(category.title, selected: categoryID == category.id)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var cookieBanner: String? {
        guard let meta = api.sources.first(where: { $0.id == sourceID }), meta.adult, !meta.hasCookies else {
            return nil
        }
        return "\(meta.name) 未同步 Cookie。如果列表空白，請先喺設定登入圖源。"
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: api.sources.isEmpty ? "tray.and.arrow.down" : "square.grid.2x2")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(api.sources.isEmpty ? "尚未匯入任何自訂圖源" : (errorMessage ?? "呢個分類暫時冇書"))
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(api.sources.isEmpty
                 ? "本開源版本不預載任何網站來源。請前往「圖源與備份」匯入 JSON 圖源配置，或透過 MCP 工具動態添加。"
                 : "可嘗試切換分類或按下方按鈕重新整理。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("重新整理") {
                Task {
                    _ = try? await api.fetchSources()
                    alignCategory()
                    await reload()
                }
            }
            .buttonStyle(.bordered)
            .tint(.white)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .mangaGlass(radius: 22)
    }

    private func alignCategory() {
        if sourceID.isEmpty || !api.sources.contains(where: { $0.id == sourceID }) {
            sourceID = api.sources.first?.id ?? ""
        }
        let cats = categories
        if !cats.contains(where: { $0.id == categoryID }) {
            categoryID = cats.first?.id ?? "latest"
        }
    }

    private func reload() async {
        generation += 1
        let token = generation
        isLoading = true
        errorMessage = nil
        defer { if token == generation { isLoading = false } }
        do {
            let fetched = try await api.fetchList(source: sourceID, category: categoryID, page: 1, query: "")
            guard token == generation else { return }
            items = dedupe(fetched)
            page = 1
            hasMore = !fetched.isEmpty
        } catch is CancellationError {
            return
        } catch {
            guard token == generation else { return }
            errorMessage = error.localizedDescription
            items = []
            hasMore = false
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        let token = generation
        let next = page + 1
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let fetched = try await api.fetchList(source: sourceID, category: categoryID, page: next, query: "")
            guard token == generation else { return }
            if fetched.isEmpty {
                hasMore = false
                return
            }
            let before = items.count
            items = dedupe(items + fetched)
            page = next
            if items.count == before { hasMore = false }
        } catch is CancellationError {
            return
        } catch {
            guard token == generation else { return }
            hasMore = false
        }
    }

    private func dedupe(_ incoming: [MangaItem]) -> [MangaItem] {
        var seen = Set<String>()
        return incoming.filter { seen.insert($0.compositeID).inserted }
    }
}

// MARK: - Zone 3 · Global search

private enum MangaResultSort: String, CaseIterable, Identifiable {
    case relevance
    case title
    case source

    var id: String { rawValue }

    var label: String {
        switch self {
        case .relevance: return "預設相關"
        case .title: return "標題 A-Z"
        case .source: return "圖源分組"
        }
    }
}

private struct MangaSourceCount: Identifiable {
    var id: String
    var count: Int
}

struct MangaGlobalSearchView: View {
    @ObservedObject private var api = MangaAPIClient.shared
    @ObservedObject private var router = MangaSearchRouter.shared
    @ObservedObject private var library = MangaLibraryStore.shared
    @ObservedObject private var history = MangaSearchHistoryStore.shared

    @State private var query: String
    @State private var sourceID: String
    @State private var useAllSources: Bool
    @State private var items: [MangaItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var isSearching = false
    @State private var gridWidth: CGFloat = 800
    @State private var selected: MangaSheetItem?
    @State private var errorMessage: String?
    @State private var didApplyInitial = false
    @State private var consumedRouterToken = -1
    @State private var sourceFilter: String?
    @State private var sortMode: MangaResultSort = .relevance
    @State private var chineseOnly = false

    private let autoRun: Bool
    private let embedded: Bool

    init(initialQuery: String = "", pinnedSourceID: String? = nil, embedded: Bool = false) {
        let startAll = pinnedSourceID == nil
        _query = State(initialValue: initialQuery)
        _sourceID = State(initialValue: pinnedSourceID ?? MangaSearchRouter.shared.sourceID)
        _useAllSources = State(initialValue: startAll)
        self.autoRun = !initialQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.embedded = embedded
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var chineseBase: [MangaItem] {
        chineseOnly ? items.filter(passesChinese) : items
    }

    private var sourceCounts: [MangaSourceCount] {
        MangaCatalog.sourceIDs.compactMap { id in
            let count = chineseBase.filter { $0.source == id }.count
            return count > 0 ? MangaSourceCount(id: id, count: count) : nil
        }
    }

    private var filteredItems: [MangaItem] {
        var list = chineseBase
        if let sourceFilter {
            list = list.filter { $0.source == sourceFilter }
        }
        switch sortMode {
        case .relevance:
            return list
        case .title:
            return list.sorted { lhs, rhs in
                let order = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.compositeID < rhs.compositeID
            }
        case .source:
            return list.enumerated().sorted { lhs, rhs in
                let left = MangaCatalog.sourceIDs.firstIndex(of: lhs.element.source) ?? 99
                let right = MangaCatalog.sourceIDs.firstIndex(of: rhs.element.source) ?? 99
                if left != right { return left < right }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }
    }

    var body: some View {
        Group {
            if embedded {
                searchStack
            } else {
                NavigationStack { searchStack }
            }
        }
    }

    private var searchStack: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                searchField
                if trimmedQuery.isEmpty {
                    recentSearchBlock
                }
                allSourcesButton
                sourcePills
                tagChips
                if let lookup = MangaQueryInterpreter.lookup(query) {
                    Text("直接開啟 \(MangaCatalog.name(for: lookup.source)) · \(lookup.id)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !items.isEmpty {
                    resultControls
                }
                resultsHeader
                if isSearching, items.isEmpty {
                    ProgressView(useAllSources ? "跨圖源同步搜尋中" : "搜尋中")
                        .tint(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                } else if !items.isEmpty, filteredItems.isEmpty {
                    filterEmptyState
                } else if items.isEmpty, errorMessage != nil || didApplyInitial {
                    emptyState
                } else if items.isEmpty {
                    Text("輸入書名、作者、標籤或 <source>:<id> 搜尋已匯入嘅圖源")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)
                } else {
                    MangaPosterGrid(
                        items: filteredItems,
                        width: gridWidth,
                        progress: { item in
                            let fraction = library.bookmark(for: item)?.progressFraction ?? 0
                            return fraction > 0 ? fraction : nil
                        },
                        onSelect: { selected = MangaSheetItem(item: $0) },
                        onNearEnd: { item in
                            guard !useAllSources, item.compositeID == filteredItems.last?.compositeID else { return }
                            Task { await loadMore() }
                        }
                    )
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background {
            GeometryReader { geo in
                Color.clear.preference(key: MangaWidthKey.self, value: geo.size.width)
            }
        }
        .onPreferenceChange(MangaWidthKey.self) { gridWidth = $0 }
        .scrollDismissesKeyboard(.immediately)
        .mangaScreen()
        .navigationTitle(embedded ? query : "搜尋")
        .navigationBarTitleDisplayMode(embedded ? .inline : .large)
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .sheet(item: $selected) { selection in
            MangaDetailSheet(item: selection.item)
        }
        .task {
            consumeRouterIfNeeded()
            guard autoRun, !didApplyInitial else { return }
            didApplyInitial = true
            await runSearch()
        }
        .onAppear {
            consumeRouterIfNeeded()
        }
        .onChange(of: router.token) { _, _ in
            consumeRouterIfNeeded()
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("書名、作者、標籤或 <source>:<id>", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await runSearch() } }
            if !query.isEmpty {
                Button {
                    query = ""
                    items = []
                    errorMessage = nil
                    sourceFilter = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Button("搜尋") {
                Task { await runSearch() }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .mangaGlass(radius: 18)
    }

    private var recentSearchBlock: some View {
        Group {
            if !history.recentSearches.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("最近搜尋", systemImage: "clock.arrow.circlepath")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button("清除") {
                            history.clearRecentSearches()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除最近搜尋")
                    }
                    ForEach(history.recentSearches, id: \.self) { term in
                        HStack(spacing: 8) {
                            Button {
                                query = term
                                Task { await runSearch() }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "clock")
                                        .foregroundStyle(.secondary)
                                    Text(term)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("再搜尋 \(term)")
                            Button {
                                history.removeRecentSearch(term)
                            } label: {
                                Image(systemName: "xmark")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移除 \(term)")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .mangaGlass(radius: 14)
                    }
                }
            }
        }
    }

    private var resultControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("篩選結果")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Picker("排序", selection: $sortMode) {
                        ForEach(MangaResultSort.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                } label: {
                    Label(sortMode.label, systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.semibold))
                }
                .accessibilityLabel("排序結果")
                Button {
                    chineseOnly.toggle()
                } label: {
                    MangaPill("只顯示中文/漢化", selected: chineseOnly, systemImage: "textformat")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("只顯示中文/漢化")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        sourceFilter = nil
                    } label: {
                        MangaPill("全部", selected: sourceFilter == nil)
                    }
                    .buttonStyle(.plain)
                    ForEach(sourceCounts) { row in
                        Button {
                            sourceFilter = row.id
                        } label: {
                            MangaPill("\(MangaCatalog.name(for: row.id)) (\(row.count))", selected: sourceFilter == row.id)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var allSourcesButton: some View {
        Button {
            useAllSources = true
            Task { await runSearch() }
        } label: {
            Text("跨圖源同步搜尋 (All Sources Parallel Search)")
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .foregroundStyle(useAllSources ? Color.obsidian : Color.white)
                .background {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(useAllSources ? Color.white : Color.white.opacity(0.06))
                }
                .background {
                    if !useAllSources {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.ultraThinMaterial)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("跨圖源同步搜尋 (All Sources Parallel Search)")
    }

    private var sourcePills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MangaCatalog.sourceIDs, id: \.self) { id in
                    Button {
                        sourceID = id
                        useAllSources = false
                        router.sourceID = id
                        Task { await runSearch() }
                    } label: {
                        MangaPill(MangaCatalog.pillTitle(for: id), selected: !useAllSources && sourceID == id)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var tagChips: some View {
        MangaFlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(MangaCatalog.popularTags, id: \.self) { tag in
                Button {
                    query = tag
                    Task { await runSearch() }
                } label: {
                    Text(tag)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(query == tag ? Color.obsidian : Color.white)
                        .background {
                            Capsule().fill(query == tag ? Color.white : Color.white.opacity(0.06))
                        }
                        .background {
                            if query != tag {
                                Capsule().fill(.ultraThinMaterial)
                            }
                        }
                        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var resultsHeader: some View {
        HStack {
            if !items.isEmpty {
                Text(useAllSources ? "搵到 \(items.count) 本 · 五大源" : "搵到 \(items.count) 本 · \(MangaCatalog.name(for: sourceID))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isSearching, !items.isEmpty {
                ProgressView().controlSize(.small).tint(.white)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.title)
                .foregroundStyle(.secondary)
            Text(errorMessage ?? "冇結果")
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .mangaGlass(radius: 22)
    }

    private var filterEmptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.title)
                .foregroundStyle(.secondary)
            Text("冇符合篩選嘅結果")
                .font(.headline)
            Button("清除篩選") {
                sourceFilter = nil
                chineseOnly = false
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .mangaGlass(radius: 22)
    }

    private func consumeRouterIfNeeded() {
        guard !embedded else { return }
        guard router.token != consumedRouterToken else { return }
        consumedRouterToken = router.token
        let incoming = router.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !incoming.isEmpty else { return }
        query = router.query
        sourceID = router.sourceID
        useAllSources = router.useAllSources
        sourceFilter = nil
        Task { await runSearch() }
    }

    private func passesChinese(_ item: MangaItem) -> Bool {
        item.looksChinese
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            items = []
            errorMessage = nil
            return
        }
        history.addRecentSearch(trimmed)
        router.query = trimmed
        router.sourceID = sourceID
        router.useAllSources = useAllSources
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }

        if let lookup = MangaQueryInterpreter.lookup(trimmed) {
            if let detail = try? await api.fetchDetail(source: lookup.source, id: lookup.id) {
                selected = MangaSheetItem(item: detail.asItem)
            }
        }

        do {
            if useAllSources {
                let merged = try await api.searchAllSources(query: trimmed)
                items = merged
                hasMore = false
                page = 1
            } else {
                let fetched = try await api.fetchList(source: sourceID, category: "latest", page: 1, query: trimmed)
                items = fetched
                page = 1
                hasMore = !fetched.isEmpty
            }
            if items.isEmpty, errorMessage == nil {
                errorMessage = "冇結果"
            }
        } catch {
            items = []
            hasMore = false
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard hasMore, !useAllSources, !isSearching else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }
        let next = page + 1
        do {
            let fetched = try await api.fetchList(source: sourceID, category: "latest", page: next, query: trimmed)
            if fetched.isEmpty {
                hasMore = false
                return
            }
            var seen = Set(items.map(\.compositeID))
            let fresh = fetched.filter { seen.insert($0.compositeID).inserted }
            if fresh.isEmpty {
                hasMore = false
                return
            }
            items.append(contentsOf: fresh)
            page = next
        } catch {
            hasMore = false
        }
    }
}

// MARK: - Detail sheet

struct MangaDetailSheet: View {
    let item: MangaItem

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var library = MangaLibraryStore.shared
    @ObservedObject private var api = MangaAPIClient.shared
    @ObservedObject private var downloads = MangaDownloadManager.shared
    @ObservedObject private var router = MangaSearchRouter.shared
    @AppStorage("kinfx.manga.chapterSortAscending") private var chapterSortAscending = true

    @State private var detail: MangaDetail?
    @State private var focused: MangaItem?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var launch: MangaReaderLaunch?
    @State private var openingChapterID: String?
    @State private var chapterQuery = ""
    @State private var showCrossSource = false
    @State private var crossResults: [MangaItem] = []
    @State private var isLoadingCross = false
    @State private var crossError: String?
    @State private var crossToken = 0

    private var seed: MangaItem { focused ?? item }
    private var displayItem: MangaItem { detail?.asItem ?? seed }
    private var bookmark: BookmarkedManga? { library.bookmark(for: displayItem) }
    private var chapters: [MangaChapter] { detail?.chapters ?? [] }

    private var authorNames: [String] {
        let fromDetail = detail?.authorNames ?? []
        return fromDetail.isEmpty ? seed.authorNames : fromDetail
    }

    private var updatedLabel: String? {
        let raw = (detail?.updatedAt ?? seed.updatedAt)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? nil : "\(raw) 更新"
    }

    private var statusLabel: String? {
        let raw = (detail?.status ?? seed.status)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let count = detail?.chapters.count ?? 0
        if raw.isEmpty {
            return count > 0 ? "共 \(count) 話" : nil
        }
        if count > 1, !raw.contains("話"), !raw.contains("冊"), !raw.contains("章") {
            return "\(raw) · 共 \(count) 話"
        }
        return raw
    }

    private var coreQuery: String {
        let core = detail?.cleanCoreTitle ?? seed.cleanCoreTitle
        if core.count >= 2 { return core }
        return seed.displayTitle
    }

    private var orderedChapters: [MangaChapter] {
        let base = chapters
        let dated = !base.isEmpty && base.allSatisfy { !($0.updatedAt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let sorted: [MangaChapter]
        if dated {
            sorted = base.sorted { lhs, rhs in
                let order = (lhs.updatedAt ?? "").localizedStandardCompare(rhs.updatedAt ?? "")
                return chapterSortAscending ? order == .orderedAscending : order == .orderedDescending
            }
        } else {
            sorted = chapterSortAscending ? base : Array(base.reversed())
        }
        let needle = chapterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return sorted }
        return sorted.filter {
            $0.displayTitle.localizedStandardContains(needle)
                || ($0.updatedAt ?? "").localizedStandardContains(needle)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    hero
                    VStack(alignment: .leading, spacing: 18) {
                        titleBlock
                        if !authorNames.isEmpty {
                            authorBlock
                        }
                        if updatedLabel != nil || statusLabel != nil {
                            updatedBlock
                        }
                        actionRow
                        if showCrossSource {
                            crossSourceBlock
                        }
                        if !(detail?.tags ?? seed.tags ?? []).isEmpty {
                            tagBlock
                        }
                        chapterBlock
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                    .padding(.bottom, 36)
                }
            }
            .background(Color.obsidian.ignoresSafeArea())
            .navigationTitle(displayItem.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("關閉") { dismiss() }
                }
            }
            .task(id: seed.compositeID) {
                await load(seed)
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .presentationSizing(.page)
        .presentationBackground(Color.obsidian)
        .fullScreenCover(item: $launch) { launch in
            ProMangaReaderView(comic: launch.comic, chapter: launch.chapter, initialPages: launch.initialPages)
        }
    }

    private var hero: some View {
        ZStack(alignment: .bottom) {
            MangaCoverImage(url: api.fullURL(for: displayItem.cover))
                .frame(height: 280)
                .frame(maxWidth: .infinity)
                .blur(radius: 36)
                .overlay(Color.obsidian.opacity(0.55))
                .clipped()
            MangaCoverImage(url: api.fullURL(for: displayItem.cover))
                .frame(width: 168, height: 224)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
                .offset(y: 36)
        }
        .padding(.bottom, 36)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(displayItem.displayTitle)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(MangaCatalog.shortBadge(for: displayItem.source))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MangaCatalog.accent(for: displayItem.source))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                Text(MangaCatalog.name(for: displayItem.source))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let subtitle = displayItem.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            } else if let errorMessage, detail == nil {
                Button(errorMessage) { Task { await load(seed) } }
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.top, 12)
    }

    private var authorBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("作者", systemImage: "person.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            MangaFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(authorNames, id: \.self) { name in
                    Button {
                        router.request(query: name, sourceID: nil, useAllSources: true)
                        dismiss()
                    } label: {
                        Text(name)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(.white)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("搜尋作者 \(name)")
                }
            }
        }
    }

    private var updatedBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("更新時間", systemImage: "clock.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let updatedLabel {
                Text(updatedLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
            }
            if let statusLabel {
                Text(statusLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var actionRow: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
            Button {
                Task { await openPrimary() }
            } label: {
                Label(primaryTitle, systemImage: "book")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .foregroundStyle(Color.obsidian)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(openingChapterID != nil)

            Menu {
                ForEach(library.folders, id: \.self) { folder in
                    Button {
                        library.addBookmark(displayItem, folder: folder)
                    } label: {
                        if bookmark?.categoryFolder == folder {
                            Label(folder, systemImage: "checkmark")
                        } else {
                            Text(folder)
                        }
                    }
                }
                if bookmark != nil {
                    Divider()
                    Button("移除收藏", role: .destructive) {
                        library.removeBookmark(displayItem)
                    }
                }
            } label: {
                Label(bookmark == nil ? "收藏" : "已收藏", systemImage: bookmark == nil ? "bookmark" : "bookmark.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .foregroundStyle(.white)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
            }
            }

            Button {
                router.request(query: coreQuery, sourceID: nil, useAllSources: true)
                withAnimation(MangaMotion.spring) {
                    showCrossSource = true
                }
                Task { await loadCrossSource() }
            } label: {
                Label("同名在其他來源搜索", systemImage: "arrow.triangle.branch")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .foregroundStyle(showCrossSource ? Color.obsidian : Color.white)
                    .background(showCrossSource ? Color.white : Color.clear)
                    .background {
                        if !showCrossSource {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(.ultraThinMaterial)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.white.opacity(showCrossSource ? 0 : 0.12), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("同名在其他來源搜索")
            .contextMenu {
                Button {
                    router.request(query: coreQuery, sourceID: nil, useAllSources: true)
                    dismiss()
                } label: {
                    Label("喺搜尋頁打開", systemImage: "magnifyingglass")
                }
            }
        }
    }

    private var primaryTitle: String {
        if let bm = bookmark, let chTitle = bm.lastChapterTitle, !chTitle.isEmpty {
            let p = (bm.lastChapterID.flatMap { bm.savedPage(for: $0) } ?? bm.lastPageIndex) + 1
            return "續讀 \(chTitle) (第 \(p) 頁)"
        }
        if bookmark?.lastChapterID != nil { return "續讀" }
        return "開始閱讀"
    }

    private var tagBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("標籤")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            MangaFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(detail?.tags ?? seed.tags ?? [], id: \.self) { tag in
                    Button {
                        router.request(query: tag, sourceID: displayItem.source, useAllSources: false)
                        dismiss()
                    } label: {
                        Text(tag)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(.white)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var chapterBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("章節")
                    .font(.headline)
                if !chapters.isEmpty {
                    Text("\(chapters.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if !chapters.isEmpty {
                HStack(spacing: 8) {
                    Button {
                        chapterSortAscending = true
                    } label: {
                        MangaPill("由舊至新 ↑", selected: chapterSortAscending)
                    }
                    .buttonStyle(.plain)
                    Button {
                        chapterSortAscending = false
                    } label: {
                        MangaPill("由新至舊 ↓", selected: !chapterSortAscending)
                    }
                    .buttonStyle(.plain)
                }
            }
            if chapters.count > 8 {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .foregroundStyle(.secondary)
                    TextField("篩選章節", text: $chapterQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !chapterQuery.isEmpty {
                        Button {
                            chapterQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .mangaGlass(radius: 16)
            }
            if chapters.isEmpty, !isLoading {
                Text("未有章節")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if !chapterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, orderedChapters.isEmpty {
                Text("冇符合嘅章節")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(orderedChapters) { chapter in
                chapterRow(chapter)
            }
        }
    }

    private var crossSourceBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("其他來源同名結果", systemImage: "arrow.triangle.branch")
                    .font(.headline)
                Spacer()
                Button {
                    router.request(query: coreQuery, sourceID: nil, useAllSources: true)
                    dismiss()
                } label: {
                    Label("喺搜尋頁打開", systemImage: "magnifyingglass")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
            }
            if isLoadingCross {
                ProgressView("搜尋其他來源")
                    .tint(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let crossError {
                Text(crossError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                Button("再試一次") {
                    Task { await loadCrossSource() }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.plain)
            } else if crossResults.isEmpty {
                Text("其他來源未搵到同名")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(crossResults, id: \.compositeID) { match in
                            Button {
                                switchTo(match)
                            } label: {
                                MangaPosterTile(item: match, progress: nil, width: 132)
                                    .frame(width: 132)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("切換到 \(MangaCatalog.name(for: match.source)) \(match.displayTitle)")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(14)
        .mangaGlass(radius: 18)
    }

    private func chapterRow(_ chapter: MangaChapter) -> some View {
        let downloaded = downloads.isDownloaded(source: displayItem.source, comicID: displayItem.id, chapterID: chapter.id)
        let progress = downloads.progress(source: displayItem.source, comicID: displayItem.id, chapterID: chapter.id)
        let savedPageIdx = bookmark?.savedPage(for: chapter.id)
        let isResume = bookmark?.lastChapterID == chapter.id || (savedPageIdx ?? 0) > 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(chapter.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if let updated = chapter.updatedAt?.trimmingCharacters(in: .whitespacesAndNewlines), !updated.isEmpty {
                            Text(updated)
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                        }
                    }
                    if isResume {
                        Text("上次讀到第 \((savedPageIdx ?? 0) + 1) 頁")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(red: 0.93, green: 0.45, blue: 0.52))
                    }
                }
                Spacer(minLength: 8)
                Button {
                    Task { await open(chapter) }
                } label: {
                    Text(isResume ? "續讀 P.\((savedPageIdx ?? 0) + 1)" : "開始閱讀")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .foregroundStyle(Color.obsidian)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(openingChapterID == chapter.id)

                downloadControl(chapter: chapter, downloaded: downloaded, progress: progress)
            }
            if let message = downloads.errorMessage(source: displayItem.source, comicID: displayItem.id, chapterID: chapter.id) {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .mangaGlass(radius: 18)
    }

    @ViewBuilder
    private func downloadControl(chapter: MangaChapter, downloaded: Bool, progress: Double?) -> some View {
        if let progress {
            VStack(spacing: 4) {
                ProgressView(value: progress)
                    .tint(.white)
                    .frame(width: 72)
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("下載中")
        } else if downloaded {
            let record = downloads.chapter(source: displayItem.source, comicID: displayItem.id, chapterID: chapter.id)
            Label(record?.byteLabel ?? "已離線", systemImage: "checkmark.circle.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.green)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.12), in: Capsule())
                .overlay(Capsule().stroke(Color.green.opacity(0.35), lineWidth: 1))
                .contextMenu {
                    Button("刪除離線", role: .destructive) {
                        downloads.delete(source: displayItem.source, comicID: displayItem.id, chapterID: chapter.id)
                    }
                }
        } else {
            Button {
                downloads.download(item: displayItem, chapter: chapter)
            } label: {
                Text("下載離線")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下載離線")
        }
    }

    private func load(_ target: MangaItem) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let fetched = try await api.fetchDetail(source: target.source, id: target.id)
            guard target.compositeID == seed.compositeID else { return }
            detail = fetched
            if library.isBookmarked(fetched.asItem) {
                let folder = library.bookmark(for: fetched.asItem)?.categoryFolder ?? library.folders.first ?? MangaCatalog.defaultFolders[0]
                library.addBookmark(fetched.asItem, folder: folder)
            }
        } catch {
            guard target.compositeID == seed.compositeID else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loadCrossSource() async {
        let query = coreQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            crossResults = []
            crossError = "書名太短，未能對其他來源搜索"
            return
        }
        crossToken += 1
        let token = crossToken
        let currentSource = seed.source
        isLoadingCross = true
        crossError = nil
        defer { if token == crossToken { isLoadingCross = false } }
        do {
            let found = try await api.searchAllSources(query: query)
            guard token == crossToken else { return }
            let others = found.filter { $0.source != currentSource && $0.compositeID != seed.compositeID }
            let matched = others.filter { isSameWork($0, core: query) }
            crossResults = Array((matched.isEmpty ? [] : matched).prefix(12))
        } catch {
            guard token == crossToken else { return }
            crossResults = []
            crossError = error.localizedDescription
        }
    }

    private func isSameWork(_ candidate: MangaItem, core: String) -> Bool {
        let other = candidate.cleanCoreTitle
        guard !other.isEmpty, !core.isEmpty else { return false }
        if other.localizedCaseInsensitiveContains(core) || core.localizedCaseInsensitiveContains(other) {
            return true
        }
        let left = other.replacingOccurrences(of: " ", with: "")
        let right = core.replacingOccurrences(of: " ", with: "")
        guard left.count >= 2, right.count >= 2 else { return false }
        return left.localizedCaseInsensitiveContains(right) || right.localizedCaseInsensitiveContains(left)
    }

    private func switchTo(_ match: MangaItem) {
        chapterQuery = ""
        showCrossSource = false
        crossResults = []
        crossError = nil
        errorMessage = nil
        detail = nil
        focused = match
    }

    private func openPrimary() async {
        if let id = bookmark?.lastChapterID,
           let match = chapters.first(where: { $0.id == id }) {
            await open(match)
            return
        }
        if let id = bookmark?.lastChapterID {
            await open(MangaChapter(id: id, title: bookmark?.lastChapterTitle ?? "續讀"))
            return
        }
        if let first = chapters.first {
            await open(first)
            return
        }
        if detail == nil {
            await load(seed)
        }
        if let first = detail?.chapters.first {
            await open(first)
        } else {
            errorMessage = MangaAPIError.emptyPages.errorDescription
        }
    }

    private func open(_ chapter: MangaChapter) async {
        guard openingChapterID == nil else { return }
        openingChapterID = chapter.id
        defer { openingChapterID = nil }
        do {
            let pages = try await MangaPageResolver.urls(for: displayItem, chapter: chapter)
            let allChapters = chapters.isEmpty ? [chapter] : chapters
            let chIdx = allChapters.firstIndex(where: { $0.id == chapter.id }) ?? 0
            let savedPage = bookmark?.savedPage(for: chapter.id) ?? 0
            launch = MangaReaderLaunch(
                comic: displayItem,
                chapter: chapter,
                chapters: allChapters,
                currentChapterIndex: chIdx,
                initialPageIndex: savedPage,
                initialPages: pages
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Workspace

enum MangaWorkspace: Hashable {
    case bookshelf
    case explore
    case search
}

struct MangaRootView: View {
    @ObservedObject private var router = MangaSearchRouter.shared
    @State private var tab = MangaWorkspace.bookshelf

    var body: some View {
        TabView(selection: $tab) {
            Tab("書架", systemImage: "books.vertical", value: MangaWorkspace.bookshelf) {
                MangaBookshelfView()
            }
            Tab("探索", systemImage: "square.grid.2x2", value: MangaWorkspace.explore) {
                MangaExploreView()
            }
            Tab("搜尋", systemImage: "magnifyingglass", value: MangaWorkspace.search) {
                MangaGlobalSearchView()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .preferredColorScheme(.dark)
        .tint(.white)
        .onChange(of: router.token) { _, _ in
            tab = .search
        }
    }
}

#Preview("書架") {
    MangaBookshelfView()
        .preferredColorScheme(.dark)
}

#Preview("工作區") {
    MangaRootView()
}
