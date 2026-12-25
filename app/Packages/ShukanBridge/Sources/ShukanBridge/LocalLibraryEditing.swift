// SPDX-License-Identifier: MPL-2.0

import Foundation

/// What the user can write about a series. It is kept in `details.json` in the series folder, the
/// file Mihon's local source reads, so it follows the files between devices.
public struct LocalSeriesInfo: Equatable, Sendable {
    public var author: String?
    public var artist: String?
    public var description: String?
    public var genres: [String]

    public init(author: String? = nil, artist: String? = nil, description: String? = nil, genres: [String] = []) {
        self.author = author
        self.artist = artist
        self.description = description
        self.genres = genres
    }
}

/// What an edit did to the paths that identify a series and its chapters.
public struct LocalMove: Equatable, Sendable {
    public var series: String
    /// Old path to new path, for the chapters whose path changed.
    public var chapters: [String: String]

    public init(series: String, chapters: [String: String] = [:]) {
        self.series = series
        self.chapters = chapters
    }
}

extension LocalLibrary {
    public enum CoverChange: Equatable, Sendable {
        case keep
        /// A JPEG.
        case set(Data)
        /// Back to the first page.
        case remove
    }

    static let detailsFile = "details.json"

    // MARK: - Reading

    /// Throws when there are details that cannot be read, which must not be written over.
    public func info(series path: String) async throws -> LocalSeriesInfo {
        try await Self.info(series: path, in: folders())
    }

    /// Whether a cover file stands in front of the first page.
    public func hasCoverFile(series path: String) async -> Bool {
        await !Self.coverFiles(series: path, in: folders()).isEmpty
    }

