import Combine
import Foundation
import SwiftUI

// MARK: - Chrome

extension Color {
    /// Deep obsidian `#0A0C10`.
    static let obsidian = Color(red: 10.0 / 255.0, green: 12.0 / 255.0, blue: 16.0 / 255.0)
}

enum MangaMotion {
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.86)
}

// MARK: - Errors

enum MangaAPIError: LocalizedError, Sendable {
    case offline
    case badURL
    case http(Int)
    case server(String)
    case decoding
    case emptyPages
    case cancelled

    var errorDescription: String? {
        switch self {
        case .offline:
            return "搵唔到漫畫伺服器"
        case .badURL:
            return "位址唔正確"
        case .http(let code):
            return "伺服器回應 \(code)"
        case .server(let message):
            return message.isEmpty ? "圖源暫時攞唔到" : message
        case .decoding:
            return "回應格式唔對"
        case .emptyPages:
            return "呢話未有頁面"
        case .cancelled:
            return "已取消"
        }
    }
}

// MARK: - Models

struct MangaCategoryMeta: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
}

struct MangaSourceMeta: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var badge: String
    var adult: Bool
    var domain: String
    var hasCookies: Bool
    var cookieCount: Int
    var categories: [MangaCategoryMeta]

    enum CodingKeys: String, CodingKey {
        case id, name, badge, adult, domain, categories
        case hasCookies = "has_cookies"
        case cookieCount = "cookie_count"
    }

    init(
        id: String,
        name: String,
        badge: String,
        adult: Bool,
        domain: String,
        hasCookies: Bool = false,
        cookieCount: Int = 0,
        categories: [MangaCategoryMeta]
    ) {
        self.id = id
        self.name = name
        self.badge = badge
        self.adult = adult
        self.domain = domain
        self.hasCookies = hasCookies
        self.cookieCount = cookieCount
        self.categories = categories
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        badge = try container.decodeIfPresent(String.self, forKey: .badge) ?? ""
        adult = try container.decodeIfPresent(Bool.self, forKey: .adult) ?? false
        domain = try container.decodeIfPresent(String.self, forKey: .domain) ?? ""
        hasCookies = try container.decodeIfPresent(Bool.self, forKey: .hasCookies) ?? false
        cookieCount = try container.decodeIfPresent(Int.self, forKey: .cookieCount) ?? 0
        categories = try container.decodeIfPresent([MangaCategoryMeta].self, forKey: .categories) ?? []
    }
}

struct MangaItem: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var source: String
    var title: String
    var subtitle: String?
    var cover: String
    var tags: [String]?
    var language: String?
    var author: String? = nil
    var authors: [String]? = nil
    var updatedAt: String? = nil
    var status: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, source, title, subtitle, cover, tags, language
        case author, authors, status
        case updatedAt = "updated_at"
    }

    var compositeID: String { "\(source)|\(id)" }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    /// Bracketed circle / author / event / language affixes removed, for cross-source lookup.
    var cleanCoreTitle: String { MangaTitleCleaner.core(from: title) }

    var authorNames: [String] { MangaAuthorList.names(author: author, authors: authors) }

    var looksChinese: Bool { MangaLanguageHint.looksChinese(title: title, subtitle: subtitle, tags: tags, language: language) }
}

struct MangaChapter: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var updatedAt: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, title
        case updatedAt = "updated_at"
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名章節" : trimmed
    }
}

struct MangaSpreadLayout {
    let pageCount: Int
    let firstPageSolo: Bool

    var count: Int {
        guard pageCount > 0 else { return 0 }
        return spread(for: pageCount - 1) + 1
    }

    func spread(for page: Int) -> Int {
        (page + (firstPageSolo ? 1 : 0)) / 2
    }

    func firstPage(in spread: Int) -> Int {
        max(0, spread * 2 - (firstPageSolo ? 1 : 0))
    }
}

struct MangaDetail: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var source: String
    var title: String
    var subtitle: String?
    var cover: String
    var tags: [String]
    var language: String?
    var author: String? = nil
    var authors: [String]? = nil
    var updatedAt: String? = nil
    var status: String? = nil
    var chapters: [MangaChapter]

    enum CodingKeys: String, CodingKey {
        case id, source, title, subtitle, cover, tags, language
        case author, authors, status, chapters
        case updatedAt = "updated_at"
    }

    var compositeID: String { "\(source)|\(id)" }

    var cleanCoreTitle: String { MangaTitleCleaner.core(from: title) }

    var authorNames: [String] { MangaAuthorList.names(author: author, authors: authors) }

    var asItem: MangaItem {
        MangaItem(
            id: id,
            source: source,
            title: title,
            subtitle: subtitle,
            cover: cover,
            tags: tags,
            language: language,
            author: author,
            authors: authors,
            updatedAt: updatedAt,
            status: status
        )
    }
}

enum MangaTitleCleaner {
    private static let pairs: [(Character, Character)] = [
        ("[", "]"),
        ("(", ")"),
        ("【", "】"),
        ("（", "）"),
        ("［", "］")
    ]

    static func core(from raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return raw }
        var changed = true
        var guardCount = 0
        while changed, guardCount < 32 {
            guardCount += 1
            changed = false
            text = trimSeparators(text.trimmingCharacters(in: .whitespacesAndNewlines))
            if let stripped = stripPrefixGroup(text) {
                text = stripped
                changed = true
                continue
            }
            if let stripped = stripSuffixGroup(text) {
                text = stripped
                changed = true
            }
        }
        text = trimSeparators(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if collapsed.isEmpty {
            let fallback = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return fallback.isEmpty ? raw : fallback
        }
        return collapsed
    }

    private static func trimSeparators(_ text: String) -> String {
        let separators = CharacterSet(charactersIn: "-–—|/·:：,，")
        return text.trimmingCharacters(in: separators.union(.whitespacesAndNewlines))
    }

    private static func close(for open: Character) -> Character? {
        pairs.first { $0.0 == open }?.1
    }

    private static func open(for close: Character) -> Character? {
        pairs.first { $0.1 == close }?.0
    }

    private static func stripPrefixGroup(_ text: String) -> String? {
        guard let first = text.first, let closeChar = close(for: first) else { return nil }
        guard let end = matchClose(text, open: first, close: closeChar) else { return nil }
        return String(text[text.index(after: end)...])
    }

    private static func stripSuffixGroup(_ text: String) -> String? {
        guard text.count > 2, let last = text.last, let openChar = open(for: last) else { return nil }
        var depth = 0
        var index = text.endIndex
        while index > text.startIndex {
            index = text.index(before: index)
            let character = text[index]
            if character == last {
                depth += 1
            } else if character == openChar {
                depth -= 1
                if depth == 0 {
                    if index == text.startIndex { return nil }
                    return String(text[..<index])
                }
            }
        }
        return nil
    }

    private static func matchClose(_ text: String, open: Character, close: Character) -> String.Index? {
        var depth = 0
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == open {
                depth += 1
            } else if character == close {
                depth -= 1
                if depth == 0 { return index }
            }
            index = text.index(after: index)
        }
        return nil
    }
}

