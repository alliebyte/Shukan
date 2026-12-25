// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

// MARK: - Decode then encode gives back what the host sent

@Suite("Nothing is lost on the way through")
struct RoundTripTests {
    /// Decodes the `ok` value (or the part of it under `key`) as `T`, encodes it again, and
    /// requires the same JSON. This is what keeps `memo`, `chapterNumber` and the like intact.
    private func roundTrip<T: Codable & Sendable>(_ fixture: String, key: String? = nil, as type: T.Type) throws {
        var original = try Fixtures.ok(fixture)
        if let key {
            guard case .object(let fields) = original, let part = fields[key] else { throw FixtureError.notAnObject(fixture) }
            original = part
        }
        let decoded = try JSONDecoder().decode(T.self, from: JSONEncoder().encode(original))
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(decoded))
        #expect(again == original, "\(fixture) changed on the way through")
    }

    @Test("lists of series")
    func lists() throws {
        for name in ["11-popular-page-1", "12-popular-page-2", "14-latest", "16-search-plain", "17-search-with-filters"] {
            try roundTrip(name, as: MangaPage.self)
        }
    }

    @Test("details and chapters, with their memos")
    func details() throws {
        for name in ["19-manga-update", "20-manga-update-fills-blanks", "22-manga-update-details-only"] {
            try roundTrip(name, as: MangaUpdate.self)
        }
    }

    @Test("extensions and sources")
    func extensions() throws {
        try roundTrip("04-inspect", as: ExtensionInfo.self)
        try roundTrip("39-inspect-unsigned", as: ExtensionInfo.self)
        try roundTrip("06-load", as: LoadedExtension.self)
        try roundTrip("02-init", as: HostInfo.self)
    }

    @Test("filters, pages and files")
    func others() throws {
        try roundTrip("10-filters", key: "filters", as: [Filter].self)
        try roundTrip("23-pages", key: "pages", as: [Page].self)
        for name in ["24-page-image", "25-page-image-resolves-address", "26-fetch-url"] {
            try roundTrip(name, as: FetchedFile.self)
        }
    }

    @Test("a memo of any shape survives")
    func memo() throws {
        let text = #"{"a":[1,2.5,null,true,"x"],"b":{"c":1000,"d":{}},"e":"é 週刊"}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        #expect(again == value)
        #expect(JSONValue.int(1) == JSONValue.double(1.0))
    }

    @Test("fields the app does not know are ignored")
    func unknownFields() throws {
        let text = #"{"url":"/s","title":"T","somethingNew":{"x":1},"genres":["A"]}"#
        let manga = try JSONDecoder().decode(Manga.self, from: Data(text.utf8))
        #expect(manga.title == "T")
        #expect(manga.genres == ["A"])
        #expect(manga.memo == .emptyObject)
        #expect(manga.status == .unknown)
    }

    @Test("a status from a newer host reads as unknown")
    func newerStatus() throws {
        let text = #"{"url":"/s","title":"T","status":"somethingNew"}"#
        #expect(try JSONDecoder().decode(Manga.self, from: Data(text.utf8)).status == .unknown)
    }
}

// MARK: - Behaviour that is not one request and one answer

