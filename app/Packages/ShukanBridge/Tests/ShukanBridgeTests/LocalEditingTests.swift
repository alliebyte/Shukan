// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

struct LocalEditingTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let cloud = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    private func library() -> LocalLibrary {
        LocalLibrary { [cloud, root] in [cloud, root] }
    }

    private func write(_ path: String, in folder: URL? = nil, _ data: Data = Data("image".utf8)) throws {
        let file = (folder ?? root).appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    private func has(_ path: String, in folder: URL? = nil) -> Bool {
        FileManager.default.fileExists(atPath: (folder ?? root).appending(path: path).path)
    }

    private func clean() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: cloud)
    }

    @Test func renamingASeriesMovesItInBothFolders() async throws {
        defer { clean() }
        try write("Old/One.cbz")
        try write("Old/1.png", in: cloud)
        let move = try await library().rename(series: "Old", to: "New")
        #expect(move == LocalMove(series: "New", chapters: ["Old": "New", "Old/One.cbz": "New/One.cbz"]))
        #expect(has("New/One.cbz") && has("New/1.png", in: cloud))
        #expect(!has("Old") && !has("Old", in: cloud))
    }

    @Test func renamingKeepsAnArchivesExtension() async throws {
        defer { clean() }
        try write("Old.cbz")
        let move = try await library().rename(series: "Old.cbz", to: " New.CBZ ")
        #expect(move == LocalMove(series: "New.cbz", chapters: ["Old.cbz": "New.cbz"]))
        #expect(has("New.cbz"))
    }

    @Test func aNameCanChangeOnlyItsCase() async throws {
        defer { clean() }
        try write("example/one.cbz")
        _ = try await library().rename(series: "example", to: "Example")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["Example"])
        _ = try await library().rename(chapter: "Example/one.cbz", series: "Example", to: "One")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Example").path) == ["One.cbz"])
    }

    @Test func renamingNeverReplaces() async throws {
        defer { clean() }
        try write("Old/One.cbz", .init())
        try write("Old/Two.cbz")
        try write("Taken/One.cbz", in: cloud)
        await #expect(throws: LocalLibrary.Failure.nameTaken) { try await library().rename(series: "Old", to: "Taken") }
        await #expect(throws: LocalLibrary.Failure.nameTaken) {
            try await library().rename(chapter: "Old/One.cbz", series: "Old", to: "Two")
        }
        await #expect(throws: LocalLibrary.Failure.invalidName) { try await library().rename(series: "Old", to: " .. ") }
        #expect(has("Old/One.cbz") && has("Old/Two.cbz") && has("Taken/One.cbz", in: cloud))
    }

    @Test func aSlashInANameDoesNotNest() async throws {
        defer { clean() }
        try write("Old/One.cbz")
        let move = try await library().rename(chapter: "Old/One.cbz", series: "Old", to: "../A/B")
        #expect(move.chapters == ["Old/One.cbz": "Old/-A-B.cbz"])
    }

    @Test func detailsAndCoverAreKeptInTheSeriesFolder() async throws {
        defer { clean() }
        try write("Example/1.png")
        try write("Example/cover.png")
        try write("Example/details.json", Data(#"{"author":"Before","status":"1"}"#.utf8))
        let library = library()
        let info = LocalSeriesInfo(author: "Writer", artist: "Painter", description: "About", genres: ["One", "Two"])
        let move = try await library.edit(series: "Example", info: info, cover: .set(Data("jpeg".utf8)))
        #expect(move == LocalMove(series: "Example"))
        #expect(try await library.info(series: "Example") == info)
        #expect(has("Example/cover.jpg") && !has("Example/cover.png"))
        let json = try Data(contentsOf: root.appending(path: "Example/details.json"))
        #expect(String(decoding: json, as: UTF8.self).contains("\"status\" : \"1\""))

        let manga = try #require(await library.series().first)
        let update = try await library.update(manga)
        #expect(update.manga.author == "Writer")
        #expect(update.manga.genres == ["One", "Two"])
        #expect(update.chapters.map(\.url) == ["Example"])

        _ = try await library.edit(series: "Example", info: LocalSeriesInfo(), cover: .remove)
        #expect(try await library.info(series: "Example") == LocalSeriesInfo())
        #expect(await !library.hasCoverFile(series: "Example"))
    }

    @Test func aNewCoverReplacesOneNamedInAnotherCase() async throws {
        defer { clean() }
        try write("Example/One.cbz")
        try write("Example/Cover.jpg")
        try write("Example/COVER.JPG", in: cloud)
        _ = try await library().edit(series: "Example", info: LocalSeriesInfo(), cover: .set(Data("jpeg".utf8)))
        #expect(try Data(contentsOf: cloud.appending(path: "Example/cover.jpg")) == Data("jpeg".utf8))
        #expect(!has("Example/Cover.jpg"))
    }

    @Test func aChapterCannotTakeTheDetailsFilesPlace() async throws {
        defer { clean() }
        try write("Example/One/1.png")
        await #expect(throws: LocalLibrary.Failure.invalidName) {
            try await library().rename(chapter: "Example/One", series: "Example", to: "Details.JSON")
        }
        try write("Other/details.json/1.png")
        #expect(try await library().info(series: "Other") == LocalSeriesInfo())
    }

    @Test func noCaseOfTheInboxIsASeriesName() {
        #expect(LocalLibrary.folderName("inbox") == "inbox 2")
        #expect(LocalLibrary.folderName("Inbox") == "Inbox 2")
    }

    @Test func aFolderWithACoverStillInICloudGoesWithItsLastChapter() async throws {
        defer { clean() }
        try write("Example/One.cbz")
        try write("Example/.Cover.jpg.icloud")
        try write("Example/.details.json.icloud")
        try write("Other/One.cbz")
        try write("Other/.cover.txt.icloud")
        try await library().delete(chapter: "Example/One.cbz", series: "Example")
        try await library().delete(chapter: "Other/One.cbz", series: "Other")
        #expect(!has("Example") && has("Other/.cover.txt.icloud"))
    }

    @Test func aDetailsFileThatCannotBeReadIsNotReplaced() async throws {
        defer { clean() }
        try write("Example/1.png")
        try write("Example/details.json", Data("not JSON".utf8))
        await #expect(throws: (any Error).self) {
            try await library().edit(series: "Example", info: LocalSeriesInfo(author: "Writer"), cover: .keep)
        }
        #expect(try Data(contentsOf: root.appending(path: "Example/details.json")) == Data("not JSON".utf8))
    }

    @Test func editingALoneArchiveGivesItAFolder() async throws {
        defer { clean() }
        try write("Book.cbz")
        let unchanged = try await library().edit(series: "Book.cbz", info: LocalSeriesInfo(), cover: .keep)
        #expect(unchanged == LocalMove(series: "Book.cbz"))
        let move = try await library().edit(series: "Book.cbz", info: LocalSeriesInfo(author: "Writer"), cover: .keep)
        #expect(move == LocalMove(series: "Book", chapters: ["Book.cbz": "Book/Book.cbz"]))
        #expect(has("Book/Book.cbz") && has("Book/details.json") && !has("Book.cbz"))
    }

    @Test func aCustomCoverIsNotAPage() async throws {
        defer { clean() }
        try write("Loose/1.png")
        try write("Folder/Chapter/cover.png")
        let library = library()
        _ = try await library.edit(series: "Loose", info: LocalSeriesInfo(), cover: .set(Data("jpeg".utf8)))
        #expect(try await library.pages(chapter: "Loose").map(\.url) == ["1.png"])
        #expect(try await library.pages(chapter: "Folder/Chapter").map(\.url) == ["cover.png"])
    }

    @Test func anEditThatFailsLeavesALoneArchiveWhereItWas() async throws {
        defer { clean() }
        try write("Book.cbz")
        // In the other folder, a file stands where the new folder has to go.
        try write("Book.cbz", in: cloud)
        try write("Book", in: root)
        await #expect(throws: (any Error).self) {
            try await library().edit(series: "Book.cbz", info: LocalSeriesInfo(author: "Writer"), cover: .keep)
        }
        #expect(has("Book.cbz") && has("Book.cbz", in: cloud) && !has("Book", in: cloud))
    }

    @Test func deletingASeriesRemovesEveryCopy() async throws {
        defer { clean() }
        try write("Example/One.cbz")
        try write("Example/Two.cbz", in: cloud)
        try write("Other/One.cbz")
        try await library().delete(series: "Example")
        #expect(!has("Example") && !has("Example", in: cloud) && has("Other/One.cbz"))
    }

    @Test func deletingChaptersEndsWithTheSeries() async throws {
        defer { clean() }
        try write("Example/1.png")
        try write("Example/cover.png")
        try write("Example/details.json")
        try write("Example/Two.cbz")
        #expect(try await !library().delete(chapter: "Example", series: "Example"))
        #expect(!has("Example/1.png") && has("Example/cover.png") && has("Example/Two.cbz"))
        #expect(try await library().delete(chapter: "Example/Two.cbz", series: "Example"))
        #expect(!has("Example"))
    }

    @Test func aFolderWithOtherFilesOutlivesItsLastChapter() async throws {
        defer { clean() }
        try write("Example/One.cbz")
        try write("Example/notes.txt")
        #expect(try await library().delete(chapter: "Example/One.cbz", series: "Example"))
        #expect(has("Example/notes.txt"))
    }

    @Test func pathsOutsideTheFoldersAreNotDeleted() async throws {
        defer { clean() }
        try write("Example/One.cbz")
        await #expect(throws: LocalLibrary.Failure.missing) { try await library().delete(series: "..") }
        await #expect(throws: LocalLibrary.Failure.missing) {
            try await library().delete(chapter: "Example/../Example/One.cbz", series: "Example")
        }
        #expect(has("Example/One.cbz"))
    }
}