enum MangaAuthorList {
    static func names(author: String?, authors: [String]?) -> [String] {
        var result: [String] = []
        func append(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            guard !result.contains(where: { $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
            result.append(trimmed)
        }
        authors?.forEach(append)
        if let author { append(author) }
        return result
    }
}

enum MangaLanguageHint {
    private static let markers = [
        "中文", "漢化", "汉化", "中國翻譯", "中国翻译", "中国翻訳",
        "中譯", "中译", "chinese", "zh-tw", "zh-cn", "zh_tw", "zh_cn"
    ]

    static func looksChinese(title: String, subtitle: String?, tags: [String]?, language: String?) -> Bool {
        if let language {
            let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lang == "zh" || lang.hasPrefix("zh-") || lang.hasPrefix("zh_") || lang.contains("chinese") || lang.contains("中文") {
                return true
            }
        }
        let blob = [title, subtitle ?? "", (tags ?? []).joined(separator: " ")].joined(separator: "\n")
        return markers.contains { blob.localizedStandardContains($0) }
    }
}

struct BookmarkedManga: Codable, Identifiable, Hashable, Sendable {
    var item: MangaItem
    var categoryFolder: String
    var addedAt: Date
    var lastReadAt: Date?
    var lastChapterID: String?
    var lastChapterTitle: String?
    var lastPageIndex: Int
    var totalPages: Int
    var chapterProgress: [String: Int]? = nil

    var id: String { item.compositeID }

    func savedPage(for chapterID: String) -> Int? {
        let isLast = lastChapterID == chapterID
        guard let page = chapterProgress?[chapterID] ?? (isLast ? lastPageIndex : nil) else { return nil }
        // Imported indexes must be safe to convert to one-based page numbers.
        let limit = isLast && totalPages > 0 ? totalPages : Int.max
        return min(max(page, 0), limit - 1)
    }

    // Only Continue Reading can associate unchaptered imports with the first chapter.
    func resumePage(for chapterID: String, pageCount: Int) -> Int {
        let index = savedPage(for: chapterID) ?? (lastChapterID == nil ? lastPageIndex : 0)
        return min(max(0, index), max(1, pageCount) - 1)
    }

    var lastPageNumber: Int {
        let page = lastChapterID.flatMap { savedPage(for: $0) } ?? lastPageIndex
        return min(max(0, page), Int.max - 1) + 1
    }

    /// 0-based `lastPageIndex`. Fraction is 0 when the book has never been opened.
    var progressFraction: Double {
        guard totalPages > 0, (lastReadAt != nil || lastChapterID != nil || lastPageIndex > 0) else { return 0 }
        return Double(min(totalPages, lastPageNumber)) / Double(totalPages)
    }
}

struct DownloadedChapter: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var comicID: String
    var source: String
    var comicTitle: String
    var chapterID: String
    var chapterTitle: String
    var coverPath: String?
    var pageFileNames: [String]
    var downloadedAt: Date
    var totalBytes: Int64

    var byteLabel: String {
        let mb = Double(totalBytes) / 1_048_576
        if mb >= 0.1 {
            return String(format: "%.1f MB", mb)
        }
        let kb = max(1, totalBytes / 1024)
        return "\(kb) KB"
    }
}

enum MangaLibrarySort: String, CaseIterable, Identifiable, Codable, Sendable {
    case latestUpdate
    case recentRead
    case recentAdded
    case title
    case source

    var id: String { rawValue }

    var label: String {
        switch self {
        case .latestUpdate: return "最新更新"
        case .recentRead: return "最近閱讀"
        case .recentAdded: return "最新收藏"
        case .title: return "書名"
        case .source: return "圖源"
        }
    }
}

// MARK: - Catalog

@MainActor
enum MangaCatalog {
    /// Clean open-source edition: ships with ZERO built-in scraping sources.
    /// All sources are dynamically registered at runtime via Import/Export JSON or MCP.
    private static var _dynamicSources: [MangaSourceMeta] = []

    static func updateDynamicSources(_ list: [MangaSourceMeta]) {
        _dynamicSources = list
    }

    static var sourceIDs: [String] {
        _dynamicSources.map(\.id)
    }

    static let defaultFolders = [
        "重點收藏",
        "追緊連載",
        "奇幻・冒險",
        "科幻・懸疑",
        "戀愛・校園",
        "輕鬆・日常",
        "已完結經典"
    ]

    static let popularTags = ["奇幻", "冒險", "科幻", "戀愛", "校園", "搞笑", "懸疑", "日常", "熱血", "全彩"]

    static func name(for sourceID: String) -> String {
        if let found = _dynamicSources.first(where: { $0.id == sourceID }) {
            return found.name
        }
        return sourceID
    }

    static func pillTitle(for sourceID: String) -> String {
        name(for: sourceID)
    }

    static func shortBadge(for sourceID: String) -> String {
        if let found = _dynamicSources.first(where: { $0.id == sourceID }) {
            let trimmed = found.badge.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return String(trimmed.prefix(4)) }
            return String(found.name.prefix(4))
        }
        return String(sourceID.prefix(4)).uppercased()
    }

    static func accent(for sourceID: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.55, green: 0.72, blue: 0.95),
            Color(red: 0.45, green: 0.82, blue: 0.78),
            Color(red: 0.95, green: 0.65, blue: 0.35),
            Color(red: 0.78, green: 0.62, blue: 0.92),
            Color(red: 0.55, green: 0.78, blue: 0.55)
        ]
        let hash = abs(sourceID.hashValue)
        return palette[hash % palette.count]
    }

    static func fallbackCategories(for sourceID: String) -> [MangaCategoryMeta] {
        return [
            MangaCategoryMeta(id: "latest", title: "最新更新"),
            MangaCategoryMeta(id: "popular", title: "熱門人氣")
        ]
    }

    static func fallbackSource(_ sourceID: String) -> MangaSourceMeta {
        MangaSourceMeta(
            id: sourceID,
            name: name(for: sourceID),
            badge: "自訂源",
            adult: false,
            domain: "",
            categories: fallbackCategories(for: sourceID)
        )
    }

    static func categories(for sourceID: String, loaded: [MangaSourceMeta]) -> [MangaCategoryMeta] {
        if let match = loaded.first(where: { $0.id == sourceID }), !match.categories.isEmpty {
            return match.categories
        }
        return fallbackCategories(for: sourceID)
    }
}

enum MangaQueryInterpreter {
    struct DirectHit: Equatable, Sendable {
        var source: String
        var id: String
    }

    /// Supports `<source>:<id>` direct lookup (e.g. `demo:101`).
    static func lookup(_ raw: String) -> DirectHit? {
        let compact = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = compact.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, !parts[0].contains(" ") {
            return DirectHit(source: parts[0].lowercased(), id: parts[1])
        }
        return nil
    }
}

// MARK: - URL / JSON / paths

enum MangaURL {
    static func normalizeBase(_ raw: String?) -> URL? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        if !text.contains("://") {
            text = "http://" + text
        }
        while text.count > 1, text.hasSuffix("/") {
            text.removeLast()
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }

