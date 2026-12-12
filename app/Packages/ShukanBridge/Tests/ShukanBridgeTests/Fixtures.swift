// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

/// Values the fixtures' placeholders stand for in these tests (docs/bridge-fixtures/README.md).
enum Placeholder {
    static let base = "http://127.0.0.1:50000"
    static let jar = "/tmp/shukan-test/contract-test-extension.jar"
    static let data = "/tmp/shukan-test/data"
    static let dest = "/tmp/shukan-test/images"

    static func substitute(_ text: String) -> String {
        text.replacingOccurrences(of: "${BASE}", with: base)
            .replacingOccurrences(of: "${JAR}", with: jar)
            .replacingOccurrences(of: "${DATA}", with: data)
            .replacingOccurrences(of: "${DEST}", with: dest)
    }
}

let source1 = SourceID("9091755477894373440")
let source2 = SourceID("1300249808788008133")

enum FixtureError: Error { case missing(String), notAnObject(String) }

/// The shared request/response files of docs/bridge-fixtures, found relative to this file.
enum Fixtures {
    static let directory: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }   // file, ShukanBridgeTests, Tests, ShukanBridge, Packages, app
        return url.appending(path: "docs/bridge-fixtures")
    }()

    static func text(_ name: String, _ kind: String) throws -> String {
        let file = directory.appending(path: "\(name).\(kind).json")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw FixtureError.missing(file.path) }
        return Placeholder.substitute(text)
    }

    static func json(_ name: String, _ kind: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text(name, kind).utf8))
    }

    /// The `ok` part of a response fixture.
    static func ok(_ name: String) throws -> JSONValue {
        guard case .object(let fields) = try json(name, "response"), let ok = fields["ok"] else { throw FixtureError.notAnObject(name) }
        return ok
    }

    static var all: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(".request.json") }.map { String($0.dropLast(".request.json".count)) }.sorted()
    }
}

/// A request without its `id` (the Swift side numbers its own calls).
private func withoutID(_ value: JSONValue) -> JSONValue {
    guard case .object(var fields) = value else { return value }
    fields["id"] = nil
    return .object(fields)
}

/// Serves one fixture's recorded response, and checks that the request the service built is the
/// fixture's request (compared as JSON, not as text, and ignoring `id`).
actor ReplayHostTransport: HostTransport {
    let name: String
    private let checkRequest: Bool
    private let expected: JSONValue
    private let responseText: String
    private(set) var requests: [Data] = []
    private(set) var controlRequests: [Data] = []
    private(set) var mismatches: [String] = []

    init(_ name: String, checkRequest: Bool = true) throws {
        self.name = name
        self.checkRequest = checkRequest
        expected = try Fixtures.json(name, "request")
        responseText = try Fixtures.text(name, "response")
    }

    func send(_ request: Data) async throws -> Data {
        requests.append(request)
        let received = try JSONDecoder().decode(JSONValue.self, from: request)
        if checkRequest, withoutID(received) != withoutID(expected) {
            mismatches.append("sent:     \(String(decoding: request, as: UTF8.self))\nexpected: \(expected)")
        }
        guard case .object(let fields) = received, case .string(let id)? = fields["id"] else { return Data() }
        // The service numbers its calls itself, so the recorded answer is given the same id.
        var answer = try #require(try JSONSerialization.jsonObject(with: Data(responseText.utf8)) as? [String: Any])
        answer["id"] = id
        return try JSONSerialization.data(withJSONObject: answer)
    }

    func sendControl(_ request: Data) async throws -> Data {
        controlRequests.append(request)
        return Data(#"{"ok":{"cancelled":true}}"#.utf8)
    }

    /// Exactly one request was sent and it was the fixture's.
    func verify(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(requests.count == 1, "\(name): expected one request, saw \(requests.count)", sourceLocation: sourceLocation)
        #expect(mismatches.isEmpty, "\(name): request differs from the fixture:\n\(mismatches.joined(separator: "\n"))", sourceLocation: sourceLocation)
    }
}

/// Runs `body` against a service backed by the fixture, then checks the request it sent.
/// A failure thrown by `body` is rethrown after the check.
func withFixture<T: Sendable>(
    _ name: String, checkRequest: Bool = true,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ body: (ExtensionService) async throws -> T
) async throws -> T {
    let replay = try ReplayHostTransport(name, checkRequest: checkRequest)
    let service = ExtensionService(transport: replay)
    let outcome: Result<T, any Error>
    do { outcome = .success(try await body(service)) } catch { outcome = .failure(error) }
    await replay.verify(sourceLocation: sourceLocation)
    return try outcome.get()
}

/// Runs `body`, which must fail with an error from the host, and returns that error.
func hostError(
    _ name: String, checkRequest: Bool = true,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ body: (ExtensionService) async throws -> some Sendable
) async throws -> HostError {
    do {
        _ = try await withFixture(name, checkRequest: checkRequest, sourceLocation: sourceLocation, body)
    } catch ExtensionServiceError.host(let error) {
        return error
    }
    Issue.record("\(name): expected an error from the host", sourceLocation: sourceLocation)
    throw FixtureError.missing(name)
}
