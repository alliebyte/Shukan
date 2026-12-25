// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

/// A folder deleted with the test.
private final class Scratch {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ path: String, _ data: Data = Data("image".utf8)) throws -> URL {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        return file
    }

    /// Packs files with the system's `zip`.
    @discardableResult
    func zip(_ path: String, _ files: [String: Data], options: [String] = []) throws -> URL {
        let source = try Scratch()
        for (name, data) in files { try source.write(name, data) }
        let archive = url.appending(path: path)
        try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/zip")
        process.currentDirectoryURL = source.url
        process.arguments = ["-q", "-r"] + options + [archive.path, "."]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return archive
    }

    func contents(_ path: String) throws -> Data { try Data(contentsOf: url.appending(path: path)) }
}

struct ZipArchiveTests {
    private let text = Data(String(repeating: "The same words again. ", count: 60_000).utf8)
    private let noise = Data((0..<700_000).map { _ in UInt8.random(in: 0...255) })

    @Test(arguments: ["-9", "-0"]) func readsDeflatedAndStoredEntries(level: String) throws {
        let scratch = try Scratch()
        let archive = try ZipArchive(url: scratch.zip("a.cbz", ["one.txt": text, "folder/two.bin": noise, "empty": Data()],
                                                      options: [level]))
        #expect(Set(archive.entries.map(\.path)) == ["one.txt", "folder/two.bin", "empty"])
        for (path, expected) in ["one.txt": text, "folder/two.bin": noise, "empty": Data()] {
            let entry = try #require(archive.entries.first { $0.path == path })
            let output = scratch.url.appending(path: UUID().uuidString)
            try archive.extract(entry, to: output)
            #expect(try Data(contentsOf: output) == expected)
        }
    }

    @Test func readsAnArchiveWithAComment() throws {
        let scratch = try Scratch()
        let file = try scratch.zip("a.zip", ["1.png": noise])
        var data = try Data(contentsOf: file)
        data[data.count - 2] = 5
        data.append(Data("hello".utf8))
        try data.write(to: file)
        #expect(try ZipArchive(url: file).entries.count == 1)
    }

    @Test func refusesEncryptedEntries() throws {
        let scratch = try Scratch()
        let archive = try ZipArchive(url: scratch.zip("a.zip", ["1.png": noise], options: ["-P", "secret"]))
        #expect(throws: ZipArchive.Failure.encrypted) {
            try archive.extract(try #require(archive.entries.first), to: scratch.url.appending(path: "out"))
        }
    }

