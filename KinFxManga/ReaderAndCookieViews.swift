import SwiftUI
import UIKit
import WebKit

// MARK: - Chrome

enum MangaReaderPalette {
    static let obsidian = Color(red: 10.0 / 255.0, green: 12.0 / 255.0, blue: 16.0 / 255.0)
    static let accent = Color(red: 0.93, green: 0.36, blue: 0.56)
    static let stroke = Color.white.opacity(0.12)
}

// MARK: - Reading mode

enum MangaReadingMode: String, CaseIterable, Identifiable, Hashable {
    case pagedRTL
    case pagedLTR
    case verticalWebtoon
    case twoPageSpreadRTL

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pagedRTL: return "日漫右至左"
        case .pagedLTR: return "美漫左至右"
        case .verticalWebtoon: return "韓漫垂直條漫"
        case .twoPageSpreadRTL: return "iPad雙頁跨頁"
        }
    }

    var symbol: String {
        switch self {
        case .pagedRTL: return "arrow.left.to.line"
        case .pagedLTR: return "arrow.right.to.line"
        case .verticalWebtoon: return "rectangle.portrait"
        case .twoPageSpreadRTL: return "book.pages"
        }
    }

    var readsRightToLeft: Bool {
        switch self {
        case .pagedRTL, .twoPageSpreadRTL: return true
        case .pagedLTR, .verticalWebtoon: return false
        }
    }
}

// MARK: - Offline paths
// Folder layout matches MangaDownloadManager: Documents/MangaDownloads/<source>_<comicID>_<chapterID>/

@MainActor
enum MangaOfflinePaths {
    static func folder(source: String, comicID: String, chapterID: String) -> URL {
        MangaPaths.downloadsDirectory.appendingPathComponent(
            MangaDownloadManager.folderName(source: source, comicID: comicID, chapterID: chapterID),
            isDirectory: true
        )
    }

    static func pageURLs(for item: DownloadedChapter) -> [URL] {
        let directory = folder(source: item.source, comicID: item.comicID, chapterID: item.chapterID)
        let named = item.pageFileNames.map { resolve(name: $0, in: directory) }
        let existing = named.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existing.isEmpty { return existing }
        return scannedImages(in: directory) ?? named
    }

    private static func resolve(name: String, in directory: URL) -> URL {
        if name.hasPrefix("file://"), let url = URL(string: name) { return url }
        if name.hasPrefix("/") { return URL(fileURLWithPath: name) }
        return directory.appendingPathComponent(name)
    }

    private static func scannedImages(in directory: URL) -> [URL]? {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return nil }
        let images = urls.filter {
            ["jpg", "jpeg", "png", "webp", "gif", "avif"].contains($0.pathExtension.lowercased())
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return images.isEmpty ? nil : images
    }
}

// MARK: - Webtoon layout settings
// Persistent keys: kinfx.manga.webtoonSizingMode, kinfx.manga.webtoonWidthRatio,
// kinfx.manga.webtoonPageGap, kinfx.manga.readerDim

enum WebtoonSizingMode: String, CaseIterable, Identifiable, Hashable {
    case fitHeight
    case customWidth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fitHeight: return "跟高度 · 單頁適配螢幕高"
        case .customWidth: return "自訂頁寬比例"
        }
    }

    var symbol: String {
        switch self {
        case .fitHeight: return "arrow.up.and.down.square"
        case .customWidth: return "arrow.left.and.right.square"
        }
    }
}

enum WebtoonPageGap: String, CaseIterable, Identifiable, Hashable {
    case seamless
    case tight
    case paged

    var id: String { rawValue }

    var points: CGFloat {
        switch self {
        case .seamless: return 0
        case .tight: return 6
        case .paged: return 16
        }
    }

    var title: String {
        switch self {
        case .seamless: return "0pt 無縫"
        case .tight: return "6pt 微距"
        case .paged: return "16pt 分頁"
        }
    }
}

// MARK: - In-Memory Decoded Page Cache (Zero-Lag Webtoon & Paged Preload)

final class MangaImageMemoryCache: @unchecked Sendable {
    static let shared = MangaImageMemoryCache()
    private let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 48
        c.totalCostLimit = 220 * 1024 * 1024 // 220 MB decoded pages
        return c
    }()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func store(_ image: UIImage, for url: URL) {
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: url as NSURL, cost: max(1, cost))
    }

    func fetch(url: URL) async throws -> UIImage {
        if let cached = image(for: url) {
            return cached
        }
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inFlight[url] {
                return existing
            }
            let created = Task.detached(priority: .userInitiated) { () -> UIImage? in
                do {
                    let data: Data
                    if url.isFileURL {
                        data = try Data(contentsOf: url)
                    } else {
                        var req = URLRequest(url: url, timeoutInterval: 40)
                        req.cachePolicy = .returnCacheDataElseLoad
                        let (downloaded, resp) = try await URLSession.shared.data(for: req)
                        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                            return nil
                        }
                        data = downloaded
                    }
                    guard let img = UIImage(data: data) else { return nil }
                    let prepared = img.preparingForDisplay() ?? img
                    MangaImageMemoryCache.shared.store(prepared, for: url)
                    return prepared
                } catch {
                    return nil
                }
            }
            inFlight[url] = created
            return created
        }
        let result = await task.value
        lock.withLock {
            inFlight.removeValue(forKey: url)
        }
        guard let decoded = result else {
            throw URLError(.cannotDecodeContentData)
        }
        return decoded
    }

    func preload(urls: [URL]) {
        for url in urls {
            if image(for: url) != nil { continue }
            Task.detached(priority: .utility) {
                _ = try? await MangaImageMemoryCache.shared.fetch(url: url)
            }
        }
    }
}

enum MangaPhotoSaver {
    static func write(_ image: UIImage) {
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
    }
}

// MARK: - Zoomable page

enum MangaPageTapLayout {
    case none
    case paged
    case spreadLeft
    case spreadRight
    case webtoon
}

struct ZoomableMangaPage: View {
    let url: URL?
    let pageNumber: Int
    let pageCount: Int
    var fillsBounds: Bool = true
    var tapLayout: MangaPageTapLayout = .paged
    var backdrop: Color = .black
    var viewportHeight: CGFloat = 0
    var loadEnabled: Bool = true
    var onLeadingTap: (() -> Void)?
    var onTrailingTap: (() -> Void)?
    var onCenterTap: (() -> Void)?
    var onTopEdgeTap: (() -> Void)?
    var onBottomEdgeTap: (() -> Void)?
    var onScaleChange: ((CGFloat) -> Void)?
    var onConsumeTap: (() -> Void)?
    var onToggleSizing: (() -> Void)?
    var onStatus: ((String) -> Void)?

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var image: UIImage?
    @State private var failed = false
    @State private var loading = false
    @State private var attempt = 0
    @State private var pendingTap: Task<Void, Never>?
    @State private var measuredSize: CGSize = .zero

    private let minScale: CGFloat = 1
    private let maxScale: CGFloat = 4.5
    private let doubleTapScale: CGFloat = 2.5

    var body: some View {
        Group {
            if fillsBounds {
                GeometryReader { geo in
                    interactivePage(in: geo.size, bounded: true)
                }
            } else {
                interactivePage(in: measuredSize == .zero ? nil : measuredSize, bounded: false)
                    .onGeometryChange(for: CGSize.self) { proxy in
                        proxy.size
                    } action: { _, newValue in
                        measuredSize = newValue
                    }
            }
        }
        .task(id: loadKey) {
            await loadImage()
        }
        .onChange(of: url) { _, _ in
            resetZoom()
        }
        .onChange(of: loadEnabled) { _, enabled in
            if enabled, image == nil {
                Task { await loadImage() }
            }
        }
        .onChange(of: scale) { _, newValue in
            onScaleChange?(newValue)
        }
    }

    private var loadKey: String {
        "\(url?.absoluteString ?? "nil")#\(attempt)#\(loadEnabled)"
    }

    private func interactivePage(in size: CGSize?, bounded: Bool) -> some View {
        let stack = pageStack(in: size, bounded: bounded)
            .contentShape(Rectangle())
            .highPriorityGesture(magnifyGesture)
            .highPriorityGesture(doubleTapGesture(in: size))
            .contextMenu { pageMenu(size: size ?? measuredSize) }

        return Group {
            if scale > 1.02 {
                stack.highPriorityGesture(panGesture(in: size))
            } else if tapLayout != .none {
                stack.simultaneousGesture(singleTapGesture(in: size))
            } else {
                stack
            }
        }
    }

    private func pageStack(in size: CGSize?, bounded: Bool) -> some View {
        ZStack {
            backdrop
            imageLayer(bounded: bounded, size: size)
            if failed {
                retryButton
            } else if loading && image == nil {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
            }
            VStack {
                Spacer()
                pageBadge
                    .padding(.bottom, bounded ? 18 : 8)
            }
            .allowsHitTesting(false)
        }
        .frame(
            width: bounded ? size?.width : nil,
            height: bounded ? size?.height : nil
        )
        .frame(maxWidth: bounded ? .infinity : nil, maxHeight: bounded ? .infinity : nil)
    }

