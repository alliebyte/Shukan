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
/// same identity in either folder and on every device. Files are changed only by `importItems`,
/// which adds copies and never replaces anything, and by the edits the user asks for in
/// LocalLibraryEditing.swift.
public actor LocalLibrary {
    public enum Failure: Error, Equatable {
        /// The file or folder is no longer there.
        case missing
        case noPages
        /// iCloud Drive has the file, but this device could not get it.
        case notDownloaded
        /// There is already something under that name.
        case nameTaken
        case invalidName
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

    let folders: @Sendable () async -> [URL]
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
        let roots = await folders()
        for root in roots {
            for item in Self.contents(of: root) where byPath[item.name] == nil && item.name != Self.inbox {
                if item.isArchive {
                    byPath[item.name] = Self.stem(item.name)
                } else if item.isFolder, Self.contents(of: item.url).contains(where: Self.isChapter) {
                    byPath[item.name] = item.name
                }
            }
        }
        let result = byPath.map { path, title in
            autoreleasepool { Manga(url: path, title: title, thumbnailUrl: Self.coverURL(series: path, in: roots)) }
        }
        return Self.sorted(result, by: \.title)
    }

    /// One series as its files are now, newest chapter first like every source.
    public func update(_ manga: Manga) async throws -> MangaUpdate {
        let roots = await folders()
        let chapters = Self.chapterFiles(series: manga.url, in: roots)
        guard !chapters.isEmpty else { throw Failure.missing }
        var manga = manga
        let isFolder = chapters.first?.path != manga.url || chapters.first?.item.isFolder == true
        manga.title = isFolder ? manga.url : Self.stem(manga.url)
        manga.thumbnailUrl = Self.coverURL(series: manga.url, in: roots)
        // Details still in iCloud do not keep the chapters from showing.
        let info = (try? await Self.info(series: manga.url, in: roots)) ?? LocalSeriesInfo()
        manga.author = info.author
        manga.artist = info.artist
        manga.description = info.description
        manga.genres = info.genres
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
            // A series folder's cover is not one of its pages; a chapter folder's may be.
            let isSeries = !path.contains("/")
            names = Self.contents(of: file.url).filter { isSeries ? Self.isPage($0) : $0.isImage }.map(\.name)
        }
        guard !names.isEmpty else { throw Failure.noPages }
        return Self.sorted(names, by: \.self).enumerated().map { Page(index: $0.offset, url: $0.element) }
    }

    public func writePage(_ page: Page, chapter path: String, to destination: URL) async throws {
        let file = try await file(at: path)
        if file.isArchive {
            let archive = try await archive(at: file.url)
            guard let entry = archive.entries.first(where: { $0.path == page.url }) else { throw Failure.missing }
            try await Self.extract(entry, from: archive, to: destination)
        } else {
            guard let image = Self.image(named: page.url, in: file.url) else { throw Failure.missing }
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
        let roots = await folders()
        if let cover = Self.coverFile(series: path, in: roots) {
            let source = try await Self.download(cover)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: source, to: destination)
            return
        }
        // A chapter that cannot be read leaves the cover to the next one.
        var failure: any Error = Failure.missing
        for chapter in Self.chapterFiles(series: path, in: roots).prefix(5) {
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
    private static func coverURL(series path: String, in roots: [URL]) -> String? {
        guard let item = coverFile(series: path, in: roots) ?? firstChapterFile(series: path, in: roots) else { return nil }
        var parts = URLComponents()
        parts.scheme = coverScheme
        parts.host = "cover"
        parts.queryItems = [URLQueryItem(name: "series", value: path),
                            URLQueryItem(name: "version", value: "\(item.name) \(item.stamp)")]
        return parts.string
    }

    private static func coverFile(series path: String, in roots: [URL]) -> Item? {
        for root in roots {
            guard let folder = item(at: path, in: root), folder.isFolder else { continue }
            let covers = contents(of: folder.url).filter { $0.isImage && !isPage($0) }
            if let cover = covers.min(by: { inOrder($0.name, $1.name) }) { return cover }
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
        return Self.sorted(Array(names), by: \.self)
    }

    /// Copies archives into the series folder `series` (made if needed), and each folder in as a
    /// series of its own, without the files in it that are not manga. Something already there under
    /// the same name is skipped, never replaced, and a copy that fails leaves nothing behind.
    public func importItems(_ items: [URL], series: String, now: Date = .now) async throws -> ImportResult {
        guard let root = await folders().first else { throw Failure.missing }
        Self.removeLeftovers(in: root, now: now)
        var result = ImportResult()
        var touched = Set<String>()
        for source in items {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let isFolder = (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            var name = Self.normalized(source.lastPathComponent)
            if isFolder { name = Self.visible(name) }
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
        let trimmed = String(cleaned).drop { $0 == "." || $0.isWhitespace }
        return visible(normalized(String(trimmed.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private static func visible(_ folder: String) -> String {
        folder.caseInsensitiveCompare(inbox) == .orderedSame ? "\(folder) 2" : folder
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

    func exists(_ path: String) async -> Bool {
        for root in await folders() where Self.item(at: path, in: root) != nil { return true }
        return false
    }

    private static let partialPrefix = ".import-"

    /// Copies the app was ended during. A newer one may still be running, on another device too.
    private static func removeLeftovers(in root: URL, now: Date) {
        // Not the modification date, which a copy takes from its original.
        for url in urls(in: root) where url.lastPathComponent.hasPrefix(partialPrefix) {
            guard let changed = try? url.resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate,
                  now.timeIntervalSince(changed) > 3600 else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    @concurrent private static func copy(_ source: URL, to destination: URL, in root: URL) async throws {
        let files = FileManager.default
        // Copied under a hidden name first, so a half-finished copy never shows up as a chapter.
        let partial = root.appending(path: partialPrefix + UUID().uuidString)
        defer { try? files.removeItem(at: partial) }
        // Coordinated, so a file from iCloud Drive or another provider is downloaded first.
        var coordination: NSError?
        var copying: Result<Void, any Error> = .failure(Failure.missing)
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordination) { url in
            copying = Result {
                guard (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else {
                    return try files.copyItem(at: url, to: partial)
                }
                let chapters = contents(of: url).filter { isChapter($0) || $0.isImage || $0.name == detailsFile }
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
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: partial, to: destination)
    }

    // MARK: - Files

    struct Item {
        let url: URL
        /// Without the wrapping of a file iCloud has not downloaded, and in one Unicode form.
        let name: String
        let isFolder: Bool
        let isPlaceholder: Bool
        let stamp: String

        /// Asked only when it matters: for a whole folder it would take longer than listing it.
        var isDownloaded: Bool {
            guard !isPlaceholder else { return false }
            let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
            return values?.isUbiquitousItem != true || values?.ubiquitousItemDownloadingStatus != .notDownloaded
        }

        var isArchive: Bool { !isFolder && LocalLibrary.isArchive(name) }
        var isImage: Bool { !isFolder && LocalLibrary.isImagePath(name) }
    }

    /// The chapters of a series, first to last.
    static func chapterFiles(series path: String, in roots: [URL]) -> [(path: String, item: Item)] {
        var found: [String: Item] = [:]
        for root in roots {
            guard let item = item(at: path, in: root) else { continue }
            if item.isArchive {
                if found[path] == nil { found[path] = item }
                continue
            }
            guard item.isFolder else { continue }
            let contents = contents(of: item.url)
            for chapter in contents where chapter.isArchive || (chapter.isFolder && hasImage(chapter.url)) {
                let chapterPath = "\(path)/\(chapter.name)"
                if found[chapterPath] == nil { found[chapterPath] = chapter }
            }
            // Images straight in the folder are a chapter named after it. A lone cover is not.
            if found[path] == nil, contents.contains(where: isPage) { found[path] = item }
        }
        return sorted(found.map { (path: $0.key, item: $0.value) }, by: \.path)
    }

    /// The first of `chapterFiles`, without looking inside the folders of those after it.
    private static func firstChapterFile(series path: String, in roots: [URL]) -> Item? {
        let series = roots.compactMap { item(at: path, in: $0) }
            .map { (item: $0, contents: $0.isFolder ? contents(of: $0.url) : []) }
        if let whole = series.first(where: { $0.item.isArchive || $0.contents.contains(where: isPage) }) { return whole.item }
        // Those of the first folder come first among equal names.
        let chapters = series.enumerated().flatMap { root, series in
            series.contents.filter { $0.isArchive || $0.isFolder }.map { (root: root, item: $0) }
        }
        let ordered = chapters.sorted { $0.item.name == $1.item.name ? $0.root < $1.root : inOrder($0.item.name, $1.item.name) }
        return ordered.first { $0.item.isArchive || hasImage($0.item.url) }?.item
    }

    private static func isChapter(_ item: Item) -> Bool {
        item.isArchive || isPage(item) || (item.isFolder && hasImage(item.url))
    }

    /// Looks at the files' names first, and only then at what a file is.
    static func hasImage(_ folder: URL) -> Bool {
        autoreleasepool {
            urls(in: folder).contains { url in
                let name = url.lastPathComponent
                return (isImagePath(name) || name.hasSuffix(".icloud")) && item(url)?.isImage == true
            }
        }
    }

    private static func image(named name: String, in folder: URL) -> Item? {
        if !name.contains("/"), let image = item(at: name, in: folder), image.isImage, image.name == name { return image }
        return contents(of: folder).first { $0.isImage && $0.name == name }
    }

    static func isPage(_ item: Item) -> Bool {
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

    /// In no particular order.
    static func contents(of folder: URL) -> [Item] {
        autoreleasepool { urls(in: folder).compactMap(item) }
    }

    static func urls(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(itemKeys))) ?? []
    }

    private static let itemKeys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]

    /// The item at a relative path of at most two parts, or nil. A path that tries to leave the
    /// folder finds nothing.
    static func item(at path: String, in root: URL) -> Item? {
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
        let values = try? url.resourceValues(forKeys: itemKeys)
        return Item(url: url, name: normalized(name), isFolder: !isPlaceholder && values?.isDirectory == true,
                    isPlaceholder: isPlaceholder, stamp: stamp(values))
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
    static func download(_ item: Item) async throws -> URL {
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

    /// What a series or chapter at `path` is called: its file's name, without an archive's extension.
    public static func displayName(of path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return isArchive(name) ? stem(name) : name
    }

    /// The same name can be stored in two Unicode forms; identities always use one.
    static func normalized(_ text: String) -> String { text.precomposedStringWithCanonicalMapping }

    /// Counts numbers, so page 2 comes before page 10, folder by folder. The same on every device,
    /// whatever its language.
    static func inOrder(_ first: String, _ second: String) -> Bool {
        let firstParts = first.split(separator: "/"), secondParts = second.split(separator: "/")
        for (a, b) in zip(firstParts, secondParts) where a != b {
            let order = String(a).compare(String(b), options: orderOptions, range: nil, locale: orderLocale)
            return order == .orderedSame ? a < b : order == .orderedAscending
        }
        return firstParts.count < secondParts.count
    }

    private static let orderOptions: String.CompareOptions = [.numeric, .caseInsensitive, .widthInsensitive]
    private static let orderLocale = Locale(identifier: "en_US_POSIX")

    private static func sorted<Element>(_ items: [Element], by name: (Element) -> String) -> [Element] {
        items.sorted { inOrder(name($0), name($1)) }
    }
}