    static func info(series path: String, in roots: [URL]) async throws -> LocalSeriesInfo {
        guard let json = try await details(series: path, in: roots) else { return LocalSeriesInfo() }
        func text(_ key: String) -> String? {
            let value = (json[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        return LocalSeriesInfo(author: text("author"), artist: text("artist"), description: text("description"),
                               genres: (json["genre"] as? [String] ?? []).filter { !$0.isEmpty })
    }

    /// Nil when there is no details file; throws when there is one that cannot be read.
    private static func details(series path: String, in roots: [URL]) async throws -> [String: Any]? {
        for root in roots {
            guard let file = item(at: "\(path)/\(detailsFile)", in: root), !file.isFolder else { continue }
            let data = try Data(contentsOf: try await download(file))
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure.missing
            }
            return json
        }
        return nil
    }

    private static func coverFiles(series path: String, in roots: [URL]) -> [URL] {
        roots.flatMap { root -> [URL] in
            guard let folder = item(at: path, in: root), folder.isFolder else { return [] }
            return contents(of: folder.url).filter { $0.isImage && !isPage($0) }.map(\.logicalURL)
        }
    }

    // MARK: - Renaming

    /// Renames a series' folder, or its archive when it is just one (which keeps its extension).
    public func rename(series path: String, to name: String) async throws -> LocalMove {
        let roots = await folders()
        let chapters = Self.chapterFiles(series: path, in: roots)
        guard !chapters.isEmpty else { throw Failure.missing }
        let isArchive = roots.contains { Self.item(at: path, in: $0)?.isArchive == true }
        let renamed = try Self.fileName(name, keeping: isArchive ? (path as NSString).pathExtension : nil)
        guard renamed != path else { return LocalMove(series: path) }
        try await move(path, to: renamed)
        var moved = LocalMove(series: renamed)
        for chapter in chapters { moved.chapters[chapter.path] = renamed + chapter.path.dropFirst(path.count) }
        return moved
    }

    /// Renames one chapter of a series folder. The images straight in a folder are named after it,
    /// so they are renamed with the series.
    public func rename(chapter path: String, series: String, to name: String) async throws -> LocalMove {
        guard path != series, path.hasPrefix(series + "/") else { throw Failure.invalidName }
        let items = await folders().compactMap { Self.item(at: path, in: $0) }
        guard let first = items.first else { throw Failure.missing }
        let renamed = try Self.fileName(name, keeping: first.isArchive ? (first.name as NSString).pathExtension : nil)
        let target = "\(series)/\(renamed)"
        guard target != path else { return LocalMove(series: series) }
        // It would stand where the series' details go, in any case on some devices.
        guard renamed.caseInsensitiveCompare(Self.detailsFile) != .orderedSame else { throw Failure.invalidName }
        try await move(path, to: target)
        return LocalMove(series: series, chapters: [path: target])
    }

    private static func fileName(_ text: String, keeping fileExtension: String?) throws -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fileExtension, (text as NSString).pathExtension.lowercased() == fileExtension.lowercased() {
            text = (text as NSString).deletingPathExtension
        }
        let name = folderName(text)
        guard !name.isEmpty else { throw Failure.invalidName }
        return fileExtension.map { "\(name).\($0)" } ?? name
    }

    /// Moves a path in every folder that has it, or in none.
    private func move(_ path: String, to target: String) async throws {
        let roots = await folders()
        // The same name in another case is the same file on some devices.
        let recased = path.lowercased() == target.lowercased()
        if !recased, await exists(target) { throw Failure.nameTaken }
        var done: [(from: URL, to: URL)] = []
        do {
            for root in roots {
                guard let item = Self.item(at: path, in: root) else { continue }
                let from = item.logicalURL, to = root.appending(path: target)
                try await Self.move(from, to: to)
                done.append((from, to))
            }
        } catch {
            for moved in done.reversed() { try? await Self.move(moved.to, to: moved.from) }
            throw error
        }
        if done.isEmpty { throw Failure.missing }
    }

    // MARK: - Details and cover

    /// Saves what the user wrote about a series and its cover. A series that is just one archive
    /// first gets a folder of its own for them, which changes its path.
    public func edit(series path: String, info: LocalSeriesInfo, cover: CoverChange) async throws -> LocalMove {
        let roots = await folders()
        let chapters = Self.chapterFiles(series: path, in: roots)
        guard !chapters.isEmpty else { throw Failure.missing }
        let infoChanged = try await Self.info(series: path, in: roots) != info
        let coverChanged = switch cover {
        case .keep: false
        case .set: true
        case .remove: !Self.coverFiles(series: path, in: roots).isEmpty
        }
        guard infoChanged || coverChanged else { return LocalMove(series: path) }

        let lone = roots.contains { Self.item(at: path, in: $0)?.isArchive == true }
        let moved = lone ? try await wrap(path) : LocalMove(series: path)
        do {
            try await save(infoChanged ? info : nil, cover: coverChanged ? cover : .keep, series: moved.series)
        } catch {
            // The caller only learns of the new path on success.
            if lone { await unwrap(path, from: moved.series) }
            throw error
        }
        return moved
    }

    private func save(_ info: LocalSeriesInfo?, cover: CoverChange, series: String) async throws {
        let roots = await folders()
        guard let folder = roots.compactMap({ Self.item(at: series, in: $0) }).first(where: \.isFolder) else {
            throw Failure.missing
        }
        if let info {
            // Other apps may have written keys of their own, which stay.
            var json = try await Self.details(series: series, in: roots) ?? [:]
            json["author"] = info.author
            json["artist"] = info.artist
            json["description"] = info.description
            json["genre"] = info.genres.isEmpty ? nil : info.genres
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            try await Self.write(data, to: folder.logicalURL.appending(path: Self.detailsFile))
        }
        if cover != .keep {
            let old = Self.coverFiles(series: series, in: roots)
            var written: URL?
            if case .set(let data) = cover {
                let file = folder.logicalURL.appending(path: "cover.jpg")
                try await Self.write(data, to: file)
                written = file
            }
            // "Cover.jpg" is the file just written on a device that ignores case.
            let kept = written.flatMap { Self.identity(of: $0) }
            for file in old where file.path != written?.path && (kept == nil || Self.identity(of: file) != kept) {
                try await Self.remove(file)
            }
        }
    }

    /// Puts an archive into a folder of the same name, keeping its own name as the chapter's.
    private func wrap(_ path: String) async throws -> LocalMove {
        let folder = Self.folderName(Self.stem(path))
        guard !folder.isEmpty else { throw Failure.invalidName }
        guard await !exists(folder) else { throw Failure.nameTaken }
        let target = "\(folder)/\(path)"
        do {
            for root in await folders() {
                guard let item = Self.item(at: path, in: root) else { continue }
                try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
                try await Self.move(item.logicalURL, to: root.appending(path: target))
            }
        } catch {
            await unwrap(path, from: folder)
            throw error
        }
        return LocalMove(series: folder, chapters: [path: target])
    }

    /// Undoes `wrap`, with whatever was written into the new folder since.
    private func unwrap(_ path: String, from folder: String) async {
        for root in await folders() {
            guard let directory = Self.item(at: folder, in: root), directory.isFolder else { continue }
            if let item = Self.item(at: "\(folder)/\(path)", in: root) {
                try? await Self.move(item.logicalURL, to: root.appending(path: path))
            }
            if Self.urls(in: directory.url).allSatisfy({ Self.isOurs($0) }) {
                try? await Self.remove(directory.logicalURL)
            }
        }
    }

    // MARK: - Deleting

    /// Deletes a series' folder with everything in it, or its archive, from this device and iCloud.
    public func delete(series path: String) async throws {
        let items = await folders().compactMap { Self.item(at: path, in: $0) }
        guard !items.isEmpty else { throw Failure.missing }
        for item in items { try await Self.remove(item.logicalURL) }
    }

    /// Deletes one chapter. Says whether that was the last one, which takes the series with it
    /// unless its folder holds other files.
    @discardableResult
    public func delete(chapter path: String, series: String) async throws -> Bool {
        let roots = await folders()
        guard Self.chapterFiles(series: series, in: roots).contains(where: { $0.path == path }) else {
            throw Failure.missing
        }
        if path == series, roots.contains(where: { Self.item(at: path, in: $0)?.isArchive == true }) {
            try await delete(series: path)
            return true
        }
        for root in roots {
            guard let item = Self.item(at: path, in: root) else { continue }
            if path == series {
                // The images straight in the folder; its other chapters stay.
                for page in Self.contents(of: item.url) where Self.isPage(page) { try await Self.remove(page.logicalURL) }
            } else {
                try await Self.remove(item.logicalURL)
            }
        }
        guard Self.chapterFiles(series: series, in: roots).isEmpty else { return false }
        for root in roots {
            guard let folder = Self.item(at: series, in: root), folder.isFolder,
                  Self.urls(in: folder.url).allSatisfy({ Self.isOurs($0) }) else { continue }
            try await Self.remove(folder.logicalURL)
        }
        return true
    }

    /// A file that means nothing without chapters: a cover, the details or a hidden file.
    private static func isOurs(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        // One not downloaded is judged by the name it stands for.
        return isOurs(name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(7)) : name)
    }

