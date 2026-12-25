// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Manga files the user keeps in the app's own folders: "On My iPhone/iPad" and iCloud Drive.
///
/// A folder is a series, and each CBZ/ZIP file or folder of images in it is a chapter. An archive
/// next to the series folders, or images straight inside one, make a series with one chapter.
/// Anything nested deeper is ignored. The folders are read as if they were one; when both hold the
/// same path, the first folder's file is used.
///
/// A series and a chapter are identified by their path inside the folder, so the same file has the
/// same identity in either folder and on every device. Files are only read here, except for
/// `importItems`, which adds copies and never replaces anything.
public actor LocalLibrary {
    public enum Failure: Error, Equatable {
        /// The file or folder is no longer there.
        case missing
        case noPages
        /// iCloud Drive has the file, but this device could not get it.
        case notDownloaded
    }

    public struct ImportResult: Equatable, Sendable {
        public var added = 0
        /// Already there under the same name, and left alone.
        public var skipped = 0
        public var failed = 0
        /// The series the files went to, when there is just one.
        public var series: String?

        public init() {}
    }

    /// The address of a series' cover, understood only by `writeCover`.
    public static let coverScheme = "shukan-local"

    private let folders: @Sendable () async -> [URL]
    /// The archive read last, so turning pages does not read its directory again.
    private var opened: (file: URL, stamp: String, archive: ZipArchive)?

    /// - Parameter folders: the folders to read, in order of preference. Imports go to the first.
    public init(folders: @escaping @Sendable () async -> [URL]) {
        self.folders = folders
    }

    // MARK: - Series and chapters

    /// Where iOS puts files other apps send. They are waiting to be imported, so not a series.
    public static let inbox = "Inbox"

    /// Every series, by title.
    public func series() async -> [Manga] {
        var byPath: [String: String] = [:]
        for root in await folders() {
            for item in Self.contents(of: root) where byPath[item.name] == nil && item.name != Self.inbox {
                if item.isArchive {
                    byPath[item.name] = Self.stem(item.name)
                } else if item.isFolder, Self.contents(of: item.url).contains(where: Self.isChapter) {
                    byPath[item.name] = item.name
                }
            }
        }
        var result: [Manga] = []
        for (path, title) in byPath {
            result.append(Manga(url: path, title: title, thumbnailUrl: await coverURL(series: path)))
        }
        return result.sorted { Self.inOrder($0.title, $1.title) }
    }

    /// One series as its files are now, newest chapter first like every source.
    public func update(_ manga: Manga) async throws -> MangaUpdate {
        let chapters = await chapterFiles(series: manga.url)
        guard !chapters.isEmpty else { throw Failure.missing }
        var manga = manga
        manga.title = Self.isArchive(manga.url) ? Self.stem(manga.url) : manga.url
        manga.thumbnailUrl = await coverURL(series: manga.url)
        manga.initialized = true
        return MangaUpdate(manga: manga, chapters: chapters.reversed().map { path, item in
            Chapter(url: path, name: item.isArchive ? Self.stem(item.name) : item.name)
        })
    }

    /// A chapter's pages in reading order. Each page's `url` is its file's path in the chapter.
    public func pages(chapter path: String) async throws -> [Page] {
        let file = try await file(at: path)
        let names: [String]
        if file.isArchive {
            let images = try await archive(at: file.url).entries.filter { Self.isImagePath($0.path) }
            // Say so at once when no page can be opened, rather than on every page.
            if let obstacle = images.first?.obstacle, images.allSatisfy({ $0.obstacle != nil }) { throw obstacle }
            names = images.map(\.path)
        } else {
            names = Self.contents(of: file.url).filter(\.isImage).map(\.name)
        }
        guard !names.isEmpty else { throw Failure.noPages }
        return names.sorted(by: Self.inOrder).enumerated().map { Page(index: $0.offset, url: $0.element) }
    }

    public func writePage(_ page: Page, chapter path: String, to destination: URL) async throws {
        let file = try await file(at: path)
        if file.isArchive {
            let archive = try await archive(at: file.url)
            guard let entry = archive.entries.first(where: { $0.path == page.url }) else { throw Failure.missing }
            try await Self.extract(entry, from: archive, to: destination)
        } else {
            guard let image = Self.contents(of: file.url).first(where: { $0.isImage && $0.name == page.url })
            else { throw Failure.missing }
            let source = try await Self.download(image)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    // MARK: - Covers

    /// Writes the cover a series' `thumbnailUrl` names: `cover.jpg` (or another image called cover)
    /// in its folder, or else the first page of its first readable chapter. A chapter still in iCloud is not
    /// downloaded just for this.
    public func writeCover(_ url: URL, to destination: URL) async throws {
        guard url.scheme == Self.coverScheme,
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "series" })?.value else { throw Failure.missing }
        if let cover = await coverFile(series: path) {
            let source = try await Self.download(cover)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: source, to: destination)
            return
        }
        // A chapter that cannot be read leaves the cover to the next one.
        var failure: any Error = Failure.missing
        for chapter in await chapterFiles(series: path).prefix(5) {
            do {
                guard chapter.item.isDownloaded else { throw Failure.notDownloaded }
                guard let page = try await pages(chapter: chapter.path).first else { throw Failure.noPages }
                return try await writePage(page, chapter: chapter.path, to: destination)
            } catch {
                failure = error
            }
        }
        throw failure
    }

    /// Carries the cover file's size and date, so a replaced file gets a new address.
    private func coverURL(series path: String) async -> String? {
        let cover = await coverFile(series: path)
        let first = await chapterFiles(series: path).first?.item
        guard let item = cover ?? first else { return nil }
        var parts = URLComponents()
        parts.scheme = Self.coverScheme
        parts.host = "cover"
        parts.queryItems = [URLQueryItem(name: "series", value: path),
                            URLQueryItem(name: "version", value: "\(item.name) \(item.stamp)")]
        return parts.string
    }

    private func coverFile(series path: String) async -> Item? {
        for root in await folders() {
            guard let folder = Self.item(at: path, in: root), folder.isFolder else { continue }
            let cover = Self.contents(of: folder.url).first {
                $0.isImage && Self.stem($0.name).caseInsensitiveCompare("cover") == .orderedSame
            }
            if let cover { return cover }
        }
        return nil
    }

    // MARK: - Import

    /// The series folders files can be added to.
    public func seriesFolders() async -> [String] {
        var names = Set<String>()
        for root in await folders() {
            for item in Self.contents(of: root) where item.isFolder && item.name != Self.inbox { names.insert(item.name) }
        }
        return names.sorted(by: Self.inOrder)
    }

    /// Copies archives into the series folder `series` (made if needed), and each folder in as a
    /// series of its own, without the files in it that are not manga. Something already there under
    /// the same name is skipped, never replaced, and a copy that fails leaves nothing behind.
    public func importItems(_ items: [URL], series: String) async throws -> ImportResult {
        guard let root = await folders().first else { throw Failure.missing }
        var result = ImportResult()
        var touched = Set<String>()
        for source in items {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let isFolder = (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            let name = Self.normalized(source.lastPathComponent)
            guard isFolder || Self.isArchive(name) else { result.failed += 1; continue }
            let folder = Self.folderName(series)
            guard isFolder || !folder.isEmpty else { result.failed += 1; continue }
            let path = isFolder ? name : "\(folder)/\(name)"
            touched.insert(isFolder ? name : folder)
            guard await exists(path) == false else { result.skipped += 1; continue }
            do {
                try await Self.copy(source, to: root.appending(path: path), in: root)
                result.added += 1
            } catch {
                result.failed += 1
            }
        }
        result.series = touched.count == 1 ? touched.first : nil
        return result
    }

    /// The path inside the folders of a file that is already in one of them (not in the inbox).
    public func path(of file: URL) async -> String? {
        let target = Self.normalized(file.resolvingSymlinksInPath().path)
        for root in await folders() {
            let prefix = Self.normalized(root.resolvingSymlinksInPath().path) + "/"
            if target.hasPrefix(prefix), !target.hasPrefix(prefix + Self.inbox + "/") {
                return String(target.dropFirst(prefix.count))
            }
        }
        return nil
    }

    /// `text` as a folder name that is safe, visible and not nested.
    public static func folderName(_ text: String) -> String {
        let cleaned = text.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }
        let trimmed = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "." }
        return normalized(String(trimmed.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A series name for some chapter files: what their names share, without a trailing chapter or
    /// volume marker. "Example v01.cbz" and "Example v02.cbz" give "Example".
    public static func suggestedSeries(for names: [String]) -> String {
        let stems = names.map(stem)
        guard var common = stems.first else { return "" }
        for other in stems.dropFirst() { common = common.commonPrefix(with: other, options: .caseInsensitive) }
        let marker = /(?i)[\s\-_#.,(\[]*\b(?:vol(?:ume)?|v|ch(?:apter)?|c|ep(?:isode)?|part)?[\s._#]*\d*(?:\.\d+)?[\s\-_#.,(\[]*$/
        let trimmed = common.replacing(marker, with: "")
        return folderName(trimmed.isEmpty ? (stems.first ?? "") : String(trimmed))
    }

    private func exists(_ path: String) async -> Bool {
        for root in await folders() where Self.item(at: path, in: root) != nil { return true }
        return false
    }

    @concurrent private static func copy(_ source: URL, to destination: URL, in root: URL) async throws {
        let files = FileManager.default
        // Copied under a hidden name first, so a half-finished copy never shows up as a chapter.
        let partial = root.appending(path: ".import-\(UUID().uuidString)")
        defer { try? files.removeItem(at: partial) }
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Coordinated, so a file from iCloud Drive or another provider is downloaded first.
        var coordination: NSError?
        var copying: Result<Void, any Error> = .failure(Failure.missing)
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordination) { url in
            copying = Result {
                guard (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else {
                    return try files.copyItem(at: url, to: partial)
                }
                let chapters = contents(of: url).filter { isChapter($0) || $0.isImage }
                guard chapters.contains(where: isChapter) else { throw Failure.noPages }
                try files.createDirectory(at: partial, withIntermediateDirectories: true)
                for chapter in chapters {
                    // Reading one still in iCloud downloads it.
                    let source = chapter.url.deletingLastPathComponent().appending(path: chapter.name)
                    try files.copyItem(at: source, to: partial.appending(path: chapter.name))
                }
            }
        }
        if let coordination { throw coordination }
        try copying.get()
        try files.moveItem(at: partial, to: destination)
    }

    // MARK: - Files

    struct Item {
        let url: URL
        /// Without the wrapping of a file iCloud has not downloaded, and in one Unicode form.
        let name: String
        let isFolder: Bool
        let isDownloaded: Bool
        let stamp: String

        var isArchive: Bool { !isFolder && LocalLibrary.isArchive(name) }
        var isImage: Bool { !isFolder && LocalLibrary.isImagePath(name) }
    }

    /// The chapters of a series, first to last.
    private func chapterFiles(series path: String) async -> [(path: String, item: Item)] {
        var found: [String: Item] = [:]
        for root in await folders() {
            guard let item = Self.item(at: path, in: root) else { continue }
            if item.isArchive {
                if found[path] == nil { found[path] = item }
                continue
            }
            guard item.isFolder else { continue }
            let contents = Self.contents(of: item.url)
            for chapter in contents where chapter.isArchive
                || (chapter.isFolder && Self.contents(of: chapter.url).contains(where: \.isImage)) {
                let chapterPath = "\(path)/\(chapter.name)"
                if found[chapterPath] == nil { found[chapterPath] = chapter }
            }
            // Images straight in the folder are a chapter named after it. A lone cover is not.
            if found[path] == nil, contents.contains(where: Self.isPage) { found[path] = item }
        }
        return found.map { (path: $0.key, item: $0.value) }.sorted { Self.inOrder($0.path, $1.path) }
    }

    private static func isChapter(_ item: Item) -> Bool {
        item.isArchive || isPage(item) || (item.isFolder && contents(of: item.url).contains(where: \.isImage))
    }

    private static func isPage(_ item: Item) -> Bool {
        item.isImage && stem(item.name).caseInsensitiveCompare("cover") != .orderedSame
    }

    private func file(at path: String) async throws -> Item {
        for root in await folders() {
            if let item = Self.item(at: path, in: root), item.isFolder || item.isArchive {
                guard item.isArchive, !item.isDownloaded else { return item }
                guard let file = Self.item(try await Self.download(item)) else { throw Failure.missing }
                return file
            }
        }
        throw Failure.missing
    }

    private func archive(at file: URL) async throws -> ZipArchive {
        let stamp = Self.stamp(of: file)
        if let opened, opened.file == file, opened.stamp == stamp { return opened.archive }
        let archive = try ZipArchive(url: file)
        opened = (file, stamp, archive)
        return archive
    }

    @concurrent private static func extract(_ entry: ZipArchive.Entry, from archive: ZipArchive, to destination: URL) async throws {
        try archive.extract(entry, to: destination)
    }

    private static func contents(of folder: URL) -> [Item] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: itemKeys)) ?? []
        return urls.compactMap(item).sorted { inOrder($0.name, $1.name) }
    }

    private static let itemKeys: [URLResourceKey] = [
        .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
    ]

    /// The item at a relative path of at most two parts, or nil. A path that tries to leave the
    /// folder finds nothing.
    private static func item(at path: String, in root: URL) -> Item? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { return nil }
        let url = root.appending(path: path)
        if FileManager.default.fileExists(atPath: url.path) { return item(url) }
        let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: placeholder.path) ? item(placeholder) : nil
    }

    private static func item(_ url: URL) -> Item? {
        var name = url.lastPathComponent
        // An iCloud file that is not on this device can be a hidden placeholder: ".name.cbz.icloud".
        let isPlaceholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
        if isPlaceholder { name = String(name.dropFirst().dropLast(7)) }
        guard !name.hasPrefix("."), !name.isEmpty else { return nil }
        let values = try? url.resourceValues(forKeys: Set(itemKeys))
        let inCloud = isPlaceholder || (values?.isUbiquitousItem == true
            && values?.ubiquitousItemDownloadingStatus == .notDownloaded)
        return Item(url: url, name: normalized(name), isFolder: !isPlaceholder && values?.isDirectory == true,
                    isDownloaded: !inCloud, stamp: stamp(values))
    }

    private static func stamp(of file: URL) -> String {
        var file = file
        file.removeAllCachedResourceValues()
        return stamp(try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]))
    }

    private static func stamp(_ values: URLResourceValues?) -> String {
        "\(values?.fileSize ?? 0)-\(Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0))"
    }

    /// Gets an iCloud Drive file onto this device, waiting for as long as it keeps downloading, and
    /// returns where it is.
    private static func download(_ item: Item) async throws -> URL {
        guard !item.isDownloaded else { return item.url }
        do { try FileManager.default.startDownloadingUbiquitousItem(at: item.url) } catch { throw Failure.notDownloaded }
        var idle = 0
        while true {
            try await Task.sleep(for: .milliseconds(300))
            var url = item.url.deletingLastPathComponent().appending(path: item.name)
            url.removeAllCachedResourceValues()
            let values = try? url.resourceValues(forKeys: [
                .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey, .ubiquitousItemDownloadingErrorKey,
            ])
            if let status = values?.ubiquitousItemDownloadingStatus, status != .notDownloaded { return url }
            if values?.ubiquitousItemDownloadingError != nil { throw Failure.notDownloaded }
            idle = values?.ubiquitousItemIsDownloading == true ? 0 : idle + 1
            // Offline, iCloud neither starts nor reports an error.
            if idle > 50 { throw Failure.notDownloaded }
        }
    }

    // MARK: - Names

    static func isArchive(_ name: String) -> Bool {
        ["cbz", "zip"].contains((name as NSString).pathExtension.lowercased())
    }

    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "gif", "avif", "heic", "heif", "jxl", "bmp", "tif", "tiff",
    ]

    /// An image that is a page: not hidden, and not the copy of its metadata macOS adds to a ZIP.
    static func isImagePath(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
            && path.split(separator: "/").allSatisfy { !$0.hasPrefix(".") && $0 != "__MACOSX" }
    }

    static func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }

    /// The same name can be stored in two Unicode forms; identities always use one.
    private static func normalized(_ text: String) -> String { text.precomposedStringWithCanonicalMapping }

    /// Counts numbers, so page 2 comes before page 10, folder by folder. The same on every device,
    /// whatever its language.
    static func inOrder(_ first: String, _ second: String) -> Bool {
        let firstParts = first.split(separator: "/"), secondParts = second.split(separator: "/")
        for (a, b) in zip(firstParts, secondParts) where a != b {
            let order = String(a).compare(String(b), options: [.numeric, .caseInsensitive, .widthInsensitive],
                                          range: nil, locale: Locale(identifier: "en_US_POSIX"))
            return order == .orderedSame ? a < b : order == .orderedAscending
        }
        return firstParts.count < secondParts.count
    }
}