    static func join(_ base: URL, _ path: String) -> URL? {
        let raw = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        if raw.hasPrefix("file://") {
            return URL(string: raw)
        }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let relative = URLComponents(string: "/" + raw.drop(while: { $0 == "/" })) else {
            return nil
        }
        let basePath = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = (basePath.isEmpty ? "" : "/" + basePath) + relative.percentEncodedPath
        components.percentEncodedFragment = relative.percentEncodedFragment
        if let extraQuery = relative.percentEncodedQuery, !extraQuery.isEmpty {
            if let existing = components.percentEncodedQuery, !existing.isEmpty {
                components.percentEncodedQuery = existing + "&" + extraQuery
            } else {
                components.percentEncodedQuery = extraQuery
            }
        }
        return components.url
    }

    static func endpoint(_ base: URL, path: String, query: [URLQueryItem] = []) -> URL? {
        guard let joined = join(base, path),
              var components = URLComponents(url: joined, resolvingAgainstBaseURL: false)
        else { return nil }
        if !query.isEmpty {
            components.queryItems = query
        }
        return components.url
    }

    static func nodeLabel(for url: URL) -> String {
        switch (url.host ?? "").lowercased() {
        case "127.0.0.1", "localhost", "::1": return "本機節點"
        default:
            let host = url.host ?? ""
            return host.isEmpty ? "自訂節點" : host
        }
    }
}

enum MangaJSON {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: seconds)
            }
            if let seconds = try? container.decode(Int.self) {
                return Date(timeIntervalSince1970: TimeInterval(seconds))
            }
            let text = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: text) {
                return date
            }
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: text)
        }
        return try decoder.decode(type, from: data)
    }
}

enum MangaPaths {
    static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    static var libraryDirectory: URL {
        documentsDirectory.appendingPathComponent("MangaLibrary", isDirectory: true)
    }

    static var downloadsDirectory: URL {
        documentsDirectory.appendingPathComponent("MangaDownloads", isDirectory: true)
    }

    static var downloadIndexFile: URL {
        downloadsDirectory.appendingPathComponent("manifest.json")
    }

    static func ensure(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}

enum MangaDisk {
    static func writeAtomic(_ data: Data, to url: URL) throws {
        let fm = FileManager()
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func read(_ url: URL) -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? Data(contentsOf: url)
    }
}

// MARK: - HTTP

private struct MangaOKEnvelope: Decodable {
    var ok: Bool
    var error: String?
}

private struct MangaSourcesEnvelope: Decodable {
    var ok: Bool
    var sources: [MangaSourceMeta]
    var error: String?

    enum CodingKeys: String, CodingKey { case ok, sources, error }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        sources = try container.decodeIfPresent([MangaSourceMeta].self, forKey: .sources) ?? []
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }
}

private struct MangaListEnvelope: Decodable {
    var ok: Bool
    var items: [MangaItem]
    var error: String?

    enum CodingKeys: String, CodingKey { case ok, items, error }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        items = try container.decodeIfPresent([MangaItem].self, forKey: .items) ?? []
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }
}

private struct MangaDetailEnvelope: Decodable {
    var ok: Bool
    var detail: MangaDetail?
    var error: String?
}

private struct MangaPagesEnvelope: Decodable {
    var ok: Bool
    var pages: [String]
    var error: String?

    enum CodingKeys: String, CodingKey { case ok, pages, error }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        pages = try container.decodeIfPresent([String].self, forKey: .pages) ?? []
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }
}

private struct MangaCookieEnvelope: Decodable {
    var ok: Bool
    var cookieCount: Int?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case ok, error
        case cookieCount = "cookie_count"
    }
}

private struct MangaCookieBody: Encodable {
    var source: String
    var cookies: [String: String]
    var userAgent: String

    enum CodingKeys: String, CodingKey {
        case source, cookies
        case userAgent = "user_agent"
    }
}

struct MangaPageJob: Sendable {
    var index: Int
    var remote: URL
    var destination: URL
}

struct MangaSavedPage: Sendable {
    var index: Int
    var fileName: String
    var bytes: Int64
}

enum MangaHTTP {
    static let probeTimeout: TimeInterval = 1.5

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 90
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    static func probe(_ base: URL) async -> Bool {
        guard let url = MangaURL.endpoint(base, path: "/manga/api/sources") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = probeTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return false
            }
            return try JSONDecoder().decode(MangaOKEnvelope.self, from: data).ok
        } catch {
            return false
        }
    }

    /// Parallel probes. The earliest candidate that answers wins.
    static func firstHealthy(_ candidates: [URL]) async -> URL? {
        await withTaskGroup(of: (Int, URL)?.self) { group in
            for (index, url) in candidates.enumerated() {
                group.addTask {
                    let ok = await probe(url)
                    return ok ? (index, url) : nil
                }
            }
            var best: (Int, URL)?
            for await hit in group {
                guard let hit else { continue }
                if let current = best {
                    if hit.0 < current.0 { best = hit }
                } else {
                    best = hit
                }
            }
            return best?.1
        }
    }

    static func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MangaAPIError.http(-1)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MangaAPIError.http(http.statusCode)
        }
        return data
    }

    static func get(base: URL, path: String, query: [URLQueryItem]) async throws -> Data {
        guard let url = MangaURL.endpoint(base, path: path, query: query) else {
            throw MangaAPIError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await data(for: request)
    }

    static func list(base: URL, source: String, category: String, page: Int, query: String) async throws -> [MangaItem] {
        let data = try await get(
            base: base,
            path: "/manga/api/list",
            query: [
                URLQueryItem(name: "source", value: source),
                URLQueryItem(name: "category", value: category),
                URLQueryItem(name: "page", value: String(max(1, page))),
                URLQueryItem(name: "q", value: query)
            ]
        )
        let envelope = try decode(MangaListEnvelope.self, from: data)
        guard envelope.ok else {
            throw MangaAPIError.server(envelope.error ?? "圖源搜尋失敗")
        }
        return envelope.items
    }

    static func searchAll(base: URL, sources: [String], query: String) async throws -> [MangaItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sources.isEmpty else { return [] }
        let buckets: [(Int, [MangaItem], Bool)] = await withTaskGroup(of: (Int, [MangaItem], Bool).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    do {
                        let items = try await list(
                            base: base,
                            source: source,
                            category: "latest",
                            page: 1,
                            query: trimmed
                        )
                        return (index, items, false)
                    } catch {
                        return (index, [], true)
                    }
                }
            }
            var collected: [(Int, [MangaItem], Bool)] = []
            for await bucket in group {
                collected.append(bucket)
            }
            return collected
        }
        let ordered = buckets.sorted { $0.0 < $1.0 }
        let failed = ordered.filter(\.2).count
        let merged = roundRobin(ordered.map(\.1))
        if merged.isEmpty, failed == sources.count {
            throw MangaAPIError.server("五大源都搜尋失敗")
        }
        return merged
    }

    static func roundRobin(_ groups: [[MangaItem]]) -> [MangaItem] {
        var result: [MangaItem] = []
        var seen = Set<String>()
        var index = 0
        var remaining = true
        while remaining {
            remaining = false
            for group in groups where index < group.count {
                remaining = true
                let item = group[index]
                if seen.insert(item.compositeID).inserted {
                    result.append(item)
                }
            }
            index += 1
        }
        return result
    }

    static func downloadAll(
        _ jobs: [MangaPageJob],
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> [MangaSavedPage] {
        guard !jobs.isEmpty else { return [] }
        let total = jobs.count
        var saved: [MangaSavedPage] = []
        try await withThrowingTaskGroup(of: MangaSavedPage.self) { group in
            var next = 0
            let width = min(4, jobs.count)
            while next < width {
                let job = jobs[next]
                group.addTask {
                    try await fetchAndSave(job)
                }
                next += 1
            }
            for try await page in group {
                try Task.checkCancellation()
                saved.append(page)
                onProgress(Double(saved.count) / Double(total))
                if next < jobs.count {
                    let job = jobs[next]
                    next += 1
                    group.addTask {
                        try await fetchAndSave(job)
                    }
                }
            }
        }
        return saved.sorted { $0.index < $1.index }
    }

    static func fetchAndSave(_ job: MangaPageJob) async throws -> MangaSavedPage {
        var lastError: Error = MangaAPIError.http(-1)
        for attempt in 0..<2 {
            try Task.checkCancellation()
            do {
                var request = URLRequest(url: job.remote)
                request.timeoutInterval = 40
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count > 32 else {
                    throw MangaAPIError.http((response as? HTTPURLResponse)?.statusCode ?? -1)
                }
                let fm = FileManager()
                try fm.createDirectory(at: job.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: job.destination, options: .atomic)
                return MangaSavedPage(index: job.index, fileName: job.destination.lastPathComponent, bytes: Int64(data.count))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 280_000_000)
                }
            }
        }
        throw lastError
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MangaAPIError.decoding
        }
    }
}