    private static func isOurs(_ name: String) -> Bool {
        if name == detailsFile || name.hasPrefix(".") { return true }
        return isImagePath(name) && stem(name).caseInsensitiveCompare("cover") == .orderedSame
    }

    // MARK: - Files

    // Coordinated, so iCloud Drive learns of each change.

    @concurrent private static func move(_ source: URL, to destination: URL) async throws {
        let coordinator = NSFileCoordinator()
        try coordinate { failure, result in
            coordinator.coordinate(writingItemAt: source, options: .forMoving, writingItemAt: destination,
                                   options: [], error: &failure) { from, to in
                result = Result {
                    let files = FileManager.default
                    guard from.path.caseInsensitiveCompare(to.path) == .orderedSame else {
                        try files.moveItem(at: from, to: to)
                        coordinator.item(at: from, didMoveTo: to)
                        return
                    }
                    // In two steps, so that a change of case alone is a move too.
                    let between = from.deletingLastPathComponent().appending(path: ".move-\(UUID().uuidString)")
                    try files.moveItem(at: from, to: between)
                    do {
                        try files.moveItem(at: between, to: to)
                    } catch {
                        try? files.moveItem(at: between, to: from)
                        throw error
                    }
                    coordinator.item(at: from, didMoveTo: to)
                }
            }
        }
    }

    @concurrent private static func remove(_ url: URL) async throws {
        try coordinate { failure, result in
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &failure) { url in
                result = Result { try FileManager.default.removeItem(at: url) }
            }
        }
    }

    @concurrent private static func write(_ data: Data, to url: URL) async throws {
        try coordinate { failure, result in
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &failure) { url in
                result = Result { try data.write(to: url, options: .atomic) }
            }
        }
    }

    /// The same for every path that leads to one file.
    private static func identity(of url: URL) -> NSObject? {
        var url = url
        url.removeAllCachedResourceValues()
        return (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }

    private static func coordinate(_ work: (inout NSError?, inout Result<Void, any Error>) -> Void) throws {
        var failure: NSError?
        var result: Result<Void, any Error> = .failure(Failure.missing)
        work(&failure, &result)
        if let failure { throw failure }
        try result.get()
    }
}

extension LocalLibrary.Item {
    /// Where the file is once it is here; `url` may be the placeholder iCloud keeps for it.
    var logicalURL: URL {
        isPlaceholder ? url.deletingLastPathComponent().appending(path: name) : url
    }
}