    @ViewBuilder
    private func imageLayer(bounded: Bool, size: CGSize?) -> some View {
        if let image {
            let rendered = Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
            if bounded {
                rendered
                    .scaledToFit()
                    .scaleEffect(scale, anchor: .center)
                    .offset(offset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                rendered
                    .aspectRatio(image.size, contentMode: .fit)
                    .scaleEffect(scale, anchor: .center)
                    .offset(offset)
                    .frame(maxWidth: .infinity)
            }
        } else if !bounded {
            backdrop.frame(height: 280)
        }
    }

    private var pageBadge: some View {
        Text(pageCount > 0 ? "\(pageNumber) / \(pageCount)" : "\(pageNumber)")
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(MangaReaderPalette.stroke, lineWidth: 1))
    }

    private var retryButton: some View {
        Button {
            failed = false
            attempt += 1
        } label: {
            Label("重新載入", systemImage: "arrow.clockwise")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(MangaReaderPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func pageMenu(size: CGSize) -> some View {
        Button {
            saveToAlbum()
        } label: {
            Label("儲存圖片到相簿", systemImage: "square.and.arrow.down")
        }
        .disabled(image == nil)

        Button {
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            toggleZoom(at: center, in: size)
        } label: {
            Label("放大 2.5x / 重設縮放", systemImage: "plus.magnifyingglass")
        }
        .disabled(image == nil)

        Button {
            onToggleSizing?()
        } label: {
            Label("切換跟高度 / 滿寬", systemImage: "aspectratio")
        }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                onConsumeTap?()
                pendingTap?.cancel()
                let proposed = lastScale * value.magnification
                scale = min(maxScale, max(minScale, proposed))
                if scale <= 1.01 {
                    offset = .zero
                    lastOffset = .zero
                } else {
                    offset = clamped(offset, in: measuredOr(value.startLocation, fallback: nil))
                }
            }
            .onEnded { _ in
                if scale <= 1.01 {
                    scale = 1
                    lastScale = 1
                    offset = .zero
                    lastOffset = .zero
                } else {
                    lastScale = scale
                    lastOffset = offset
                }
            }
    }

    private func measuredOr(_ point: CGPoint, fallback: CGSize?) -> CGSize? {
        if measuredSize.width > 1, measuredSize.height > 1 { return measuredSize }
        return fallback
    }

    private func panGesture(in size: CGSize?) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard scale > 1.01 else { return }
                let proposed = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
                offset = clamped(proposed, in: size ?? measuredSize)
            }
            .onEnded { _ in
                guard scale > 1.01 else { return }
                lastOffset = offset
            }
    }

    private func doubleTapGesture(in size: CGSize?) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                onConsumeTap?()
                pendingTap?.cancel()
                toggleZoom(at: value.location, in: size ?? measuredSize)
            }
    }

    private func singleTapGesture(in size: CGSize?) -> some Gesture {
        let space: CoordinateSpaceProtocol = tapLayout == .webtoon ? .named("reader") : .local
        return SpatialTapGesture(count: 1, coordinateSpace: space)
            .onEnded { value in
                guard scale <= 1.01 else { return }
                let action = tapAction(at: value.location, in: size ?? measuredSize)
                pendingTap?.cancel()
                pendingTap = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(280))
                    guard !Task.isCancelled else { return }
                    action?()
                }
            }
    }

    private func tapAction(at point: CGPoint, in size: CGSize) -> (() -> Void)? {
        switch tapLayout {
        case .none:
            return nil
        case .webtoon:
            let height = max(viewportHeight, 1)
            if point.y < height * 0.25 { return onTopEdgeTap ?? onCenterTap }
            if point.y > height * 0.75 { return onBottomEdgeTap ?? onCenterTap }
            return onCenterTap
        case .paged:
            let width = max(size.width, 1)
            if point.x < width * 0.25 { return onLeadingTap }
            if point.x > width * 0.75 { return onTrailingTap }
            return onCenterTap
        case .spreadLeft:
            let width = max(size.width, 1)
            if point.x < width * 0.50 { return onLeadingTap }
            return onCenterTap
        case .spreadRight:
            let width = max(size.width, 1)
            if point.x > width * 0.50 { return onTrailingTap }
            return onCenterTap
        }
    }

    private func toggleZoom(at point: CGPoint, in size: CGSize) {
        let width = max(size.width, 1)
        let height = max(size.height, 1)
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            if scale <= 1.05 {
                let next = doubleTapScale
                let dx = point.x - width / 2
                let dy = point.y - height / 2
                let proposed = CGSize(width: -dx * (next - 1), height: -dy * (next - 1))
                scale = next
                lastScale = next
                offset = clamped(proposed, in: size)
                lastOffset = offset
            } else {
                scale = 1
                lastScale = 1
                offset = .zero
                lastOffset = .zero
            }
        }
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
        onScaleChange?(1)
    }

    private func clamped(_ proposed: CGSize, in size: CGSize?) -> CGSize {
        guard let size, size.width > 1, size.height > 1, scale > 1 else { return proposed }
        let maxX = size.width * (scale - 1) / 2 + 40
        let maxY = size.height * (scale - 1) / 2 + 40
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    private func saveToAlbum() {
        guard let image else {
            onStatus?("沒有可儲存的圖片")
            return
        }
        MangaPhotoSaver.write(image)
        onStatus?("已儲存到相簿")
    }

    private func loadImage() async {
        guard loadEnabled else {
            return
        }
        guard let url else {
            image = nil
            failed = true
            loading = false
            return
        }
        if let cached = MangaImageMemoryCache.shared.image(for: url) {
            image = cached
            failed = false
            loading = false
            return
        }
        loading = true
        failed = false
        do {
            let decoded = try await MangaImageMemoryCache.shared.fetch(url: url)
            if Task.isCancelled { return }
            image = decoded
            failed = false
        } catch {
            if Task.isCancelled { return }
            image = nil
            failed = true
        }
        loading = false
    }
}

// MARK: - Layout inspector

private struct ReaderLayoutInspector: View {
    @AppStorage("kinfx.manga.readingMode") private var readingModeRaw = MangaReadingMode.pagedRTL.rawValue
    @AppStorage("kinfx.manga.webtoonSizingMode") private var sizingRaw = WebtoonSizingMode.fitHeight.rawValue
    @AppStorage("kinfx.manga.webtoonWidthRatio") private var widthRatio = 0.65
    @AppStorage("kinfx.manga.webtoonPageGap") private var gapRaw = WebtoonPageGap.seamless.rawValue
    @AppStorage("kinfx.manga.readerDim") private var readerDim = 0.0

    private var mode: MangaReadingMode {
        MangaReadingMode(rawValue: readingModeRaw) ?? .pagedRTL
    }

    private var sizing: WebtoonSizingMode {
        WebtoonSizingMode(rawValue: sizingRaw) ?? .fitHeight
    }

    private var widthBinding: Binding<Double> {
        Binding(
            get: { min(1, max(0.45, widthRatio)) },
            set: { newValue in
                widthRatio = min(1, max(0.45, newValue))
                sizingRaw = WebtoonSizingMode.customWidth.rawValue
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label("版面與手勢設定 (Layout & Sizing Inspector)", systemImage: "slider.horizontal.3")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)

                inspectorSection("閱讀模式", systemImage: "book.pages") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(MangaReadingMode.allCases) { item in
                            selectPill(
                                title: item.title,
                                systemImage: item.symbol,
                                selected: item == mode
                            ) {
                                readingModeRaw = item.rawValue
                            }
                        }
                    }
                }