// MARK: - API client

@MainActor
final class MangaAPIClient: ObservableObject {
    static let shared = MangaAPIClient()

    static let builtInServers: [URL] = [
        "http://127.0.0.1:8900"
    ].compactMap(URL.init(string:))

    @AppStorage("kinfx.manga.customServer") var customServer: String = ""

    @Published private(set) var baseURL: URL = MangaAPIClient.builtInServers[0]
    @Published private(set) var isOnline = false
    @Published private(set) var isDiscovering = false
    @Published private(set) var nodeLabel = "搜尋中"
    @Published private(set) var sources: [MangaSourceMeta] = []
    @Published private(set) var lastError: String?

    private var discoverTask: Task<Void, Never>?
    private let findServer: @MainActor ([URL]) async -> URL?

    private convenience init() {
        self.init { await MangaHTTP.firstHealthy($0) }
        Task { await self.discover() }
    }

    init(findServer: @escaping @MainActor ([URL]) async -> URL?) {
        self.findServer = findServer
    }

    var statusBadge: String {
        if isDiscovering, !isOnline { return "搜尋節點…" }
        if isOnline { return "\(nodeLabel) · 線上" }
        return "離線"
    }

    func discover() async {
        await discover(force: false)
    }

    func discover(force: Bool) async {
        // If a shared probe fails, all of its waiters can join one retry.
        var waitedForProbe = false
        while let discoverTask {
            await discoverTask.value
            if !force, waitedForProbe { return }
            waitedForProbe = true
        }
        if !force, isOnline || Task.isCancelled { return }
        let task = Task { @MainActor in
            await self.probeAll()
            self.discoverTask = nil
        }
        discoverTask = task
        await task.value
    }

    func fullURL(for relativePath: String?) -> URL? {
        guard let relativePath else { return nil }
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("file://") || trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        return MangaURL.join(baseURL, trimmed)
    }

    @discardableResult
    func fetchSources() async throws -> [MangaSourceMeta] {
        let base = try await requireBase()
        let data = try await MangaHTTP.get(base: base, path: "/manga/api/sources", query: [])
        guard base == baseURL else { throw CancellationError() }
        let envelope = try MangaHTTP.decode(MangaSourcesEnvelope.self, from: data)
        guard envelope.ok else {
            throw MangaAPIError.server(envelope.error ?? "攞唔到圖源")
        }
        sources = envelope.sources
        MangaCatalog.updateDynamicSources(envelope.sources)
        return envelope.sources
    }

