// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Why an address typed for a repository cannot be used.
public enum RepoAddressError: Error, Hashable, Sendable {
    case invalid
    /// `http://`: indexes are fetched over HTTPS only.
    case notHTTPS
}

/// Why fetching a repository's index failed.
public enum RepoFetchError: Error, Hashable, Sendable {
    /// No answer: offline, DNS, timeout, TLS. Carries `URLError.Code.rawValue`.
    case network(Int)
    /// The server answered with an error status.
    case http(Int)
    /// More than `RepoClient.maximumIndexSize`.
    case tooLarge
    /// The file arrived but is not a usable index.
    case index(RepoIndexError)
}

/// Fetches repository indexes.
public struct RepoClient: Sendable {
    /// A real index of about 1,400 extensions is 110 KB as protobuf and 1.5 MB as JSON; anything far
    /// larger is not an index.
    public static let maximumIndexSize = 32 * 1024 * 1024

    private let session: URLSession
    /// Debug builds of the app allow `http://` to this machine, for testing against a local copy.
    private let allowsLocalHTTP: Bool

    public init(session: URLSession = .shared, allowsLocalHTTP: Bool = false) {
        self.session = session
        self.allowsLocalHTTP = allowsLocalHTTP
    }

    /// Turns what the user typed into the index address. A missing scheme means `https://`.
    public func address(from text: String) throws(RepoAddressError) -> URL {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              let host = url.host(), !host.isEmpty else { throw .invalid }
        switch scheme {
        case "https":
            return url
        case "http":
            if allowsLocalHTTP && (host == "127.0.0.1" || host == "localhost") { return url }
            throw .notHTTPS
        default:
            throw .invalid
        }
    }

    /// The repository's index, found from the address the user gave, which may be the index
    /// itself (`index.pb` or `index.json`), the repository's `repo.json`, the repository's folder,
    /// or an old `index.min.json` beside a `repo.json`.
    public func resolve(_ address: URL, legacySigningKey: String? = nil) async throws(RepoFetchError) -> ResolvedRepo {
        var url = address
        var expectedKey: String?
        var legacyName: String?
        var legacyWebsite: URL?
        var triedRepoJSON = false
        var legacy: (data: Data, url: URL)?

        for _ in 0..<4 {
            let data: Data
            do {
                data = try await download(url)
            } catch {
                if case .http(404) = error {
                    if let legacy {
                        return try resolveLegacy(legacy.data, from: legacy.url, key: expectedKey ?? legacySigningKey,
                                                 name: legacyName, website: legacyWebsite)
                    }
                    if address.pathExtension.isEmpty {
                        if !triedRepoJSON {
                            url = address.appending(path: "repo.json")
                            triedRepoJSON = true
                            continue
                        }
                        if url == address.appending(path: "repo.json") {
                            url = address.appending(path: "index.min.json")
                            continue
                        }
                    }
                }
                throw error
            }
            let document: RepoDocument
            do {
                document = try RepoDocument.read(data, from: url)
            } catch {
                if !triedRepoJSON, url.pathExtension.isEmpty {
                    url = url.appending(path: "repo.json")
                    triedRepoJSON = true
                    continue
                }
                throw .index(error)
            }
            switch document {
            case .index(let index):
                if let expectedKey, expectedKey != index.signingKey { throw .index(.keyMismatch) }
                return ResolvedRepo(index: index, data: data, indexURL: url)
            case .pointer(let next, let key):
                guard isAllowed(next) else { throw .index(.notAnIndex) }
                if let expectedKey, let key, key != expectedKey { throw .index(.keyMismatch) }
                expectedKey = key ?? expectedKey
                triedRepoJSON = true
                url = next
            case .legacyMetadata(let key, let name, let website):
                if let key, let legacySigningKey, key != legacySigningKey { throw .index(.keyMismatch) }
                expectedKey = key
                legacyName = name
                legacyWebsite = website
                if let legacy {
                    return try resolveLegacy(legacy.data, from: legacy.url, key: key ?? legacySigningKey,
                                             name: name, website: website)
                }
                guard url.lastPathComponent != "index.min.json" else { throw .index(.notAnIndex) }
                triedRepoJSON = true
                url = url.deletingLastPathComponent().appending(path: "index.min.json")
            case .legacy:
                if triedRepoJSON {
                    if let expectedKey, let legacySigningKey, expectedKey != legacySigningKey {
                        throw .index(.keyMismatch)
                    }
                    return try resolveLegacy(data, from: url, key: expectedKey ?? legacySigningKey,
                                             name: legacyName, website: legacyWebsite)
                }
                legacy = (data, url)
                triedRepoJSON = true
                url = url.deletingLastPathComponent().appending(path: "repo.json")
            }
        }
        throw .index(.notAnIndex)
    }

    private func resolveLegacy(_ data: Data, from url: URL, key: String?,
                               name: String?, website: URL?) throws(RepoFetchError) -> ResolvedRepo {
        do {
            let index = try RepoIndex.decodeLegacy(data, from: url, signingKey: key.flatMap(RepoIndex.normalisedKey),
                                                   name: name, website: website)
            return ResolvedRepo(index: index, data: data, indexURL: url)
        } catch {
            throw .index(error)
        }
    }

    private func isAllowed(_ url: URL) -> Bool {
        (try? address(from: url.absoluteString)) != nil
    }

    private func download(_ url: URL) async throws(RepoFetchError) -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/json, application/x-protobuf, */*", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw .network(error.code.rawValue)
        } catch {
            throw .network(URLError.Code.unknown.rawValue)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw .http(http.statusCode)
        }
        guard data.count <= Self.maximumIndexSize else { throw .tooLarge }
        return data
    }
}

/// A repository's index and where it was finally found.
public struct ResolvedRepo: Hashable, Sendable {
    public var index: RepoIndex
    /// The raw repository response.
    public var data: Data
    /// The index's own address (after following `repo.json` and the like).
    public var indexURL: URL
}