/// A transport whose answers the test controls.
actor ScriptedTransport: HostTransport {
    private var arrivals = 0
    private var waiting: [CheckedContinuation<Data, any Error>] = []
    private(set) var controlRequests: [Data] = []
    private(set) var sentRequests: [Data] = []
    private let answer: @Sendable (Data) -> Data
    private let holdUntil: Int
    private let failure: (any Error)?
    /// Whether a control request finishes waiting calls (the host cancelling them), or only
    /// records it, as when the cancel reached the host before the call was registered.
    private let controlCancelsWaiting: Bool

    /// - holdUntil: calls wait until this many have arrived, then all are answered; 0 answers at once.
    init(holdUntil: Int = 0, failure: (any Error)? = nil, controlCancelsWaiting: Bool = true,
         answer: @escaping @Sendable (Data) -> Data) {
        self.holdUntil = holdUntil
        self.failure = failure
        self.controlCancelsWaiting = controlCancelsWaiting
        self.answer = answer
    }

    func send(_ request: Data) async throws -> Data {
        sentRequests.append(request)
        if let failure { throw failure }
        arrivals += 1
        if holdUntil == 0 { return answer(request) }
        if arrivals >= holdUntil {
            let others = waiting
            waiting = []
            for continuation in others { continuation.resume(returning: answer(request)) }
            return answer(request)
        }
        return try await withCheckedThrowingContinuation { waiting.append($0) }
    }

    func sendControl(_ request: Data) async throws -> Data {
        controlRequests.append(request)
        // The host answers a cancel, and the call that was waiting finishes with "cancelled".
        if controlCancelsWaiting {
            let others = waiting
            waiting = []
            for continuation in others {
                continuation.resume(returning: Data(#"{"id":"c-1","error":{"code":"cancelled","message":"The call was cancelled."}}"#.utf8))
            }
        }
        return Data(#"{"ok":{"cancelled":true}}"#.utf8)
    }

    var arrived: Int { arrivals }

    /// Lets every waiting call finish, so a test that has already failed does not hang.
    func releaseAll(returning answer: Data? = nil) {
        let others = waiting
        waiting = []
        for continuation in others {
            continuation.resume(returning: answer ?? Data(#"{"id":"c-1","error":{"code":"cancelled","message":"released by the test"}}"#.utf8))
        }
    }
}

private let emptyPage = Data(#"{"id":"c-1","ok":{"mangas":[],"hasNextPage":false}}"#.utf8)

@Suite("Calls and failures")
struct BehaviourTests {
    @Test("two calls are in flight at the same time", .timeLimit(.minutes(1)))
    func callsOverlap() async throws {
        // Both calls wait for the other to arrive; if the service handled one at a time this would never finish.
        let transport = ScriptedTransport(holdUntil: 2) { _ in emptyPage }
        let service = ExtensionService(transport: transport)
        async let first = service.popular("1", page: 1)
        async let second = service.popular("2", page: 1)
        _ = try await (first, second)
        #expect(await transport.arrived == 2)
    }

    @Test("cancelling the task cancels the call at the host", .timeLimit(.minutes(1)))
    func cancellation() async throws {
        let transport = ScriptedTransport(holdUntil: 99) { _ in emptyPage }
        let service = ExtensionService(transport: transport)
        let task = Task { try await service.popular("1", page: 1) }
        while await transport.arrived == 0 { await Task.yield() }
        task.cancel()
        // The cancel message goes out from a separate task; give it a moment, but never hang.
        for _ in 0..<300 where await transport.controlRequests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        if await transport.controlRequests.isEmpty {
            Issue.record("cancelling the task did not send host.cancel")
            await transport.releaseAll()
        }
        do {
            _ = try await task.value
            Issue.record("the cancelled call returned a result")
        } catch ExtensionServiceError.cancelled {
            // expected
        }
        let control = await transport.controlRequests
        #expect(control.count == 1)
        let sent = try JSONDecoder().decode(JSONValue.self, from: try #require(control.first))
        guard case .object(let fields) = sent, case .object(let args)? = fields["args"] else { throw FixtureError.notAnObject("cancel") }
        #expect(fields["method"] == .string("host.cancel"))
        #expect(args["target"] == .string("c-1"))
    }

    /// Holds a caller at a gate, so a test can cancel it at a known point before dispatch.
    private actor Gate {
        private var isOpen = false
        private var waiter: CheckedContinuation<Void, Never>?
        private(set) var arrived = false

        func wait() async {
            arrived = true
            if isOpen { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func open() {
            isOpen = true
            waiter?.resume()
            waiter = nil
        }
    }

    @Test("a task cancelled before dispatch sends nothing", .timeLimit(.minutes(1)))
    func cancelledBeforeDispatch() async throws {
        let transport = ScriptedTransport { _ in emptyPage }
        let service = ExtensionService(transport: transport)
        let gate = Gate()
        let task = Task {
            await gate.wait()
            return try await service.popular("1", page: 1)
        }
        while await !gate.arrived { await Task.yield() }
        task.cancel()
        await gate.open()
        do {
            _ = try await task.value
            Issue.record("a task cancelled before dispatch returned a result")
        } catch ExtensionServiceError.cancelled {
            // expected
        }
        #expect(await transport.sentRequests.isEmpty)
        #expect(await transport.controlRequests.isEmpty)
    }

    @Test("a cancel that misses registration discards the answer that arrives later", .timeLimit(.minutes(1)))
    func cancelDuringQueuedWindow() async throws {
        // The control request only records: at the real host it named an ID not yet registered,
        // so it answered "not cancelled" and the queued call ran to completion anyway.
        let transport = ScriptedTransport(holdUntil: 99, controlCancelsWaiting: false) { _ in emptyPage }
        let service = ExtensionService(transport: transport)
        let task = Task { try await service.popular("1", page: 1) }
        while await transport.arrived == 0 { await Task.yield() }
        task.cancel()
        for _ in 0..<300 where await transport.controlRequests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await transport.controlRequests.count == 1)
        await transport.releaseAll(returning: emptyPage)
        do {
            _ = try await task.value
            Issue.record("the answer to a cancelled call was delivered")
        } catch ExtensionServiceError.cancelled {
            // expected: the answer is discarded, not returned
        }
    }

    /// An extension's own time limit ends this way. Screens show nothing for a cancelled call, so
    /// they would go on loading for good.
    @Test("a call the host stopped by itself is a failure, not a cancelled one")
    func cancelledByTheHostAlone() async throws {
        let service = ExtensionService(transport: ScriptedTransport { _ in
            Data(#"{"id":"c-1","error":{"code":"cancelled","message":"The call was cancelled."}}"#.utf8)
        })
        let error = await #expect(throws: ExtensionServiceError.self) { try await service.popular("1", page: 1) }
        guard case .host(let failure)? = error else { throw try #require(error) }
        #expect(failure.code == .cancelled)
    }

    @Test("a transport that cannot reach the host is reported as such")
    func transportFailure() async {
        struct Unreachable: Error {}
        let service = ExtensionService(transport: ScriptedTransport(failure: Unreachable()) { _ in Data() })
        do {
            _ = try await service.popular("1", page: 1)
            Issue.record("expected a failure")
        } catch ExtensionServiceError.transport(let underlying) {
            #expect(underlying is Unreachable)
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("an answer that is not JSON is a decoding error")
    func garbageAnswer() async {
        let service = ExtensionService(transport: ScriptedTransport { _ in Data("not json".utf8) })
        do {
            _ = try await service.popular("1", page: 1)
            Issue.record("expected a failure")
        } catch ExtensionServiceError.decoding {
            // expected
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("an answer with neither ok nor error is a decoding error")
    func emptyAnswer() async {
        let service = ExtensionService(transport: ScriptedTransport { _ in Data(#"{"id":"c-1"}"#.utf8) })
        do {
            _ = try await service.popular("1", page: 1)
            Issue.record("expected a failure")
        } catch ExtensionServiceError.decoding {
            // expected
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("an error code from a newer host is kept, not rejected")
    func unknownErrorCode() async {
        let answer = Data(#"{"id":"c-1","error":{"code":"somethingNew","message":"m"}}"#.utf8)
        let service = ExtensionService(transport: ScriptedTransport { _ in answer })
        do {
            _ = try await service.popular("1", page: 1)
            Issue.record("expected a failure")
        } catch ExtensionServiceError.host(let error) {
            #expect(error.code == .other("somethingNew"))
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("start refuses a host that answers with another contract version")
    func hostWithOtherVersion() async {
        let answer = Data(#"{"id":"c-1","ok":{"contractVersion":2,"hostVersion":"9","java":"17"}}"#.utf8)
        let service = ExtensionService(transport: ScriptedTransport { _ in answer })
        do {
            _ = try await service.start(dataDirectory: URL(fileURLWithPath: "/tmp/x"))
            Issue.record("expected a failure")
        } catch ExtensionServiceError.decoding {
            // expected
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("each call gets its own id")
    func ids() async throws {
        let transport = ScriptedTransport { _ in emptyPage }
        let service = ExtensionService(transport: transport)
        _ = try await service.popular("1", page: 1)
        _ = try await service.popular("1", page: 2)
        let ids = try await transport.sentRequests.map { data -> JSONValue? in
            guard case .object(let fields) = try JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
            return fields["id"]
        }
        #expect(ids == [.string("c-1"), .string("c-2")])
    }

    @Test("unload sends retiredJar only when given, as the jar's path")
    func unloadRetiredJar() async throws {
        let transport = ScriptedTransport { _ in Data(#"{"id":"c-1","ok":{"unloaded":false}}"#.utf8) }
        let service = ExtensionService(transport: transport)
        let jar = URL(filePath: "/data/jars/example-2-abcd1234.jar")
        #expect(try await service.unload(packageName: "example", retiredJar: jar) == false)
        _ = try await service.unload(packageName: "example")
        let arguments = try await transport.sentRequests.map { data -> JSONValue? in
            guard case .object(let fields) = try JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
            return fields["args"]
        }
        #expect(arguments == [
            .object(["packageName": .string("example"), "retiredJar": .string(jar.path)]),
            .object(["packageName": .string("example")]),   // earlier callers: the key is left out, not null
        ])
    }
}

// MARK: - The page image provider

@Suite("Page image provider")
struct ProviderTests {
    private let page0 = PageRef(source: source1, chapterURL: "/chapter/alpha-1", page: Page(index: 0, url: "", imageUrl: "\(Placeholder.base)/img/0.png"))

    @Test("the cache key is built from the page's identity and does not change")
    func cacheKey() {
        // Pinned value, computed independently with SHA-256 of "<source>\n<chapter url>\n<index>".
        #expect(page0.cacheKey == "a995deb11f5240bce4d67bc5cfb575103b26e040258fb097fc88ca356910ed2d")
        let next = PageRef(source: source1, chapterURL: "/chapter/alpha-1", page: Page(index: 1))
        #expect(next.cacheKey == "b85dffbd3273e4fbec13756ecf56f1f5ef97ceac2fe50272c1f1827ce39edef5")
        // The image address is not part of the identity: a new signed address is the same page.
        let moved = PageRef(source: source1, chapterURL: "/chapter/alpha-1", page: Page(index: 0, url: "x", imageUrl: "https://elsewhere/0.png"))
        #expect(moved.cacheKey == page0.cacheKey)
    }

    @Test("the Java provider asks the host and returns a file with the key")
    func javaProvider() async throws {
        let destination = URL(fileURLWithPath: "\(Placeholder.dest)/p0.png")
        let image = try await withFixture("24-page-image") { service in
            try await JavaPageImageProvider(service: service).image(for: page0, saveTo: destination)
        }
        #expect(image.file == destination)
        #expect(image.contentType == "image/png")
        #expect(image.cacheKey == page0.cacheKey)
    }
}