    func fetchList(source: String, category: String, page: Int, query: String) async throws -> [MangaItem] {
        let base = try await requireBase()
        let cat = category.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await MangaHTTP.list(
            base: base,
            source: source,
            category: cat.isEmpty ? "latest" : cat,
            page: max(1, page),
            query: query.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    func fetchDetail(source: String, id: String) async throws -> MangaDetail {
        let base = try await requireBase()
        let data = try await MangaHTTP.get(
            base: base,
            path: "/manga/api/detail",
            query: [
                URLQueryItem(name: "source", value: source),
                URLQueryItem(name: "id", value: id)
            ]
        )
        let envelope = try MangaHTTP.decode(MangaDetailEnvelope.self, from: data)
        guard envelope.ok, var detail = envelope.detail else {
            throw MangaAPIError.server(envelope.error ?? "攞唔到詳情")
        }
        if detail.chapters.isEmpty {
            detail.chapters = [MangaChapter(id: detail.id, title: "全本閱讀", updatedAt: detail.updatedAt)]
        }
        return detail
    }

    func fetchPages(source: String, chapterID: String) async throws -> [URL] {
        let base = try await requireBase()
        let data = try await MangaHTTP.get(
            base: base,
            path: "/manga/api/pages",
            query: [
                URLQueryItem(name: "source", value: source),
                URLQueryItem(name: "chapter_id", value: chapterID)
            ]
        )
        let envelope = try MangaHTTP.decode(MangaPagesEnvelope.self, from: data)
        guard envelope.ok else {
            throw MangaAPIError.server(envelope.error ?? "攞唔到頁面")
        }
        return try envelope.pages.map { path in
            guard let url = MangaURL.join(base, path), !url.isFileURL else { throw MangaAPIError.badURL }
            return url
        }
    }

    @discardableResult
    func syncCookies(source: String, cookies: [String: String], userAgent: String) async throws -> Int {
        let base = try await requireBase()
        guard let url = MangaURL.endpoint(base, path: "/manga/api/cookies") else {
            throw MangaAPIError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(
            MangaCookieBody(source: source, cookies: cookies, userAgent: userAgent)
        )
        let data = try await MangaHTTP.data(for: request)
        let envelope = try MangaHTTP.decode(MangaCookieEnvelope.self, from: data)
        guard envelope.ok else {
            throw MangaAPIError.server(envelope.error ?? "Cookie 同步失敗")
        }
        _ = try? await fetchSources()
        return envelope.cookieCount ?? cookies.count
    }

    func searchAllSources(query: String) async throws -> [MangaItem] {
        let base = try await requireBase()
        if sources.isEmpty { try await fetchSources() }
        guard base == baseURL else { throw CancellationError() }
        return try await MangaHTTP.searchAll(base: base, sources: MangaCatalog.sourceIDs, query: query)
    }

    func setCustomServer(_ raw: String) async {
        customServer = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        await discover(force: true)
    }

    private func requireBase() async throws -> URL {
        await discover()
        guard isOnline else {
            lastError = MangaAPIError.offline.errorDescription
            throw MangaAPIError.offline
        }
        return baseURL
    }

    private func probeAll() async {
        isDiscovering = true
        defer { isDiscovering = false }
        var candidates: [URL] = []
        if let custom = MangaURL.normalizeBase(customServer) {
            candidates.append(custom)
        }
        for url in Self.builtInServers where !candidates.contains(where: { $0.absoluteString == url.absoluteString }) {
            candidates.append(url)
        }
        if let winner = await findServer(candidates) {
            if baseURL != winner {
                sources = []
                MangaCatalog.updateDynamicSources([])
            }
            baseURL = winner
            isOnline = true
            nodeLabel = MangaURL.nodeLabel(for: winner)
            lastError = nil
        } else {
            isOnline = false
            nodeLabel = "離線"
            lastError = MangaAPIError.offline.errorDescription
        }
    }
}

// MARK: - Search history

@MainActor
final class MangaSearchHistoryStore: ObservableObject {
    static let shared = MangaSearchHistoryStore()
    static let limit = 12

    @AppStorage("kinfx.manga.recentSearches") private var recentSearchesRaw: String = "[]"
    @Published private(set) var recentSearches: [String] = []

    private init() {
        recentSearches = Self.decode(recentSearchesRaw)
    }

    func addRecentSearch(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var next = recentSearches.filter { $0.localizedCaseInsensitiveCompare(trimmed) != .orderedSame }
        next.insert(trimmed, at: 0)
        if next.count > Self.limit {
            next = Array(next.prefix(Self.limit))
        }
        recentSearches = next
        recentSearchesRaw = Self.encode(next)
    }

    func removeRecentSearch(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        recentSearches.removeAll { $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        recentSearchesRaw = Self.encode(recentSearches)
    }

    func clearRecentSearches() {
        recentSearches = []
        recentSearchesRaw = "[]"
    }

    private static func decode(_ raw: String) -> [String] {
        guard let data = raw.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return values.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func encode(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values),
              let text = String(data: data, encoding: .utf8)
        else { return "[]" }
        return text
    }
}

// MARK: - Library

@MainActor
final class MangaLibraryStore: ObservableObject {
    static let shared = MangaLibraryStore(directory: MangaPaths.libraryDirectory, api: .shared)

    @Published private(set) var bookmarks: [BookmarkedManga] = []
    @Published private(set) var folders: [String] = MangaCatalog.defaultFolders
    @Published private(set) var lastError: String?
    // A write to a previous server cannot authorize a read from a new one.
    private struct LibraryRevision: Equatable {
        let number: Int
        let server: URL
    }

    private var revisionNumber = 0
    private var libraryRevision: LibraryRevision {
        LibraryRevision(number: revisionNumber, server: api.baseURL)
    }
    private var pendingSync: (revision: LibraryRevision, task: Task<Bool, Never>)?
    private let api: MangaAPIClient
    private let send: @MainActor (URLRequest) async throws -> (Data, URLResponse)
    private let bookmarksFile: URL
    private let foldersFile: URL

    init(
        directory: URL,
        api: MangaAPIClient,
        send: @escaping @MainActor (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }
    ) {
        self.api = api
        self.send = send
        bookmarksFile = directory.appendingPathComponent("bookmarks.json")
        foldersFile = directory.appendingPathComponent("folders.json")
        MangaPaths.ensure(directory)
        load()
    }

    func bookmark(for item: MangaItem) -> BookmarkedManga? {
        bookmarks.first { $0.item.compositeID == item.compositeID }
    }

    func bookmark(forCompositeID id: String) -> BookmarkedManga? {
        bookmarks.first { $0.id == id }
    }

    func isBookmarked(_ item: MangaItem) -> Bool {
        if bookmark(for: item) != nil { return true }
        let core = item.cleanCoreTitle.replacingOccurrences(of: " ", with: "").lowercased()
        guard core.count >= 2 else { return false }
        return bookmarks.contains {
            $0.item.cleanCoreTitle.replacingOccurrences(of: " ", with: "").lowercased() == core
        }
    }

    func bookmarkedFolder(for item: MangaItem) -> String? {
        if let b = bookmark(for: item) { return b.categoryFolder }
        let core = item.cleanCoreTitle.replacingOccurrences(of: " ", with: "").lowercased()
        guard core.count >= 2 else { return nil }
        return bookmarks.first {
            $0.item.cleanCoreTitle.replacingOccurrences(of: " ", with: "").lowercased() == core
        }?.categoryFolder
    }

    func addBookmark(_ item: MangaItem, folder: String) {
        let folderName = resolvedFolder(folder)
        if let index = bookmarks.firstIndex(where: { $0.item.compositeID == item.compositeID }) {
            var merged = item
            if merged.updatedAt == nil || merged.updatedAt?.isEmpty == true {
                merged.updatedAt = bookmarks[index].item.updatedAt
            }
            if merged.subtitle == nil || merged.subtitle?.isEmpty == true || merged.subtitle?.hasPrefix("共 ") == true {
                if let oldSub = bookmarks[index].item.subtitle, !oldSub.isEmpty {
                    merged.subtitle = oldSub
                }
            }
            bookmarks[index].item = merged
            bookmarks[index].categoryFolder = folderName
        } else {
            bookmarks.insert(
                BookmarkedManga(
                    item: item,
                    categoryFolder: folderName,
                    addedAt: Date(),
                    lastReadAt: nil,
                    lastChapterID: nil,
                    lastChapterTitle: nil,
                    lastPageIndex: 0,
                    totalPages: 0
                ),
                at: 0
            )
        }
        persistBookmarks()
    }

    func removeBookmark(_ item: MangaItem) {
        bookmarks.removeAll { $0.item.compositeID == item.compositeID }
        persistBookmarks()
    }

    func move(_ item: MangaItem, to folder: String) {
        guard let index = bookmarks.firstIndex(where: { $0.item.compositeID == item.compositeID }) else {
            addBookmark(item, folder: folder)
            return
        }
        bookmarks[index].categoryFolder = resolvedFolder(folder)
        persistBookmarks()
    }

    @discardableResult
    func addFolder(_ name: String) -> Bool {
        let trimmed = sanitizeFolder(name)
        guard !trimmed.isEmpty else {
            lastError = "分類名唔可以空白"
            return false
        }
        guard trimmed != "全部" else {
            lastError = "「全部」係保留名稱"
            return false
        }
        guard !folders.contains(trimmed) else {
            lastError = "呢個分類已經存在"
            return false
        }
        folders.append(trimmed)
        lastError = nil
        persistFolders()
        return true
    }

    func removeFolder(_ name: String) {
        guard folders.contains(name) else { return }
        let fallback = folders.first { $0 != name } ?? MangaCatalog.defaultFolders[0]
        folders.removeAll { $0 == name }
        if folders.isEmpty {
            folders = MangaCatalog.defaultFolders
        }
        for index in bookmarks.indices where bookmarks[index].categoryFolder == name {
            bookmarks[index].categoryFolder = fallback
        }
        persistFolders()
        persistBookmarks()
    }

    @discardableResult
    func renameFolder(from oldName: String, to newName: String) -> Bool {
        guard let index = folders.firstIndex(of: oldName) else {
            lastError = "搵唔到呢個分類"
            return false
        }
        let renamed = sanitizeFolder(newName)
        guard !renamed.isEmpty else {
            lastError = "分類名唔可以空白"
            return false
        }
        guard renamed != "全部" else {
            lastError = "「全部」係保留名稱"
            return false
        }
        if renamed == oldName {
            lastError = nil
            return true
        }
        guard !folders.contains(renamed) else {
            lastError = "呢個分類已經存在"
            return false
        }
        folders[index] = renamed
        var moved = false
        for bookmarkIndex in bookmarks.indices where bookmarks[bookmarkIndex].categoryFolder == oldName {
            bookmarks[bookmarkIndex].categoryFolder = renamed
            moved = true
        }
        lastError = nil
        persistFolders()
        if moved { persistBookmarks() }
        return true
    }

    /// `direction < 0` moves the folder left (toward the start). `direction > 0` moves it right.
    func moveFolder(from name: String, direction: Int) {
        guard direction != 0, let index = folders.firstIndex(of: name) else { return }
        let step = direction < 0 ? -1 : 1
        let target = index + step
        guard folders.indices.contains(target) else { return }
        folders.swapAt(index, target)
        persistFolders()
    }

    func batchMove(items: [MangaItem], to folder: String) {
        let ids = Set(items.map(\.compositeID))
        guard !ids.isEmpty else { return }
        let folderName = resolvedFolder(folder)
        var changed = false
        for index in bookmarks.indices where ids.contains(bookmarks[index].item.compositeID) {
            if bookmarks[index].categoryFolder != folderName {
                bookmarks[index].categoryFolder = folderName
                changed = true
            }
        }
        if changed { persistBookmarks() }
    }

    func batchRemove(items: [MangaItem]) {
        let ids = Set(items.map(\.compositeID))
        guard !ids.isEmpty else { return }
        let before = bookmarks.count
        bookmarks.removeAll { ids.contains($0.id) }
        if bookmarks.count != before { persistBookmarks() }
    }

    /// `pageIndex` is 0-based. Creates a bookmark in「追緊連載」if the book is not on the shelf yet.
    func updateProgress(
        for item: MangaItem,
        chapterID: String,
        chapterTitle: String,
        pageIndex: Int,
        totalPages: Int
    ) {
        let now = Date()
        let safeTotal = max(0, totalPages)
        let safeIndex = min(max(0, pageIndex), max(0, safeTotal - 1))
        if let index = bookmarks.firstIndex(where: { $0.item.compositeID == item.compositeID }) {
            // Offline reader entries only carry a title and local cover filename.
            var merged = bookmarks[index].item
            let shortDt = (merged.updatedAt ?? "").count >= 10 ? String((merged.updatedAt ?? "").dropFirst(5)).replacingOccurrences(of: "-", with: "/") : ""
            merged.subtitle = shortDt.isEmpty ? "讀到 \(chapterTitle) (P.\(safeIndex + 1))" : "讀到 \(chapterTitle) (P.\(safeIndex + 1)) · \(shortDt)"
            bookmarks[index].item = merged
            bookmarks[index].lastReadAt = now
            bookmarks[index].lastChapterID = chapterID
            bookmarks[index].lastChapterTitle = chapterTitle
            bookmarks[index].lastPageIndex = safeIndex
            bookmarks[index].totalPages = safeTotal
            var cp = bookmarks[index].chapterProgress ?? [:]
            cp[chapterID] = safeIndex
            bookmarks[index].chapterProgress = cp
        } else {
            let folder = folders.contains("追緊連載") ? "追緊連載" : (folders.first ?? MangaCatalog.defaultFolders[0])
            bookmarks.insert(
                BookmarkedManga(
                    item: item,
                    categoryFolder: folder,
                    addedAt: now,
                    lastReadAt: now,
                    lastChapterID: chapterID,
                    lastChapterTitle: chapterTitle,
                    lastPageIndex: safeIndex,
                    totalPages: safeTotal,
                    chapterProgress: [chapterID: safeIndex]
                ),
                at: 0
            )
        }
        persistBookmarks()
    }

    func bookmarks(in folder: String?, matching query: String, sort: MangaLibrarySort) -> [BookmarkedManga] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = bookmarks.filter { bookmark in
            let folderOK = folder == nil || folder?.isEmpty == true || bookmark.categoryFolder == folder
            guard folderOK else { return false }
            guard !needle.isEmpty else { return true }
            let tags = (bookmark.item.tags ?? []).joined(separator: " ")
            let authors = bookmark.item.authorNames.joined(separator: " ")
            let haystack = [
                bookmark.item.title,
                bookmark.item.subtitle ?? "",
                bookmark.item.source,
                MangaCatalog.name(for: bookmark.item.source),
                bookmark.categoryFolder,
                bookmark.item.author ?? "",
                authors,
                bookmark.item.status ?? "",
                tags
            ].joined(separator: "\n")
            return haystack.localizedStandardContains(needle)
        }
        return filtered.sorted { lhs, rhs in
            switch sort {
            case .latestUpdate:
                let left = Self.canonicalDateKey(lhs.item.updatedAt)
                let right = Self.canonicalDateKey(rhs.item.updatedAt)
                if left != right { return left > right }
                let lrLeft = lhs.lastReadAt ?? .distantPast
                let lrRight = rhs.lastReadAt ?? .distantPast
                if lrLeft != lrRight { return lrLeft > lrRight }
                return lhs.addedAt > rhs.addedAt
            case .recentRead:
                let left = lhs.lastReadAt ?? .distantPast
                let right = rhs.lastReadAt ?? .distantPast
                if left != right { return left > right }
                return lhs.addedAt > rhs.addedAt
            case .recentAdded:
                return lhs.addedAt > rhs.addedAt
            case .title:
                let order = lhs.item.displayTitle.localizedStandardCompare(rhs.item.displayTitle)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.addedAt > rhs.addedAt
            case .source:
                let left = MangaCatalog.name(for: lhs.item.source)
                let right = MangaCatalog.name(for: rhs.item.source)
                let order = left.localizedStandardCompare(right)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.item.displayTitle.localizedStandardCompare(rhs.item.displayTitle) == .orderedAscending
            }
        }
    }

    private static func canonicalDateKey(_ raw: String?) -> String {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return ""
        }
        // Only treat YYYY-MM-DD / YYYY/MM/DD digits as sortable website update dates
        let normalized = s.replacingOccurrences(of: "/", with: "-")
        let prefix = String(normalized.prefix(10))
        if prefix.count == 10, prefix.first?.isNumber == true {
            return prefix
        }
        return ""
    }

    private func load() {
        if let data = MangaDisk.read(foldersFile),
           let stored = try? MangaJSON.decode([String].self, from: data) {
            folders = normalizeFolders(stored)
        } else {
            folders = MangaCatalog.defaultFolders
            persistFolders()
        }
        if let data = MangaDisk.read(bookmarksFile),
           let stored = try? MangaJSON.decode([BookmarkedManga].self, from: data) {
            bookmarks = stored
        } else {
            bookmarks = []
        }
    }

    private func normalizeFolders(_ stored: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for name in stored {
            let trimmed = sanitizeFolder(name)
            guard !trimmed.isEmpty, trimmed != "全部", seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result.isEmpty ? MangaCatalog.defaultFolders : result
    }

    private func resolvedFolder(_ name: String) -> String {
        let trimmed = sanitizeFolder(name)
        if folders.contains(trimmed) { return trimmed }
        if MangaCatalog.defaultFolders.contains(trimmed) {
            if !folders.contains(trimmed) {
                folders.append(trimmed)
                persistFolders()
            }
            return trimmed
        }
        return folders.first ?? MangaCatalog.defaultFolders[0]
    }

    private func sanitizeFolder(_ name: String) -> String {
        let scalars = name.unicodeScalars.filter { scalar in
            !(scalar.value >= 0x1F1E6 && scalar.value <= 0x1F1FF)
                && !(scalar.value >= 0x1F300 && scalar.value <= 0x1FAFF)
                && !(scalar.value >= 0x2600 && scalar.value <= 0x27BF)
                && scalar.value != 0xFE0F
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func persistBookmarks() {
        revisionNumber += 1
        do {
            let data = try MangaJSON.encode(bookmarks)
            try MangaDisk.writeAtomic(data, to: bookmarksFile)
            lastError = nil
        } catch {
            lastError = "書架儲存失敗"
        }
        Task { await syncWithServer() }
    }

    private func persistFolders() {
        revisionNumber += 1
        do {
            let data = try MangaJSON.encode(folders)
            try MangaDisk.writeAtomic(data, to: foldersFile)
        } catch {
            lastError = "分類儲存失敗"
        }
        Task { await syncWithServer() }
    }

    private struct ServerLibraryPayload: Codable {
        var ok: Bool?
        var refreshed: Int?
        var folders: [String]?
        var bookmarks: [BookmarkedManga]?
    }

    private struct SyncRequestPayload: Encodable {
        var folders: [String]
        var bookmarks: [BookmarkedManga]
    }

    func syncWithServer() async {
        _ = await syncSnapshot()
    }

    // Only a successful sync of the current snapshot authorizes a server-side
    // refresh or organize. Share the in-flight write when the shelf is unchanged.
    private func syncSnapshot() async -> LibraryRevision? {
        await api.discover()
        guard !Task.isCancelled else { return nil }
        if let pendingSync, pendingSync.revision == libraryRevision {
            return await pendingSync.task.value ? pendingSync.revision : nil
        }
        guard let url = api.fullURL(for: "/manga/api/library/sync") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? MangaJSON.encode(SyncRequestPayload(folders: folders, bookmarks: bookmarks)) else { return nil }
        req.httpBody = body
        revisionNumber += 1
        let revision = libraryRevision
        let task = Task { @MainActor in
            await self.applyLibraryResponse(for: req, revision: revision) != nil
        }
        pendingSync = (revision, task)
        let success = await task.value
        if pendingSync?.revision == revision { pendingSync = nil }
        return success ? revision : nil
    }

    private func applyLibraryResponse(for req: URLRequest, revision: LibraryRevision) async -> Int? {
        guard revision == libraryRevision, !Task.isCancelled,
              let (data, resp) = try? await send(req),
              revision == libraryRevision, !Task.isCancelled,
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let decoded = try? MangaJSON.decode(ServerLibraryPayload.self, from: data),
              decoded.ok != false else { return nil }
        if let srvFolders = decoded.folders, !srvFolders.isEmpty {
            folders = normalizeFolders(srvFolders)
            if let fData = try? MangaJSON.encode(folders) {
                try? MangaDisk.writeAtomic(fData, to: foldersFile)
            }
        }
        if let srvBookmarks = decoded.bookmarks {
            bookmarks = srvBookmarks
            if let bData = try? MangaJSON.encode(bookmarks) {
                try? MangaDisk.writeAtomic(bData, to: bookmarksFile)
            }
        }
        return decoded.refreshed ?? 0
    }

    func autoOrganizeViaServer() async {
        guard let synced = await syncSnapshot(), synced == libraryRevision,
              let url = api.fullURL(for: "/manga/api/library/organize") else { return }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["auto_classify": true])
        revisionNumber += 1
        _ = await applyLibraryResponse(for: req, revision: libraryRevision)
    }

    @discardableResult
    func refreshLiveUpdates(folder: String? = nil, hall: String = "all", limit: Int = 48) async -> Int {
        guard let synced = await syncSnapshot(), synced == libraryRevision,
              let url = api.fullURL(for: "/manga/api/library/refresh-updates") else { return 0 }
        var req = URLRequest(url: url, timeoutInterval: 45)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "folder": folder ?? "",
            "hall": hall,
            "limit": limit
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        revisionNumber += 1
        return await applyLibraryResponse(for: req, revision: libraryRevision) ?? 0
    }

    // MARK: - Portable Backup Bundle Import / Export (.json)

    struct PortableBackupBundle: Codable {
        var version: Int = 1
        var exportedAt: String
        var folders: [String]
        var bookmarks: [BookmarkedManga]
        var customSources: [MangaSourceMeta]?
    }

    func exportBundleJSON(includingSources: [MangaSourceMeta] = []) -> String {
        let iso = ISO8601DateFormatter().string(from: Date())
        let bundle = PortableBackupBundle(
            version: 1,
            exportedAt: iso,
            folders: folders,
            bookmarks: bookmarks,
            customSources: includingSources.isEmpty ? nil : includingSources
        )
        guard let data = try? MangaJSON.encode(bundle),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    @discardableResult
    func importBundleJSON(_ rawJSON: String) async -> (importedBooks: Int, importedFolders: Int) {
        guard let data = rawJSON.data(using: .utf8) else { return (0, 0) }
        if let bundle = try? MangaJSON.decode(PortableBackupBundle.self, from: data) {
            for f in bundle.folders {
                _ = addFolder(f)
            }
            var added = 0
            for bm in bundle.bookmarks {
                if !bookmarks.contains(where: { $0.item.compositeID == bm.item.compositeID }) {
                    bookmarks.append(bm)
                    added += 1
                }
            }
            persistFolders()
            persistBookmarks()
            return (added, bundle.folders.count)
        } else if let directBookmarks = try? MangaJSON.decode([BookmarkedManga].self, from: data) {
            var added = 0
            for bm in directBookmarks {
                if !bookmarks.contains(where: { $0.item.compositeID == bm.item.compositeID }) {
                    bookmarks.append(bm)
                    added += 1
                }
            }
            persistBookmarks()
            return (added, 0)
        }
        return (0, 0)
    }
}

// MARK: - Downloads

@MainActor
final class MangaDownloadManager: ObservableObject {
    static let shared = MangaDownloadManager()

    @Published private(set) var downloads: [DownloadedChapter] = []
    @Published private(set) var activeDownloads: [String: Double] = [:]
    @Published private(set) var downloadErrors: [String: String] = [:]
    @Published private(set) var lastError: String?

    private var jobs: [String: Task<Void, Never>] = [:]
    private var generations: [String: UUID] = [:]
    private var directories: [String: URL] = [:]

    private init() {
        reloadFromDisk()
        sweepPartials()
    }

    static func storageKey(source: String, comicID: String, chapterID: String) -> String {
        [source, comicID, chapterID].map {
            $0.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "|", with: "%7C")
        }.joined(separator: "|")
    }

    func isDownloaded(source: String, comicID: String, chapterID: String) -> Bool {
        localPageURLs(source: source, comicID: comicID, chapterID: chapterID) != nil
    }

    func progress(source: String, comicID: String, chapterID: String) -> Double? {
        activeDownloads[Self.storageKey(source: source, comicID: comicID, chapterID: chapterID)]
    }

    func errorMessage(source: String, comicID: String, chapterID: String) -> String? {
        downloadErrors[Self.storageKey(source: source, comicID: comicID, chapterID: chapterID)]
    }

    func chapter(source: String, comicID: String, chapterID: String) -> DownloadedChapter? {
        let key = Self.storageKey(source: source, comicID: comicID, chapterID: chapterID)
        return downloads.first { $0.id == key }
    }

    /// File URLs for a fully downloaded chapter. Nil means the reader must use the network.
    func localPageURLs(source: String, comicID: String, chapterID: String) -> [URL]? {
        guard let record = chapter(source: source, comicID: comicID, chapterID: chapterID),
              let folder = directories[record.id],
              !record.pageFileNames.isEmpty
        else { return nil }
        var urls: [URL] = []
        for name in record.pageFileNames {
            guard let url = localFile(name, in: folder) else { return nil }
            urls.append(url)
        }
        return urls
    }

    func localCoverURL(for record: DownloadedChapter) -> URL? {
        guard let coverPath = record.coverPath, let folder = directories[record.id] else { return nil }
        return localFile(coverPath, in: folder)
    }

    private func localFile(_ name: String, in folder: URL) -> URL? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        let url = folder.appendingPathComponent(name)
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
        return url
    }

    func download(item: MangaItem, chapter: MangaChapter) {
        let key = Self.storageKey(source: item.source, comicID: item.id, chapterID: chapter.id)
        guard jobs[key] == nil else { return }
        downloadErrors[key] = nil
        let generation = UUID()
        generations[key] = generation
        activeDownloads[key] = 0
        jobs[key] = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.performDownload(item: item, chapter: chapter, key: key, generation: generation)
            } catch is CancellationError {
                self.finishJob(key: key, generation: generation, error: nil)
            } catch {
                self.finishJob(key: key, generation: generation, error: error.localizedDescription)
            }
        }
    }

    func cancel(source: String, comicID: String, chapterID: String) {
        let key = Self.storageKey(source: source, comicID: comicID, chapterID: chapterID)
        jobs[key]?.cancel()
        jobs[key] = nil
        generations[key] = nil
        activeDownloads[key] = nil
    }

    func delete(source: String, comicID: String, chapterID: String) {
        cancel(source: source, comicID: comicID, chapterID: chapterID)
        let key = Self.storageKey(source: source, comicID: comicID, chapterID: chapterID)
        downloadErrors[key] = nil
        if let folder = directories.removeValue(forKey: key) {
            try? FileManager.default.removeItem(at: folder)
        }
        downloads.removeAll { $0.id == key }
        persistIndex()
    }

    func delete(_ chapter: DownloadedChapter) {
        delete(source: chapter.source, comicID: chapter.comicID, chapterID: chapter.chapterID)
    }

    private func performDownload(item: MangaItem, chapter: MangaChapter, key: String, generation: UUID) async throws {
        let pages = try await MangaAPIClient.shared.fetchPages(source: item.source, chapterID: chapter.id)
        try Task.checkCancellation()
        guard !pages.isEmpty else { throw MangaAPIError.emptyPages }
        let tempDir = MangaPaths.downloadsDirectory.appendingPathComponent(generation.uuidString + ".partial", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let jobsToRun = pages.enumerated().map { index, url in
            MangaPageJob(
                index: index,
                remote: url,
                destination: tempDir.appendingPathComponent(String(format: "%04d.jpg", index + 1))
            )
        }
        let saved = try await MangaHTTP.downloadAll(jobsToRun) { fraction in
            let token = generation
            let storageKey = key
            Task { @MainActor in
                guard MangaDownloadManager.shared.generations[storageKey] == token else { return }
                MangaDownloadManager.shared.activeDownloads[storageKey] = fraction
            }
        }
        try Task.checkCancellation()
        guard generations[key] == generation else { throw CancellationError() }
        guard saved.count == pages.count else {
            throw MangaAPIError.server("有頁面下載失敗")
        }

        var coverFile: String?
        if let coverURL = MangaAPIClient.shared.fullURL(for: item.cover) {
            let coverJob = MangaPageJob(
                index: -1,
                remote: coverURL,
                destination: tempDir.appendingPathComponent("cover.jpg")
            )
            if let cover = try? await MangaHTTP.fetchAndSave(coverJob) {
                coverFile = cover.fileName
            }
        }

        try Task.checkCancellation()
        guard generations[key] == generation else { throw CancellationError() }
        let record = DownloadedChapter(
            id: key,
            comicID: item.id,
            source: item.source,
            comicTitle: item.title,
            chapterID: chapter.id,
            chapterTitle: chapter.title,
            coverPath: coverFile,
            pageFileNames: saved.map(\.fileName),
            downloadedAt: Date(),
            totalBytes: saved.reduce(0) { $0 + $1.bytes }
        )
        let manifest = try MangaJSON.encode(record)
        try MangaDisk.writeAtomic(manifest, to: tempDir.appendingPathComponent("manifest.json"))
        let finalDir = directories[key] ?? MangaPaths.downloadsDirectory.appendingPathComponent(generation.uuidString, isDirectory: true)
        if fm.fileExists(atPath: finalDir.path) {
            _ = try fm.replaceItemAt(finalDir, withItemAt: tempDir)
        } else {
            try fm.moveItem(at: tempDir, to: finalDir)
        }
        directories[key] = finalDir
        if let index = downloads.firstIndex(where: { $0.id == key }) {
            downloads[index] = record
        } else {
            downloads.insert(record, at: 0)
        }
        activeDownloads[key] = nil
        downloadErrors[key] = nil
        jobs[key] = nil
        generations[key] = nil
        lastError = nil
        persistIndex()
    }

    private func finishJob(key: String, generation: UUID, error: String?) {
        guard generations[key] == generation else { return }
        jobs[key] = nil
        generations[key] = nil
        activeDownloads[key] = nil
        if let error {
            downloadErrors[key] = error
            lastError = error
        }
    }

    private func reloadFromDisk() {
        MangaPaths.ensure(MangaPaths.downloadsDirectory)
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: MangaPaths.downloadsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            downloads = []
            return
        }
        var found: [String: DownloadedChapter] = [:]
        for url in urls {
            guard let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  info.isDirectory == true, info.isSymbolicLink != true,
                  !url.lastPathComponent.hasSuffix(".partial") else { continue }
            let manifest = url.appendingPathComponent("manifest.json")
            guard let data = MangaDisk.read(manifest),
                  var record = try? MangaJSON.decode(DownloadedChapter.self, from: data)
            else { continue }
            // Use the manifest's actual parent, including for pre-UUID download folders.
            record.id = Self.storageKey(source: record.source, comicID: record.comicID, chapterID: record.chapterID)
            if let existing = found[record.id], existing.downloadedAt >= record.downloadedAt { continue }
            directories[record.id] = url
            found[record.id] = record
        }
        downloads = found.values.sorted { $0.downloadedAt > $1.downloadedAt }
        persistIndex()
    }

    private func sweepPartials() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: MangaPaths.downloadsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for url in urls where url.lastPathComponent.hasSuffix(".partial") {
            try? fm.removeItem(at: url)
        }
    }

    private func persistIndex() {
        do {
            let data = try MangaJSON.encode(downloads)
            try MangaDisk.writeAtomic(data, to: MangaPaths.downloadIndexFile)
        } catch {
            lastError = "離線清單儲存失敗"
        }
    }
}