    @Test func refusesOtherFilesAndCutOffArchives() throws {
        let scratch = try Scratch()
        #expect(throws: ZipArchive.Failure.notAnArchive) { try ZipArchive(url: scratch.write("a.zip", Data())) }
        #expect(throws: ZipArchive.Failure.notAnArchive) { try ZipArchive(url: scratch.write("b.zip", noise)) }
        let whole = try Data(contentsOf: scratch.zip("c.zip", ["1.png": noise]))
        #expect(throws: ZipArchive.Failure.notAnArchive) {
            try ZipArchive(url: scratch.write("d.zip", whole.prefix(whole.count / 2)))
        }
    }

    @Test func refusesZIP64() throws {
        let scratch = try Scratch()
        let file = try scratch.zip("a.zip", ["1.png": noise])
        var data = try Data(contentsOf: file)
        let end = data.count - 22
        data.replaceSubrange((end + 16)..<(end + 20), with: [0xff, 0xff, 0xff, 0xff])
        try data.write(to: file)
        #expect(throws: ZipArchive.Failure.unsupported) { try ZipArchive(url: file) }
    }

    @Test(arguments: ["-9", "-0"]) func aDamagedEntryFailsAndLeavesNothing(level: String) throws {
        let scratch = try Scratch()
        let file = try scratch.zip("a.zip", ["1.png": text], options: [level])
        var data = try Data(contentsOf: file)
        for index in 200..<400 { data[index] ^= 0x55 }
        try data.write(to: file)
        let archive = try ZipArchive(url: file)
        let output = scratch.url.appending(path: "out")
        #expect(throws: ZipArchive.Failure.damaged) { try archive.extract(try #require(archive.entries.first), to: output) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    /// The largest page allowed opens; one byte more is refused, whether the archive says so or not.
    @Test func refusesAnEntryTooLargeForAPage() throws {
        let scratch = try Scratch()
        let output = scratch.url.appending(path: "out")
        let limit = ZipArchive.maxEntrySize
        let largest = try ZipArchive(url: scratch.zip("a.zip", ["1.png": Data(count: limit)], options: ["-1"]))
        try largest.extract(try #require(largest.entries.first), to: output)
        #expect(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize == limit)
        try FileManager.default.removeItem(at: output)

        let file = try scratch.zip("b.zip", ["1.png": Data(count: limit + 1)], options: ["-1"])
        let honest = try ZipArchive(url: file)
        #expect(throws: ZipArchive.Failure.damaged) { try honest.extract(try #require(honest.entries.first), to: output) }
        #expect(!FileManager.default.fileExists(atPath: output.path))

        var data = try Data(contentsOf: file)
        let listing = try #require(data.range(of: Data([0x50, 0x4b, 0x01, 0x02]), options: .backwards)).lowerBound
        data.replaceSubrange((listing + 24)..<(listing + 28), with: [0, 0, 1, 0])
        try data.write(to: file)
        let lying = try ZipArchive(url: file)
        #expect(lying.entries.first?.size == 65_536)
        #expect(throws: ZipArchive.Failure.damaged) { try lying.extract(try #require(lying.entries.first), to: output) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    /// No byte of a small archive, changed on its own, may crash the reader.
    @Test func survivesEveryFlippedByte() throws {
        let scratch = try Scratch()
        let file = try scratch.zip("a.zip", ["1.png": Data("a page".utf8), "2.png": Data(repeating: 7, count: 400)])
        let whole = try Data(contentsOf: file)
        let output = scratch.url.appending(path: "out")
        for index in whole.indices {
            for value in [UInt8(0), 0xff] {
                var data = whole
                data[index] = value
                try data.write(to: file)
                guard let archive = try? ZipArchive(url: file) else { continue }
                for entry in archive.entries { try? archive.extract(entry, to: output) }
            }
        }
    }
}

struct LocalLibraryTests {
    private let page = Data("image".utf8)

    private func library(_ folders: Scratch...) -> LocalLibrary {
        let urls = folders.map(\.url)
        return LocalLibrary { urls }
    }

    @Test func listsFoldersArchivesAndLooseImages() async throws {
        let scratch = try Scratch()
        try scratch.zip("Alpha/Chapter 2.cbz", ["1.png": page])
        try scratch.zip("Alpha/Chapter 10.zip", ["1.png": page])
        try scratch.write("Alpha/Chapter 1/1.png")
        try scratch.write("Alpha/notes.txt")
        try scratch.write("Alpha/cover.jpg")
        try scratch.zip("One Shot.cbz", ["1.png": page])
        try scratch.write("Pictures/1.jpg")
        try scratch.write("Empty/readme.txt")
        try scratch.write("Only a cover/cover.jpg")
        try scratch.write("Deep/inner/deeper/1.png")
        try scratch.write(".hidden/1.png")
        let sent = try scratch.zip("Inbox/Sent.cbz", ["1.png": page])
        let library = library(scratch)

        #expect(await library.path(of: sent) == nil)
        #expect(await library.seriesFolders().contains("Inbox") == false)
        let series = await library.series()
        #expect(series.map(\.title) == ["Alpha", "One Shot", "Pictures"])
        #expect(series.map(\.url) == ["Alpha", "One Shot.cbz", "Pictures"])

        let alpha = try await library.update(series[0])
        #expect(alpha.chapters.map(\.name) == ["Chapter 10", "Chapter 2", "Chapter 1"])
        #expect(alpha.chapters.map(\.url) == ["Alpha/Chapter 10.zip", "Alpha/Chapter 2.cbz", "Alpha/Chapter 1"])
        #expect(try await library.update(series[1]).chapters.map(\.url) == ["One Shot.cbz"])
        #expect(try await library.update(series[2]).chapters.map(\.name) == ["Pictures"])
        await #expect(throws: LocalLibrary.Failure.missing) { try await library.update(Manga(url: "Gone", title: "Gone")) }
    }

    @Test func readsPagesInOrderFromArchivesAndFolders() async throws {
        let scratch = try Scratch()
        let pages = ["b/10.png": Data("ten".utf8), "b/2.PNG": Data("two".utf8), "a/3.webp": Data("three".utf8)]
        let other = ["ComicInfo.xml": page, "__MACOSX/b/._2.png": page, ".hidden.png": page]
        try scratch.zip("S/1.cbz", pages.merging(other) { first, _ in first })
        try scratch.write("S/2/10.png", Data("ten".utf8))
        try scratch.write("S/2/9.png", Data("nine".utf8))
        let library = library(scratch)

        let archived = try await library.pages(chapter: "S/1.cbz")
        #expect(archived.map(\.url) == ["a/3.webp", "b/2.PNG", "b/10.png"])
        #expect(archived.map(\.index) == [0, 1, 2])
        let output = scratch.url.appending(path: "out")
        try await library.writePage(archived[1], chapter: "S/1.cbz", to: output)
        #expect(try scratch.contents("out") == Data("two".utf8))

        let loose = try await library.pages(chapter: "S/2")
        #expect(loose.map(\.url) == ["9.png", "10.png"])
        try await library.writePage(loose[0], chapter: "S/2", to: output)
        #expect(try scratch.contents("out") == Data("nine".utf8))
        #expect(try scratch.contents("S/2/9.png") == Data("nine".utf8))

        try scratch.zip("S/3.cbz", ["ComicInfo.xml": page])
        await #expect(throws: LocalLibrary.Failure.noPages) { try await library.pages(chapter: "S/3.cbz") }
        await #expect(throws: LocalLibrary.Failure.missing) { try await library.pages(chapter: "S/4.cbz") }
        try scratch.zip("S/5.cbz", ["1.png": page], options: ["-P", "secret"])
        await #expect(throws: ZipArchive.Failure.encrypted) { try await library.pages(chapter: "S/5.cbz") }
    }

    @Test func aReplacedArchiveIsReadAgain() async throws {
        let scratch = try Scratch()
        try scratch.zip("S/1.cbz", ["1.png": page])
        let library = library(scratch)
        #expect(try await library.pages(chapter: "S/1.cbz").count == 1)
        try FileManager.default.removeItem(at: scratch.url.appending(path: "S/1.cbz"))
        try scratch.zip("S/1.cbz", ["1.png": page, "2.png": page])
        #expect(try await library.pages(chapter: "S/1.cbz").count == 2)
    }

    @Test func pathsOutsideTheFoldersFindNothing() async throws {
        let scratch = try Scratch()
        try scratch.write("inside/S/1/1.png")
        try scratch.write("secret/1.png")
        let folder = scratch.url.appending(path: "inside")
        let library = LocalLibrary { [folder] }
        for path in ["../secret", "S/../../secret", "/etc", "", "S/1/1.png"] {
            await #expect(throws: LocalLibrary.Failure.missing) { try await library.pages(chapter: path) }
        }
    }

    @Test func mergesBothFoldersAndPrefersTheFirst() async throws {
        let first = try Scratch(), second = try Scratch()
        try first.zip("S/1.cbz", ["1.png": Data("first".utf8)])
        try second.zip("S/1.cbz", ["1.png": Data("second".utf8)])
        try second.zip("S/2.cbz", ["1.png": page])
        try second.write("T/1/1.png")
        let library = library(first, second)
        let series = await library.series()
        #expect(series.map(\.url) == ["S", "T"])
        #expect(try await library.update(series[0]).chapters.map(\.name) == ["2", "1"])
        let pages = try await library.pages(chapter: "S/1.cbz")
        try await library.writePage(pages[0], chapter: "S/1.cbz", to: first.url.appending(path: "out"))
        #expect(try first.contents("out") == Data("first".utf8))
    }

    @Test func coversComeFromACoverFileOrTheFirstPage() async throws {
        let scratch = try Scratch()
        try scratch.zip("A & B/1.cbz", ["1.png": Data("page one".utf8)])
        let library = library(scratch)
        let output = scratch.url.appending(path: "out")

        let first = try #require(await library.series().first?.thumbnailUrl)
        try await library.writeCover(try #require(URL(string: first)), to: output)
        #expect(try scratch.contents("out") == Data("page one".utf8))

        try scratch.write("A & B/0.cbz", Data("not an archive".utf8))
        try await library.writeCover(try #require(URL(string: first)), to: output)
        #expect(try scratch.contents("out") == Data("page one".utf8))

        try scratch.write("A & B/Cover.png", Data("cover".utf8))
        let second = try #require(await library.series().first?.thumbnailUrl)
        #expect(second != first)
        try await library.writeCover(try #require(URL(string: second)), to: output)
        #expect(try scratch.contents("out") == Data("cover".utf8))
    }

    @Test func theCoverAddressNamesTheFirstChapterThatHasPages() async throws {
        let first = try Scratch(), second = try Scratch()
        // Chapter 2 is empty in the first folder but has a page in the second. Chapter 1 has none anywhere.
        try FileManager.default.createDirectory(at: first.url.appending(path: "Series/2"), withIntermediateDirectories: true)
        try first.write("Series/1/notes.txt")
        try first.write("Series/10/1.png")
        try second.write("Series/2/1.png")
        let library = library(first, second)
        func address() async throws -> String { try #require(await library.series().first?.thumbnailUrl).removingPercentEncoding! }
        #expect(try await address().contains("version=2 "))
        // Images straight in the folder come before every chapter in it.
        try second.write("Series/0.png")
        #expect(try await address().contains("version=Series "))
        try second.write("Series/Cover.png")
        #expect(try await address().contains("version=Cover.png "))
        let shown = try #require(await library.series().first?.thumbnailUrl)
        #expect(try await library.update(Manga(url: "Series", title: "")).manga.thumbnailUrl == shown)
    }

    @Test func findsAPageWhateverTheFormOfItsName() async throws {
        let scratch = try Scratch()
        // "é" as two characters on disk; identities use one.
        try scratch.write("Series/1/Cafe\u{301} 1.png", Data("page".utf8))
        try scratch.write("Series/1/.hidden.png")
        let library = library(scratch), output = scratch.url.appending(path: "out")
        let pages = try await library.pages(chapter: "Series/1")
        #expect(pages.map(\.url) == ["Caf\u{e9} 1.png"])
        try await library.writePage(try #require(pages.first), chapter: "Series/1", to: output)
        #expect(try scratch.contents("out") == Data("page".utf8))
        for name in ["../1/Cafe\u{301} 1.png", ".hidden.png", "2.png", ""] {
            await #expect(throws: LocalLibrary.Failure.missing) {
                try await library.writePage(Page(index: 0, url: name), chapter: "Series/1", to: output)
            }
        }
    }

    @Test func importsCopiesAndNeverReplaces() async throws {
        let home = try Scratch(), other = try Scratch()
        let files = [try other.zip("X v01.cbz", ["1.png": page]), try other.zip("X v02.cbz", ["1.png": page])]
        try other.write("Folder/1/1.png")
        try other.write("Folder/cover.jpg")
        try other.write("Folder/film.mov")
        try other.write("Other things/notes.txt")
        let text = try other.write("notes.txt")
        let library = library(home)

        var result = try await library.importItems(files + [text], series: "X")
        #expect(result.added == 2 && result.skipped == 0 && result.failed == 1)
        #expect(result.series == "X")
        #expect(await library.seriesFolders() == ["X"])
        let before = try home.contents("X/X v01.cbz")
        #expect(before == (try other.contents("X v01.cbz")))

        try FileManager.default.removeItem(at: files[0])
        try other.zip("X v01.cbz", ["1.png": Data("changed".utf8)])
        result = try await library.importItems(files + [other.url.appending(path: "Folder"), other.url.appending(path: "Other things")],
                                               series: "X")
        #expect(result.added == 1 && result.skipped == 2 && result.failed == 1 && result.series == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.url.appending(path: "Folder").path).sorted() == ["1", "cover.jpg"])
        #expect(try home.contents("X/X v01.cbz") == before)
        #expect(await library.series().map(\.url) == ["Folder", "X"])
        // Nothing half-copied is left.
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.url.path).sorted() == ["Folder", "X"])

        #expect(await library.path(of: home.url.appending(path: "X/X v01.cbz")) == "X/X v01.cbz")
        #expect(await library.path(of: files[0]) == nil)
    }

    /// "Inbox" is where iOS puts files sent from other apps, which are never listed.
    @Test func nothingImportedIsHidden() async throws {
        let home = try Scratch(), other = try Scratch()
        let file = try other.zip("1.cbz", ["1.png": page])
        try other.write("Inbox/1.png")
        let library = library(home)
        #expect(try await library.importItems([other.url.appending(path: "Inbox")], series: "").added == 1)
        #expect(try await library.importItems([file], series: "Inbox").added == 1)
        #expect(try await library.importItems([file], series: ". .Dots").added == 1)
        #expect(await library.series().map(\.url) == ["Dots", "Inbox 2"])
        #expect(try await library.importItems([other.url.appending(path: "Inbox")], series: "").skipped == 1)
    }

    @Test func aFailedImportLeavesNothing() async throws {
        let home = try Scratch(), other = try Scratch()
        let result = try await library(home).importItems([other.url.appending(path: "gone.cbz")], series: "New")
        #expect(result.failed == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.url.path).isEmpty)
    }

    /// iOS can end the app during a long copy.
    @Test func anImportRemovesWhatAnInterruptedOneLeft() async throws {
        let home = try Scratch(), other = try Scratch()
        try home.write(".import-ended")
        try home.write(".other")
        let file = try other.zip("1.cbz", ["1.png": page])
        let library = library(home)
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: home.url.path).sorted() }
        // It may belong to an import that is still running, on another device for example.
        _ = try await library.importItems([file], series: "X")
        #expect(try names() == [".import-ended", ".other", "X"])
        _ = try await library.importItems([file], series: "X", now: .now + 7200)
        #expect(try names() == [".other", "X"])
    }

    @Test func aFolderKeepsItsWholeName() async throws {
        let home = try Scratch()
        try home.write("Example.cbz/1/1.png")
        let series = try #require(await library(home).series().first)
        #expect(series.title == "Example.cbz")
        #expect(try await library(home).update(series).manga.title == "Example.cbz")
    }

    @Test func suggestsASeriesName() {
        #expect(LocalLibrary.suggestedSeries(for: ["Example v01.cbz", "Example v02.cbz"]) == "Example")
        #expect(LocalLibrary.suggestedSeries(for: ["Example - Chapter 9.cbz", "Example - Chapter 10.cbz"]) == "Example")
        #expect(LocalLibrary.suggestedSeries(for: ["Example Vol. 3.zip"]) == "Example")
        #expect(LocalLibrary.suggestedSeries(for: ["One Shot.cbz"]) == "One Shot")
        #expect(LocalLibrary.suggestedSeries(for: ["001.cbz", "002.cbz"]) == "001")
        #expect(LocalLibrary.suggestedSeries(for: []) == "")
        #expect(LocalLibrary.folderName(" ../a:b/c ") == "-a-b-c")
    }
}