                inspectorSection("條漫每頁大細", systemImage: "rectangle.portrait") {
                    VStack(alignment: .leading, spacing: 8) {
                        selectPill(
                            title: WebtoonSizingMode.fitHeight.title,
                            systemImage: WebtoonSizingMode.fitHeight.symbol,
                            selected: sizing == .fitHeight
                        ) {
                            sizingRaw = WebtoonSizingMode.fitHeight.rawValue
                        }
                        selectPill(
                            title: WebtoonSizingMode.customWidth.title,
                            systemImage: WebtoonSizingMode.customWidth.symbol,
                            selected: sizing == .customWidth
                        ) {
                            sizingRaw = WebtoonSizingMode.customWidth.rawValue
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("頁寬比例")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(Int((min(1, max(0.45, widthRatio)) * 100).rounded()))%")
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .foregroundStyle(MangaReaderPalette.accent)
                        }
                        Slider(value: widthBinding, in: 0.45...1.0)
                            .tint(MangaReaderPalette.accent)
                        HStack {
                            Text("45%")
                            Spacer()
                            Text("100%")
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            ForEach(widthPresets, id: \.self) { preset in
                                let selected = sizing == .customWidth && abs(widthRatio - preset) < 0.008
                                Button {
                                    widthRatio = preset
                                    sizingRaw = WebtoonSizingMode.customWidth.rawValue
                                } label: {
                                    Text("\(Int(preset * 100))%")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(
                                            selected ? MangaReaderPalette.accent.opacity(0.9) : Color.white.opacity(0.06),
                                            in: Capsule()
                                        )
                                        .overlay(Capsule().stroke(MangaReaderPalette.stroke, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text(sizing == .fitHeight
                             ? "跟高度：每頁縮進視窗高度 92%，水平置中，不再貼滿螢幕寬。"
                             : "自訂頁寬：條漫置中，左右留曜石邊。拖動滑桿即時改寬。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                inspectorSection("頁間距", systemImage: "rectangle.split.1x2") {
                    HStack(spacing: 8) {
                        ForEach(WebtoonPageGap.allCases) { gap in
                            selectPill(
                                title: gap.title,
                                systemImage: "arrow.up.and.down",
                                selected: gapRaw == gap.rawValue
                            ) {
                                gapRaw = gap.rawValue
                            }
                        }
                    }
                }

                inspectorSection("亮度遮罩", systemImage: "sun.min") {
                    HStack {
                        Image(systemName: "sun.max")
                        Slider(value: $readerDim, in: 0...0.72)
                            .tint(MangaReaderPalette.accent)
                        Image(systemName: "moon")
                        Text("\(Int((readerDim * 100).rounded()))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .frame(width: 40, alignment: .trailing)
                    }
                }

                inspectorSection("雙頁跨頁與免提自動翻頁", systemImage: "book.pages") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(
                            "雙頁模式：首頁單獨顯示（對齊跨頁）",
                            isOn: Binding(
                                get: { UserDefaults.standard.object(forKey: "kinfx.manga.spreadFirstPageSolo") as? Bool ?? true },
                                set: { UserDefaults.standard.set($0, forKey: "kinfx.manga.spreadFirstPageSolo") }
                            )
                        )
                        .font(.subheadline)
                        .tint(MangaReaderPalette.accent)
                        Text("日漫第 1 頁通常係單頁封面；開啟後第 2–3 頁、第 4–5 頁先會合併成跨頁，唔會錯位。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                inspectorSection("手勢", systemImage: "hand.draw") {
                    VStack(alignment: .leading, spacing: 8) {
                        hint("arrow.left.and.right", "單指左右滑動轉頁，跟隨系統分頁物理")
                        hint("hand.tap", "左右各 25% 點按轉頁，中央 50% 顯示或隱藏介面")
                        hint("arrow.down", "未放大時下拉超過 90pt 關閉閱讀器")
                        hint("plus.magnifyingglass", "雙指縮放 1.0x 至 4.5x，雙擊 2.5x 或以原點重設")
                        hint("keyboard", "Magic Keyboard 左右方向鍵與空白鍵轉頁")
                        hint("rectangle.portrait", "條漫：上下邊緣、空白鍵或方向鍵滾動一個視窗高度")
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 440)
        .frame(maxHeight: 640)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var widthPresets: [Double] { [0.50, 0.65, 0.80, 1.00] }

    private func inspectorSection<Content: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func selectPill(title: String, systemImage: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    selected ? MangaReaderPalette.accent.opacity(0.9) : Color.white.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(MangaReaderPalette.stroke, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private func hint(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Reader

struct ProMangaReaderView: View {
    let comic: MangaItem
    let chapters: [MangaChapter]
    @State var currentChapterIndex: Int
    var initialPageIndex: Int
    private let seededPages: [URL]
    private let seedChapterID: String?

    @State private var pages: [URL] = []
    @State private var pageIndex = 0
    @State private var hudVisible = true
    @State private var isLoading = false
    @State private var isOffline = false
    @State private var errorMessage: String?
    @State private var downloadNote: String?
    @State private var photoNote: String?
    @State private var reloadToken = 0
    @State private var sliderScrollToken = 0
    @State private var openAtEnd = false
    @State private var didApplyInitialPage = false
    @State private var singleScale: CGFloat = 1
    @State private var spreadLeftScale: CGFloat = 1
    @State private var spreadRightScale: CGFloat = 1
    @State private var showInspector = false
    @State private var dismissDrag: CGFloat = 0
    @State private var dismissArmed = false
    @State private var didRequestDismiss = false
    @State private var viewport: CGSize = CGSize(width: 1024, height: 768)
    @State private var webtoonPosition = ScrollPosition(idType: Int.self, edge: .top)
    @State private var webtoonOffsetY: CGFloat = 0
    @State private var webtoonInsetTop: CGFloat = 0
    @State private var webtoonContentHeight: CGFloat = 0
    @State private var webtoonContainerHeight: CGFloat = 0
    @State private var pendingNavTap: Task<Void, Never>?
    @FocusState private var keyboardArmed: Bool
    @AppStorage("kinfx.manga.readingMode") private var readingModeRaw = MangaReadingMode.pagedRTL.rawValue
    @AppStorage("kinfx.manga.webtoonSizingMode") private var sizingRaw = WebtoonSizingMode.fitHeight.rawValue
    @AppStorage("kinfx.manga.webtoonWidthRatio") private var widthRatio = 0.65
    @AppStorage("kinfx.manga.webtoonPageGap") private var gapRaw = WebtoonPageGap.seamless.rawValue
    @AppStorage("kinfx.manga.readerDim") private var readerDim = 0.0
    @AppStorage("kinfx.manga.spreadFirstPageSolo") private var spreadFirstPageSolo = true
    @AppStorage("kinfx.manga.aiTranslate") private var aiTranslate = false
    @State private var autoPlayActive = false
    @State private var autoPlayTask: Task<Void, Never>?
    @ObservedObject private var downloadManager = MangaDownloadManager.shared
    @Environment(\.dismiss) private var dismiss

    init(
        comic: MangaItem,
        chapters: [MangaChapter],
        currentChapterIndex: Int = 0,
        initialPageIndex: Int = 0,
        seededPages: [URL] = []
    ) {
        self.comic = comic
        self.chapters = chapters
        let clampedIndex = chapters.isEmpty ? 0 : min(max(currentChapterIndex, 0), chapters.count - 1)
        self._currentChapterIndex = State(initialValue: clampedIndex)
        self.initialPageIndex = initialPageIndex
        self.seededPages = seededPages
        self.seedChapterID = seededPages.isEmpty ? nil : chapters.indices.contains(clampedIndex) ? chapters[clampedIndex].id : nil
    }

    /// Library / detail sheet entry. `initialPages` are file URLs when offline, otherwise proxied http URLs.
    init(comic: MangaItem, chapter: MangaChapter, initialPages: [URL] = [], initialPageIndex: Int = 0) {
        self.init(
            comic: comic,
            chapters: [chapter],
            currentChapterIndex: 0,
            initialPageIndex: initialPageIndex,
            seededPages: initialPages
        )
    }

    private var mode: MangaReadingMode {
        MangaReadingMode(rawValue: readingModeRaw) ?? .pagedRTL
    }

    private var sizingMode: WebtoonSizingMode {
        WebtoonSizingMode(rawValue: sizingRaw) ?? .fitHeight
    }

    private var gapPoints: CGFloat {
        (WebtoonPageGap(rawValue: gapRaw) ?? .seamless).points
    }

    private var clampedWidthRatio: CGFloat {
        CGFloat(min(1, max(0.45, widthRatio)))
    }

    private var currentChapter: MangaChapter? {
        chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex] : nil
    }

    private var isZoomed: Bool {
        singleScale > 1.02 || spreadLeftScale > 1.02 || spreadRightScale > 1.02
    }

    private var taskID: String {
        "\(currentChapterIndex)#\(reloadToken)"
    }

    private var fitHeightStep: CGFloat {
        max(160, viewport.height * 0.92)
    }

    var body: some View {
        ZStack {
            MangaReaderPalette.obsidian.ignoresSafeArea()
            readerCanvas
                .ignoresSafeArea()
            Color.black
                .opacity(min(0.72, max(0, readerDim)))
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if isLoading && pages.isEmpty {
                ProgressView("載入章節…")
                    .tint(.white)
                    .foregroundStyle(.white)
            }
            if let errorMessage, pages.isEmpty {
                errorPanel(errorMessage)
            }
            if let photoNote {
                VStack {
                    Spacer()
                    Label(photoNote, systemImage: "checkmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(MangaReaderPalette.stroke, lineWidth: 1))
                        .padding(.bottom, hudVisible ? 150 : 36)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            hud
        }
        .offset(y: max(dismissDrag, 0) * 0.55)
        .scaleEffect(dismissDrag > 0 ? max(0.92, 1 - dismissDrag / 2200) : 1, anchor: .top)
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .persistentSystemOverlays(hudVisible ? .automatic : .hidden)
        .focusable()
        .focused($keyboardArmed)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow, phases: [.down, .repeat]) { _ in
            handleKeyLeft()
        }
        .onKeyPress(.rightArrow, phases: [.down, .repeat]) { _ in
            handleKeyRight()
        }
        .onKeyPress(.space, phases: [.down, .repeat]) { _ in
            handleKeySpace()
        }
        .onKeyPress(.upArrow, phases: [.down, .repeat]) { _ in
            guard mode == .verticalWebtoon else { return .ignored }
            scrollWebtoon(direction: -1)
            return .handled
        }
        .onKeyPress(.downArrow, phases: [.down, .repeat]) { _ in
            guard mode == .verticalWebtoon else { return .ignored }
            scrollWebtoon(direction: 1)
            return .handled
        }
        .modifier(PagedDismissModifier(enabled: !isZoomed, gesture: pullDismissGesture))
        .task(id: taskID) {
            await loadCurrentChapter()
        }
        .onAppear {
            keyboardArmed = true
        }
        .onChange(of: pageIndex) { _, _ in
            singleScale = 1
            spreadLeftScale = 1
            spreadRightScale = 1
            saveProgress()
            warmupAdjacent()
        }
        .onChange(of: readingModeRaw) { _, _ in
            singleScale = 1
            spreadLeftScale = 1
            spreadRightScale = 1
            keyboardArmed = true
            if mode == .twoPageSpreadRTL, pageIndex % 2 != 0 {
                pageIndex -= pageIndex % 2
            }
        }
        .onChange(of: showInspector) { _, shown in
            if !shown { keyboardArmed = true }
        }
        .onChange(of: photoNote) { _, note in
            guard note != nil else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.8))
                photoNote = nil
            }
        }
        .onDisappear {
            saveProgress()
        }
        .sensoryFeedback(.selection, trigger: pageIndex)
    }

    private var readerCanvas: some View {
        GeometryReader { geo in
            Group {
                switch mode {
                case .pagedRTL, .pagedLTR:
                    pagedCanvas
                case .twoPageSpreadRTL:
                    spreadPager
                case .verticalWebtoon:
                    webtoonCanvas(viewport: geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .coordinateSpace(name: "reader")
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { _, newValue in
                viewport = newValue
            }
        }
    }

    private var pageDirection: LayoutDirection {
        mode == .pagedRTL ? .rightToLeft : .leftToRight
    }

    private var safePageSelection: Binding<Int> {
        Binding(
            get: { pages.indices.contains(pageIndex) ? pageIndex : 0 },
            set: { newValue in
                guard !pages.isEmpty else { return }
                let clamped = min(max(newValue, 0), pages.count - 1)
                if clamped != pageIndex {
                    pageIndex = clamped
                }
            }
        )
    }

    @ViewBuilder
    private var pagedCanvas: some View {
        if pages.isEmpty {
            Color.black
        } else {
            TabView(selection: safePageSelection) {
                ForEach(pages.indices, id: \.self) { index in
                    pagedPage(index)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, pageDirection)
            .scrollDisabled(isZoomed)
            .simultaneousGesture(pullDismissGesture)
        }
    }

    private func pagedPage(_ index: Int) -> some View {
        ZoomableMangaPage(
            url: effectivePageURL(at: index),
            pageNumber: index + 1,
            pageCount: pages.count,
            fillsBounds: true,
            tapLayout: isZoomed ? .none : .paged,
            loadEnabled: abs(index - pageIndex) <= 6,
            onLeadingTap: handleLeadingTap,
            onTrailingTap: handleTrailingTap,
            onCenterTap: { hudVisible.toggle() },
            onScaleChange: { newValue in
                guard index == pageIndex else { return }
                singleScale = newValue
            },
            onConsumeTap: cancelPendingNav,
            onToggleSizing: toggleFitVersusFullWidth,
            onStatus: { photoNote = $0 }
        )
    }

    private var spreadCount: Int {
        guard !pages.isEmpty else { return 0 }
        if spreadFirstPageSolo {
            return 1 + max(0, (pages.count) / 2)
        }
        return max(0, (pages.count + 1) / 2)
    }

    private var spreadSelection: Binding<Int> {
        Binding(
            get: {
                guard spreadCount > 0 else { return 0 }
                if spreadFirstPageSolo {
                    if pageIndex == 0 { return 0 }
                    return min((pageIndex + 1) / 2, spreadCount - 1)
                }
                return min(pageIndex / 2, spreadCount - 1)
            },
            set: { newValue in
                guard spreadCount > 0 else { return }
                let spread = min(max(newValue, 0), spreadCount - 1)
                let next: Int
                if spreadFirstPageSolo {
                    next = spread == 0 ? 0 : min(spread * 2 - 1, max(pages.count - 1, 0))
                } else {
                    next = min(spread * 2, max(pages.count - 1, 0))
                }
                if next != pageIndex {
                    pageIndex = next
                }
            }
        )
    }

    @ViewBuilder
    private var spreadPager: some View {
        if pages.isEmpty {
            Color.black
        } else {
            TabView(selection: spreadSelection) {
                ForEach(0..<spreadCount, id: \.self) { spread in
                    spreadSlot(spread: spread)
                        .tag(spread)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, .rightToLeft)
            .scrollDisabled(isZoomed)
            .simultaneousGesture(pullDismissGesture)
        }
    }

    @ViewBuilder
    private func spreadSlot(spread: Int) -> some View {
        if spreadFirstPageSolo && spread == 0 {
            spreadPage(index: 0, layout: .paged, scale: $spreadRightScale)
        } else {
            let start = spreadFirstPageSolo ? (spread * 2 - 1) : (spread * 2)
            spreadPair(start: start)
        }
    }

    private func spreadPair(start: Int) -> some View {
        HStack(spacing: 0) {
            spreadPage(index: start + 1, layout: .spreadLeft, scale: $spreadLeftScale)
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)
            spreadPage(index: start, layout: .spreadRight, scale: $spreadRightScale)
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func spreadPage(index: Int, layout: MangaPageTapLayout, scale: Binding<CGFloat>) -> some View {
        Group {
            if let url = effectivePageURL(at: index) {
                ZoomableMangaPage(
                    url: url,
                    pageNumber: index + 1,
                    pageCount: pages.count,
                    fillsBounds: true,
                    tapLayout: isZoomed ? .none : layout,
                    loadEnabled: abs(index - pageIndex) <= 6,
                    onLeadingTap: handleLeadingTap,
                    onTrailingTap: handleTrailingTap,
                    onCenterTap: { hudVisible.toggle() },
                    onScaleChange: { scale.wrappedValue = $0 },
                    onConsumeTap: cancelPendingNav,
                    onToggleSizing: toggleFitVersusFullWidth,
                    onStatus: { photoNote = $0 }
                )
            } else {
                Color.black
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func webtoonCanvas(viewport viewSize: CGSize) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: gapPoints) {
                ForEach(Array(pages.enumerated()), id: \.offset) { index, url in
                    webtoonPage(index: index, url: url, viewport: viewSize)
                        .id(index)
                        .background(webtoonProbe(index))
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .scrollDisabled(isZoomed)
        .scrollPosition($webtoonPosition, anchor: .top)
        .coordinateSpace(name: "mangaWebtoon")
        .simultaneousGesture(webtoonTapGesture(viewport: viewSize))
        .simultaneousGesture(pullDismissGesture)
        .onScrollGeometryChange(for: WebtoonMetrics.self) { geo in
            WebtoonMetrics(
                offsetY: geo.contentOffset.y,
                contentHeight: geo.contentSize.height,
                viewportHeight: geo.containerSize.height,
                insetTop: geo.contentInsets.top
            )
        } action: { _, metrics in
            webtoonOffsetY = metrics.offsetY
            webtoonContentHeight = metrics.contentHeight
            webtoonContainerHeight = metrics.viewportHeight
            webtoonInsetTop = metrics.insetTop
        }
        .onPreferenceChange(WebtoonPagePreference.self) { frames in
            guard mode == .verticalWebtoon, !frames.isEmpty else { return }
            let best = frames.min { abs($0.value) < abs($1.value) }
            if let best, best.key != pageIndex, pages.indices.contains(best.key) {
                pageIndex = best.key
            }
        }
        .onChange(of: sliderScrollToken) { _, _ in
            guard pages.indices.contains(pageIndex) else { return }
            withAnimation(.smooth(duration: 0.28)) {
                webtoonPosition.scrollTo(id: pageIndex, anchor: .top)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                jumpWebtoonToCurrentPage()
            }
        }
        .id(currentChapterIndex)
    }

    @ViewBuilder
    private func webtoonPage(index: Int, url: URL, viewport viewSize: CGSize) -> some View {
        let slotHeight = max(120, viewSize.height * 0.92)
        let stripWidth = max(120, viewSize.width * clampedWidthRatio)
        ZoomableMangaPage(
            url: effectivePageURL(at: index) ?? url,
            pageNumber: index + 1,
            pageCount: pages.count,
            fillsBounds: sizingMode == .fitHeight,
            tapLayout: .none,
            backdrop: .clear,
            viewportHeight: viewSize.height,
            loadEnabled: true,
            onCenterTap: { hudVisible.toggle() },
            onScaleChange: { newValue in
                guard index == pageIndex else { return }
                singleScale = newValue
            },
            onConsumeTap: cancelPendingNav,
            onToggleSizing: toggleFitVersusFullWidth,
            onStatus: { photoNote = $0 }
        )
        .frame(width: sizingMode == .customWidth ? stripWidth : nil)
        .frame(maxWidth: .infinity)
        .frame(height: sizingMode == .fitHeight ? slotHeight : nil)
    }

    private func webtoonProbe(_ index: Int) -> some View {
        GeometryReader { geo in
            Color.clear.preference(
                key: WebtoonPagePreference.self,
                value: [index: geo.frame(in: .named("mangaWebtoon")).minY]
            )
        }
    }

    private func webtoonTapGesture(viewport viewSize: CGSize) -> some Gesture {
        SpatialTapGesture(coordinateSpace: .named("reader"))
            .onEnded { value in
                guard !isZoomed, mode == .verticalWebtoon else { return }
                let point = value.location
                let height = max(viewSize.height, 1)
                scheduleNav {
                    if point.y < height * 0.25 {
                        scrollWebtoon(direction: -1)
                    } else if point.y > height * 0.75 {
                        scrollWebtoon(direction: 1)
                    } else {
                        hudVisible.toggle()
                    }
                }
            }
    }

    private var webtoonAtTop: Bool {
        abs(webtoonOffsetY + webtoonInsetTop) < 28
    }

    private var pullDismissGesture: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .local)
            .onChanged { value in
                guard !isZoomed else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard dy > 0, abs(dy) > abs(dx) * 1.35 else { return }
                if mode == .verticalWebtoon {
                    if !dismissArmed {
                        dismissArmed = webtoonAtTop
                    }
                    guard dismissArmed else { return }
                }
                dismissDrag = dy
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                let armed = mode != .verticalWebtoon || dismissArmed
                dismissArmed = false
                if !isZoomed, armed, dy > 90, abs(dy) > abs(dx) * 1.15 {
                    requestDismiss()
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        dismissDrag = 0
                    }
                }
            }
    }

    private var hud: some View {
        VStack(spacing: 0) {
            if hudVisible {
                topBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if hudVisible {
                bottomBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: hudVisible)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                requestDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(MangaReaderPalette.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("關閉")

            VStack(alignment: .leading, spacing: 2) {
                Text(comic.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(currentChapter?.title ?? "章節")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            aiTranslateButton
            autoPlayButton
            modePicker
            inspectorButton
            downloadButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MangaReaderPalette.stroke).frame(height: 1)
        }
        .onDisappear {
            autoPlayTask?.cancel()
            autoPlayActive = false
        }
    }

    private var aiTranslateButton: some View {
        Button {
            aiTranslate.toggle()
            warmupAdjacent()
            photoNote = aiTranslate ? "AI 漢化修圖已開啟（自動去日文＋直排繁中嵌字）" : "已切回原圖"
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "character.bubble.fill")
                    .font(.caption.weight(.bold))
                Text(aiTranslate ? "AI漢化中" : "AI漢化")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(aiTranslate ? Color.black : Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(aiTranslate ? MangaReaderPalette.accent : Color.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().stroke(MangaReaderPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("AI 漢化修圖")
    }

    private var autoPlayButton: some View {
        Button {
            autoPlayActive.toggle()
            autoPlayTask?.cancel()
            if autoPlayActive {
                autoPlayTask = Task { @MainActor in
                    while !Task.isCancelled && autoPlayActive {
                        try? await Task.sleep(for: .seconds(3.5))
                        guard !Task.isCancelled && autoPlayActive else { break }
                        if mode == .verticalWebtoon {
                            scrollWebtoon(direction: 1)
                        } else {
                            advance()
                        }
                    }
                }
            }
        } label: {
            Image(systemName: autoPlayActive ? "pause.circle.fill" : "play.circle")
                .font(.body.weight(.semibold))
                .foregroundStyle(autoPlayActive ? MangaReaderPalette.accent : .white)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(MangaReaderPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(autoPlayActive ? "暫停自動翻頁" : "免提自動翻頁")
    }

    private var inspectorButton: some View {
        Button {
            showInspector = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.body.weight(.semibold))
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(MangaReaderPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("版面與手勢設定")
        .popover(isPresented: $showInspector, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            ReaderLayoutInspector()
                .presentationCompactAdaptation(.popover)
                .presentationBackground(.ultraThinMaterial)
        }
    }

    private var modePicker: some View {
        Menu {
            ForEach(MangaReadingMode.allCases) { item in
                Button {
                    readingModeRaw = item.rawValue
                } label: {
                    if item == mode {
                        Label(item.title, systemImage: "checkmark")
                    } else {
                        Label(item.title, systemImage: item.symbol)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: mode.symbol)
                Text(mode.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(MangaReaderPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("閱讀模式")
    }

    private var downloadButton: some View {
        Button {
            downloadCurrentChapter()
        } label: {
            Group {
                if currentChapterDownloaded {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if let progress = currentDownloadProgress {
                    ProgressView(value: min(max(progress, 0), 1))
                        .progressViewStyle(.circular)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "arrow.down.circle")
                }
            }
            .font(.title3)
            .frame(width: 36, height: 36)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().stroke(MangaReaderPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(currentChapterDownloaded || currentChapter == nil)
        .accessibilityLabel(currentChapterDownloaded ? "已下載" : "下載章節")
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack {
                Text(pageLabel)
                    .font(.caption.monospacedDigit().weight(.semibold))
                if isOffline {
                    Label("離線", systemImage: "internaldrive")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }
                if sizingMode == .fitHeight, mode == .verticalWebtoon {
                    Label("跟高度", systemImage: "arrow.up.and.down.square")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                } else if mode == .verticalWebtoon {
                    Text("\(Int((clampedWidthRatio * 100).rounded()))%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if let statusNote {
                    Text(statusNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(chapterLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if pages.count > 1 {
                Slider(value: pageSlider, in: 0...Double(pages.count - 1), step: 1)
                    .tint(MangaReaderPalette.accent)
            }
            HStack {
                Button {
                    goToChapter(currentChapterIndex - 1, atEnd: true)
                } label: {
                    Label("上一話", systemImage: "chevron.left")
                }
                .disabled(currentChapterIndex <= 0)
                Spacer()
                chapterMenu
                Spacer()
                Button {
                    goToChapter(currentChapterIndex + 1, atEnd: false)
                } label: {
                    Label("下一話", systemImage: "chevron.right")
                }
                .disabled(currentChapterIndex >= chapters.count - 1)
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(MangaReaderPalette.stroke).frame(height: 1)
        }
    }

    private var chapterMenu: some View {
        Menu {
            ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                Button {
                    goToChapter(index, atEnd: false)
                } label: {
                    if index == currentChapterIndex {
                        Label(chapter.displayTitle, systemImage: "checkmark")
                    } else {
                        Text(chapter.displayTitle)
                    }
                }
            }
        } label: {
            Label("章節", systemImage: "list.bullet")
        }
        .disabled(chapters.isEmpty)
        .accessibilityLabel("章節目錄")
    }

    private var pageLabel: String {
        guard !pages.isEmpty else { return "0 / 0" }
        if mode == .twoPageSpreadRTL {
            let start = pageIndex - (pageIndex % 2)
            let right = start + 1
            if pages.indices.contains(start + 1) {
                return "\(right)-\(start + 2) / \(pages.count)"
            }
            return "\(right) / \(pages.count)"
        }
        return "\(min(pageIndex, pages.count - 1) + 1) / \(pages.count)"
    }

    private var chapterLabel: String {
        guard !chapters.isEmpty else { return "沒有章節" }
        return "第 \(currentChapterIndex + 1) / \(chapters.count) 話"
    }

    private var pageSlider: Binding<Double> {
        Binding(
            get: { Double(min(pageIndex, max(pages.count - 1, 0))) },
            set: { newValue in
                guard pages.count > 1 else { return }
                var index = Int(newValue.rounded())
                if mode == .twoPageSpreadRTL {
                    index -= index % 2
                }
                index = min(max(index, 0), pages.count - 1)
                if index != pageIndex {
                    pageIndex = index
                    sliderScrollToken += 1
                }
            }
        )
    }

    private func errorPanel(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("重試") {
                reloadToken += 1
            }
            .buttonStyle(.borderedProminent)
            .tint(MangaReaderPalette.accent)
        }
        .padding(24)
        .frame(maxWidth: 420)
    }

    private func handleKeyLeft() -> KeyPress.Result {
        if mode == .verticalWebtoon {
            scrollWebtoon(direction: -1)
        } else {
            handleLeadingTap()
        }
        return .handled
    }

    private func handleKeyRight() -> KeyPress.Result {
        if mode == .verticalWebtoon {
            scrollWebtoon(direction: 1)
        } else {
            handleTrailingTap()
        }
        return .handled
    }

    private func handleKeySpace() -> KeyPress.Result {
        if mode == .verticalWebtoon {
            scrollWebtoon(direction: 1)
        } else {
            advance()
        }
        return .handled
    }

    private func handleLeadingTap() {
        if mode.readsRightToLeft {
            advance()
        } else if mode == .pagedLTR {
            retreat()
        }
    }

    private func handleTrailingTap() {
        if mode.readsRightToLeft {
            retreat()
        } else if mode == .pagedLTR {
            advance()
        }
    }

    private func advance() {
        let step = mode == .twoPageSpreadRTL ? 2 : 1
        let next = pageIndex + step
        if next < pages.count {
            withAnimation(.smooth(duration: 0.28)) {
                pageIndex = next
            }
        } else {
            goToChapter(currentChapterIndex + 1, atEnd: false)
        }
    }

    private func retreat() {
        let step = mode == .twoPageSpreadRTL ? 2 : 1
        let next = pageIndex - step
        if next >= 0 {
            withAnimation(.smooth(duration: 0.28)) {
                pageIndex = next
            }
        } else {
            goToChapter(currentChapterIndex - 1, atEnd: true)
        }
    }

    private func scrollWebtoon(direction: Int) {
        let step = fitHeightStep
        let current = webtoonPosition.point?.y ?? webtoonOffsetY
        let limit = max(0, webtoonContentHeight - max(webtoonContainerHeight, viewport.height))
        if direction > 0, limit > 0, current >= limit - 24 {
            goToChapter(currentChapterIndex + 1, atEnd: false)
            return
        }
        if direction < 0, current <= 24 {
            goToChapter(currentChapterIndex - 1, atEnd: true)
            return
        }
        let target = min(max(0, current + CGFloat(direction) * step), limit > 0 ? limit : current + step)
        withAnimation(.smooth(duration: 0.32)) {
            webtoonPosition.scrollTo(y: target)
        }
    }

    private func jumpWebtoonToCurrentPage() {
        guard pages.indices.contains(pageIndex) else { return }
        webtoonPosition.scrollTo(id: pageIndex, anchor: .top)
    }

    private func scheduleNav(_ action: @escaping () -> Void) {
        pendingNavTap?.cancel()
        pendingNavTap = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            action()
        }
    }

    private func cancelPendingNav() {
        pendingNavTap?.cancel()
        pendingNavTap = nil
    }

    private func requestDismiss() {
        guard !didRequestDismiss else { return }
        didRequestDismiss = true
        dismiss()
    }

    private func toggleFitVersusFullWidth() {
        if sizingMode == .fitHeight {
            widthRatio = 1
            sizingRaw = WebtoonSizingMode.customWidth.rawValue
        } else {
            sizingRaw = WebtoonSizingMode.fitHeight.rawValue
        }
        if mode != .verticalWebtoon {
            readingModeRaw = MangaReadingMode.verticalWebtoon.rawValue
        }
    }

    private func goToChapter(_ index: Int, atEnd: Bool) {
        guard chapters.indices.contains(index), index != currentChapterIndex else { return }
        openAtEnd = atEnd
        didApplyInitialPage = true
        pages = []
        pageIndex = 0
        singleScale = 1
        dismissArmed = false
        dismissDrag = 0
        currentChapterIndex = index
        webtoonPosition.scrollTo(edge: .top)
    }

    private func loadCurrentChapter() async {
        guard let chapter = currentChapter else {
            errorMessage = "沒有可閱讀的章節"
            pages = []
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        if let local = downloadManager.localPageURLs(
            source: comic.source,
            comicID: comic.id,
            chapterID: chapter.id
        ), !local.isEmpty {
            apply(pages: local, offline: true, chapter: chapter)
            return
        }

        if seedChapterID == chapter.id, !seededPages.isEmpty {
            apply(pages: seededPages, offline: seededPages.allSatisfy(\.isFileURL), chapter: chapter)
            return
        }

        do {
            await MangaAPIClient.shared.discover()
            let remote = try await MangaAPIClient.shared.fetchPages(source: comic.source, chapterID: chapter.id)
            if Task.isCancelled { return }
            let urls = remote.compactMap(resolvePageURL)
            if urls.isEmpty {
                errorMessage = "這一話沒有頁面"
                pages = []
                return
            }
            apply(pages: urls, offline: false, chapter: chapter)
        } catch {
            if Task.isCancelled { return }
            errorMessage = error.localizedDescription
            pages = []
        }
    }

    private func apply(pages loaded: [URL], offline: Bool, chapter: MangaChapter) {
        pages = loaded
        isOffline = offline
        let start: Int
        if openAtEnd {
            start = max(loaded.count - 1, 0)
            openAtEnd = false
        } else if !didApplyInitialPage {
            var requested = initialPageIndex
            if requested == 0,
               let bookmark = MangaLibraryStore.shared.bookmark(for: comic),
               let saved = bookmark.savedPage(for: chapter.id) {
                requested = saved
            }
            start = min(max(requested, 0), max(loaded.count - 1, 0))
            didApplyInitialPage = true
        } else if let bookmark = MangaLibraryStore.shared.bookmark(for: comic),
                  let saved = bookmark.savedPage(for: chapter.id) {
            start = min(max(saved, 0), max(loaded.count - 1, 0))
        } else {
            start = 0
        }
        let snapped = mode == .twoPageSpreadRTL ? start - (start % 2) : start
        pageIndex = min(max(snapped, 0), max(loaded.count - 1, 0))
        saveProgress(chapter: chapter, index: pageIndex, total: loaded.count)
        warmupAdjacent()
        sliderScrollToken += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            if self.mode == .verticalWebtoon {
                self.jumpWebtoonToCurrentPage()
            }
        }
        keyboardArmed = true
    }

    private func effectivePageURL(at index: Int) -> URL? {
        guard let base = pages[safe: index] else { return nil }
        guard aiTranslate, !base.isFileURL else { return base }
        let str = base.absoluteString
        if str.contains("/manga/api/img") || str.contains("/manga/api/eh-page") {
            let sep = str.contains("?") ? "&" : "?"
            return URL(string: str + "\(sep)translate=1") ?? base
        }
        return base
    }

    private func resolvePageURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("file://") { return URL(string: trimmed) }
        if trimmed.hasPrefix("/") && !trimmed.hasPrefix("/manga/") {
            return URL(fileURLWithPath: trimmed)
        }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        if let resolved = MangaAPIClient.shared.fullURL(for: trimmed) {
            return resolved
        }
        return URL(string: trimmed)
    }

    private func warmupAdjacent() {
        guard !pages.isEmpty else { return }
        // In Webtoon or Paged mode, aggressively pre-decode the next 10 pages + previous 2 pages into RAM
        let ahead = aiTranslate ? 3 : 10
        let indices = Array(max(0, pageIndex - 2)...min(pages.count - 1, pageIndex + ahead))
        let urls = indices.compactMap { effectivePageURL(at: $0) }.filter { !$0.isFileURL }
        MangaImageMemoryCache.shared.preload(urls: urls)
    }

    private func saveProgress() {
        guard let chapter = currentChapter else { return }
        saveProgress(chapter: chapter, index: pageIndex, total: pages.count)
    }

    private func saveProgress(chapter: MangaChapter, index: Int, total: Int) {
        guard total > 0 else { return }
        MangaLibraryStore.shared.updateProgress(
            for: comic,
            chapterID: chapter.id,
            chapterTitle: chapter.title,
            pageIndex: index,
            totalPages: total
        )
    }

    private var currentChapterDownloaded: Bool {
        guard let chapter = currentChapter else { return false }
        return downloadManager.isDownloaded(source: comic.source, comicID: comic.id, chapterID: chapter.id)
    }

    private var currentDownloadProgress: Double? {
        guard let chapter = currentChapter else { return nil }
        return downloadManager.progress(source: comic.source, comicID: comic.id, chapterID: chapter.id)
    }

    private var statusNote: String? {
        if let chapter = currentChapter,
           let message = downloadManager.errorMessage(source: comic.source, comicID: comic.id, chapterID: chapter.id) {
            return message
        }
        return downloadNote
    }

    private func downloadCurrentChapter() {
        guard let chapter = currentChapter else { return }
        downloadNote = "下載中…"
        downloadManager.download(item: comic, chapter: chapter)
    }
}

private struct WebtoonMetrics: Equatable {
    var offsetY: CGFloat
    var contentHeight: CGFloat
    var viewportHeight: CGFloat
    var insetTop: CGFloat
}

private struct PagedDismissModifier<G: Gesture>: ViewModifier {
    var enabled: Bool
    var gesture: G

    func body(content: Content) -> some View {
        if enabled {
            content.simultaneousGesture(gesture)
        } else {
            content
        }
    }
}

private struct WebtoonPagePreference: PreferenceKey {
    static var defaultValue: [Int: CGFloat] { [:] }
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - Zone 4 · Downloads

struct MangaDownloadsZoneView: View {
    @ObservedObject private var manager = MangaDownloadManager.shared
    @State private var useGrid = true
    @State private var query = ""
    @State private var route: OfflineReaderRoute?
    @State private var pendingDelete: DownloadedChapter?

    private var filtered: [DownloadedChapter] {
        let ordered = manager.downloads.sorted { $0.downloadedAt > $1.downloadedAt }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return ordered }
        return ordered.filter {
            $0.comicTitle.localizedCaseInsensitiveContains(needle)
                || $0.chapterTitle.localizedCaseInsensitiveContains(needle)
                || $0.source.localizedCaseInsensitiveContains(needle)
        }
    }

    private var totalBytes: Int64 {
        manager.downloads.reduce(Int64(0)) { $0 + $1.totalBytes }
    }

    var body: some View {
        Group {
            if manager.downloads.isEmpty && manager.activeDownloads.isEmpty {
                ContentUnavailableView(
                    "離線書倉是空的",
                    systemImage: "arrow.down.circle",
                    description: Text("在漫畫詳情或閱讀器按下載，章節會存進這部 iPad 的 SSD。")
                )
            } else if useGrid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 168, maximum: 220), spacing: 16)], spacing: 16) {
                        ForEach(filtered, id: \.id) { item in
                            downloadCard(item)
                        }
                    }
                    .padding(20)
                }
            } else {
                List {
                    if !manager.activeDownloads.isEmpty {
                        Section("下載中") {
                            ForEach(manager.activeDownloads.keys.sorted(), id: \.self) { key in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(key).font(.caption).lineLimit(1)
                                    ProgressView(value: min(max(manager.activeDownloads[key] ?? 0, 0), 1))
                                }
                            }
                        }
                    }
                    Section("已下載") {
                        ForEach(filtered, id: \.id) { item in
                            downloadRow(item)
                                .contentShape(Rectangle())
                                .onTapGesture { route = OfflineReaderRoute(item) }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        manager.delete(item)
                                    } label: {
                                        Label("刪除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .background(MangaReaderPalette.obsidian)
        .navigationTitle("離線書倉")
        .searchable(text: $query, prompt: "搜尋已下載章節")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text(diskBadge)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(MangaReaderPalette.stroke, lineWidth: 1))
                    .accessibilityLabel("SSD 用量 \(diskBadge)")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    useGrid.toggle()
                } label: {
                    Image(systemName: useGrid ? "list.bullet" : "square.grid.2x2")
                }
                .accessibilityLabel(useGrid ? "切換列表" : "切換網格")
            }
        }
        .fullScreenCover(item: $route) { route in
            ProMangaReaderView(
                comic: MangaItem(
                    id: route.download.comicID,
                    source: route.download.source,
                    title: route.download.comicTitle,
                    subtitle: route.download.chapterTitle,
                    cover: route.download.coverPath ?? "",
                    tags: nil,
                    language: nil
                ),
                chapter: MangaChapter(id: route.download.chapterID, title: route.download.chapterTitle),
                initialPages: manager.localPageURLs(
                    source: route.download.source,
                    comicID: route.download.comicID,
                    chapterID: route.download.chapterID
                ) ?? MangaOfflinePaths.pageURLs(for: route.download),
                initialPageIndex: 0
            )
        }
        .confirmationDialog(
            "刪除離線章節？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("刪除", role: .destructive) {
                if let pendingDelete {
                    manager.delete(pendingDelete)
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDelete.map { "\($0.comicTitle) · \($0.chapterTitle)" } ?? "")
        }
    }

    private var diskBadge: String {
        let size = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        return "SSD \(size) · \(manager.downloads.count) 話"
    }

    private func downloadCard(_ item: DownloadedChapter) -> some View {
        Button {
            route = OfflineReaderRoute(item)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                MangaDownloadCover(url: coverURL(for: item))
                    .frame(height: 230)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(MangaReaderPalette.stroke, lineWidth: 1)
                    )
                Text(item.comicTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(item.chapterTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack {
                    Text(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file))
                    Spacer()
                    Text(item.pageFileNames.count, format: .number)
                    Text("頁")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("開啟閱讀", systemImage: "book") { route = OfflineReaderRoute(item) }
            Button("刪除", systemImage: "trash", role: .destructive) { pendingDelete = item }
        }
    }

    private func downloadRow(_ item: DownloadedChapter) -> some View {
        HStack(spacing: 12) {
            MangaDownloadCover(url: coverURL(for: item))
                .frame(width: 54, height: 74)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.comicTitle).font(.body.weight(.semibold)).lineLimit(1)
                Text(item.chapterTitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text("\(item.source) · \(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file)) · \(item.downloadedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                pendingDelete = item
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("刪除")
        }
        .padding(.vertical, 4)
    }

    private func coverURL(for item: DownloadedChapter) -> URL? {
        if let cover = manager.localCoverURL(for: item) { return cover }
        if let first = manager.localPageURLs(source: item.source, comicID: item.comicID, chapterID: item.chapterID)?.first {
            return first
        }
        guard let raw = item.coverPath, !raw.isEmpty else { return nil }
        if raw.hasPrefix("file://") { return URL(string: raw) }
        if raw.hasPrefix("/") { return URL(fileURLWithPath: raw) }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        let nested = MangaOfflinePaths.folder(source: item.source, comicID: item.comicID, chapterID: item.chapterID)
            .appendingPathComponent(raw)
        if FileManager.default.fileExists(atPath: nested.path) { return nested }
        return MangaAPIClient.shared.fullURL(for: raw)
    }
}

private struct OfflineReaderRoute: Identifiable {
    let id: String
    let download: DownloadedChapter

    init(_ download: DownloadedChapter) {
        self.download = download
        self.id = download.id
    }
}

private struct MangaDownloadCover: View {
    let url: URL?

    var body: some View {
        ZStack {
            MangaReaderPalette.obsidian
            if let url, url.isFileURL, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Image(systemName: "book.closed.fill")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Image(systemName: "book.closed.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .clipped()
    }
}

// MARK: - Zone 5 · Sources, Import/Export Backup & Cookie Browser

@MainActor
struct MangaCookieSite: Identifiable, Hashable {
    let id: String
    let source: String
    let title: String
    let homeURL: URL
    let cookieDomains: [String]

    static var all: [MangaCookieSite] {
        let dynamic = MangaAPIClient.shared.sources.compactMap { src -> MangaCookieSite? in
            guard let url = URL(string: src.domain), let host = url.host else { return nil }
            return MangaCookieSite(
                id: src.id,
                source: src.id,
                title: src.name,
                homeURL: url,
                cookieDomains: [host]
            )
        }
        if !dynamic.isEmpty { return dynamic }
        return [
            MangaCookieSite(
                id: "custom",
                source: "custom",
                title: "自訂圖源網站",
                homeURL: URL(string: "https://example.com")!,
                cookieDomains: ["example.com"]
            )
        ]
    }
}

private enum HubSubTab: String, CaseIterable, Identifiable {
    case backup = "備份與圖源匯入"
    case browser = "瀏覽器與 Cookie"
    var id: String { rawValue }
}

struct CloudflareCookieBrowserView: View {
    @ObservedObject private var api = MangaAPIClient.shared
    @ObservedObject private var library = MangaLibraryStore.shared
    @State private var subTab: HubSubTab = .backup
    @State private var serverInput: String = MangaAPIClient.shared.customServer
    @State private var bundleText: String = ""
    @State private var statusNotice: String?
    @State private var session = MangaCookieBrowserSession()
    @State private var activeSiteID = "custom"
    @State private var address = "https://example.com"
    @State private var banner: CookieSyncBanner?
    @State private var syncing = false

    private var activeSite: MangaCookieSite {
        MangaCookieSite.all.first { $0.id == activeSiteID } ?? MangaCookieSite.all[0]
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("模式", selection: $subTab) {
                ForEach(HubSubTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if subTab == .backup {
                backupAndSourcesView
            } else {
                browserView
            }
        }
        .background(MangaReaderPalette.obsidian)
        .navigationTitle("圖源與備份")
    }

    private var backupAndSourcesView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. Server & MCP Node Card
                VStack(alignment: .leading, spacing: 10) {
                    Label("自架伺服器與 MCP 節點位址", systemImage: "server.rack")
                        .font(.headline)
                    HStack(spacing: 10) {
                        TextField("http://127.0.0.1:8900", text: $serverInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Button("連接") {
                            Task {
                                await api.setCustomServer(serverInput)
                                _ = try? await api.fetchSources()
                                await library.syncWithServer()
                                statusNotice = "已連接伺服器：\(api.statusBadge)"
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MangaReaderPalette.accent)
                    }
                    Text("狀態：\(api.statusBadge) · 已載入圖源：\(api.sources.count) 個 · 書架收藏：\(library.bookmarks.count) 本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(MangaReaderPalette.stroke, lineWidth: 1))

                // 2. Import / Export JSON Bundle Card
                VStack(alignment: .leading, spacing: 12) {
                    Label("匯入 / 匯出書櫃與圖源備份 (JSON / MCP)", systemImage: "arrow.up.arrow.down.square")
                        .font(.headline)
                    Text("本開源版不內建任何第三方網站爬蟲。你可以貼上 JSON 備份或自訂圖源配置一鍵匯入，或將現有書櫃與閱讀進度匯出備份。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Button {
                            let exported = library.exportBundleJSON(includingSources: api.sources)
                            bundleText = exported
                            UIPasteboard.general.string = exported
                            statusNotice = "已匯出 \(library.bookmarks.count) 本書並複製到剪貼簿"
                        } label: {
                            Label("匯出並複製 JSON", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MangaReaderPalette.accent)

                        Button {
                            if let clip = UIPasteboard.general.string, !clip.isEmpty {
                                bundleText = clip
                            }
                            Task {
                                let res = await library.importBundleJSON(bundleText)
                                statusNotice = "成功匯入 \(res.importedBooks) 本漫畫與 \(res.importedFolders) 個分類"
                            }
                        } label: {
                            Label("從剪貼簿 / 下方文字匯入", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    }

                    if let statusNotice {
                        Text(statusNotice)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }

                    TextEditor(text: $bundleText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 220)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(MangaReaderPalette.stroke, lineWidth: 1))
                }
                .padding(16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(MangaReaderPalette.stroke, lineWidth: 1))
            }
            .padding(16)
        }
    }

    private var browserView: some View {
        VStack(spacing: 0) {
            sitePills
            addressBar
            syncButton
            if let banner {
                bannerView(banner)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            MangaWKWebView(webView: session.webView) { url in
                if !url.isEmpty { address = url }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .onAppear {
            if session.webView.url == nil {
                load(activeSite.homeURL)
            }
        }
    }

    private var sitePills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MangaCookieSite.all) { site in
                    Button {
                        activeSiteID = site.id
                        load(site.homeURL)
                    } label: {
                        Text(site.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                activeSiteID == site.id ? MangaReaderPalette.accent.opacity(0.85) : Color.white.opacity(0.06),
                                in: Capsule()
                            )
                            .overlay(Capsule().stroke(MangaReaderPalette.stroke, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            Button { session.webView.goBack() } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel("返回")
            Button { session.webView.goForward() } label: {
                Image(systemName: "chevron.right")
            }
            .accessibilityLabel("前進")
            Button {
                session.webView.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("重新載入")
            TextField("https://", text: $address)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(MangaReaderPalette.stroke, lineWidth: 1)
                )
                .onSubmit { commitAddress() }
            Button("前往") { commitAddress() }
                .buttonStyle(.bordered)
        }
        .font(.body)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var syncButton: some View {
        Button {
            Task { await extractAndSync() }
        } label: {
            HStack(spacing: 8) {
                if syncing {
                    ProgressView().controlSize(.small).tint(.white)
                }
                Text("提取此站 Cookie 並同步破盾 (Sync Cookies to Engine)")
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
        .tint(MangaReaderPalette.accent)
        .disabled(syncing)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func bannerView(_ banner: CookieSyncBanner) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                .foregroundStyle(banner.isError ? .orange : .green)
            Text(banner.message)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                self.banner = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MangaReaderPalette.stroke, lineWidth: 1)
        )
    }

    private func load(_ url: URL) {
        address = url.absoluteString
        session.webView.load(URLRequest(url: url))
    }

    private func commitAddress() {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: withScheme) else { return }
        load(url)
    }

    private func extractAndSync() async {
        let site = activeSite
        syncing = true
        defer { syncing = false }
        let records = await MangaCookieExtractor.allCookies()
        let matched = records.filter { domainMatches($0.domain, siteDomains: site.cookieDomains) }
        var cookies: [String: String] = [:]
        for record in matched where !record.name.isEmpty && !record.value.isEmpty {
            cookies[record.name] = record.value
        }
        let userAgent = await session.userAgent()
        var localSaved = false
        var localError: String?
        do {
            try MangaCookieVaultStore.save(source: site.source, cookies: cookies, userAgent: userAgent)
            localSaved = true
        } catch {
            localError = error.localizedDescription
        }
        var engineError: String?
        do {
            try await MangaAPIClient.shared.syncCookies(
                source: site.source,
                cookies: cookies,
                userAgent: userAgent
            )
        } catch {
            engineError = error.localizedDescription
        }
        banner = CookieSyncBanner(
            message: bannerMessage(
                site: site,
                names: orderedCookieNames(Array(cookies.keys)),
                count: cookies.count,
                localSaved: localSaved,
                localError: localError,
                engineError: engineError
            ),
            isError: cookies.isEmpty || engineError != nil || localError != nil
        )
    }

    private func orderedCookieNames(_ names: [String]) -> [String] {
        let notable = ["cf_clearance", "ipb_member_id", "ipb_pass_hash", "igneous", "ipb_session_id", "sk"]
        return names.sorted { lhs, rhs in
            let leftHit = notable.contains(lhs)
            let rightHit = notable.contains(rhs)
            if leftHit != rightHit { return leftHit }
            return lhs < rhs
        }
    }

    private func bannerMessage(
        site: MangaCookieSite,
        names: [String],
        count: Int,
        localSaved: Bool,
        localError: String?,
        engineError: String?
    ) -> String {
        if count == 0 {
            return "此站未讀到 Cookie。請先在頁面通過 Cloudflare 或登入，再按提取。目標源：\(site.source)"
        }
        let listed = names.joined(separator: ", ")
        var parts = ["已提取 \(count) 個 Cookie：\(listed)"]
        if localSaved {
            parts.append("已存本機")
        } else if let localError {
            parts.append("本機儲存失敗（\(localError)）")
        }
        if let engineError {
            parts.append("引擎同步失敗（\(engineError)）")
        } else {
            parts.append("已同步破盾至 \(site.source)")
        }
        return parts.joined(separator: " · ")
    }

    private func domainMatches(_ cookieDomain: String, siteDomains: [String]) -> Bool {
        let host = cookieDomain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard host.contains(".") else { return false }
        for raw in siteDomains {
            let domain = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if host == domain || host.hasSuffix("." + domain) || domain.hasSuffix("." + host) {
                return true
            }
        }
        return false
    }
}

private struct CookieSyncBanner {
    var message: String
    var isError: Bool
}

private struct MangaCookieRecord: Sendable {
    var name: String
    var value: String
    var domain: String
}

@MainActor
private enum MangaCookieExtractor {
    static func allCookies() async -> [MangaCookieRecord] {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return cookies.map {
            MangaCookieRecord(name: $0.name, value: $0.value, domain: $0.domain)
        }
    }
}

@MainActor
final class MangaCookieBrowserSession {
    let webView: WKWebView

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.isOpaque = false
        view.backgroundColor = UIColor(red: 10.0 / 255.0, green: 12.0 / 255.0, blue: 16.0 / 255.0, alpha: 1)
        view.scrollView.backgroundColor = view.backgroundColor
        webView = view
    }

    func userAgent() async -> String {
        do {
            let value = try await webView.evaluateJavaScript("navigator.userAgent", contentWorld: .page)
            if let text = value as? String, !text.isEmpty { return text }
        } catch {
            // Fall through to the web view's custom / default agent.
        }
        return webView.customUserAgent ?? ""
    }
}

struct MangaWKWebView: UIViewRepresentable {
    let webView: WKWebView
    var onURLChange: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onURLChange: onURLChange)
    }

    func makeUIView(context: Context) -> WKWebView {
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onURLChange = onURLChange
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var onURLChange: (String) -> Void

        init(onURLChange: @escaping (String) -> Void) {
            self.onURLChange = onURLChange
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url?.absoluteString ?? ""
            onURLChange(url)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            let url = webView.url?.absoluteString ?? ""
            if !url.isEmpty { onURLChange(url) }
        }
    }
}

private enum MangaCookieVaultStore {
    static func save(source: String, cookies: [String: String], userAgent: String) throws {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MangaLibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("webview-cookies.json")
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: file),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = existing
        }
        var merged: [String: String] = [:]
        if let entry = root[source] as? [String: Any],
           let stored = entry["cookies"] as? [String: Any] {
            for (key, value) in stored {
                if let text = value as? String { merged[key] = text }
            }
        }
        for (key, value) in cookies {
            merged[key] = value
        }
        root[source] = [
            "cookies": merged,
            "user_agent": userAgent,
            "saved_at": ISO8601DateFormatter().string(from: Date())
        ]
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: file, options: .atomic)
        UserDefaults.standard.set(merged, forKey: "kinfx.manga.cookies.\(source)")
        if !userAgent.isEmpty {
            UserDefaults.standard.set(userAgent, forKey: "kinfx.manga.userAgent.\(source)")
        }
    }
}
