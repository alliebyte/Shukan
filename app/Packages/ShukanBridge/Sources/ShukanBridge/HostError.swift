// SPDX-License-Identifier: MPL-2.0

import Foundation

/// An `error` answer from the host (docs/bridge-contract.md section 6). The app writes its own
/// user-facing wording from `code`; `message` is for logs.
public struct HostError: Error, Hashable, Sendable, Decodable {
    public enum Code: Hashable, Sendable {
        case invalidArguments, unknownMethod, notInitialized, contractMismatch
        case sourceNotFound, extensionInvalid, extensionFailed, unsupported
        case http, network, cloudflare, cancelled, timeout
        case `internal`
        /// A code from a newer host that this app does not know.
        case other(String)

        init(rawValue: String) {
            switch rawValue {
            case "invalidArguments": self = .invalidArguments
            case "unknownMethod": self = .unknownMethod
            case "notInitialized": self = .notInitialized
            case "contractMismatch": self = .contractMismatch
            case "sourceNotFound": self = .sourceNotFound
            case "extensionInvalid": self = .extensionInvalid
            case "extensionFailed": self = .extensionFailed
            case "unsupported": self = .unsupported
            case "http": self = .http
            case "network": self = .network
            case "cloudflare": self = .cloudflare
            case "cancelled": self = .cancelled
            case "timeout": self = .timeout
            case "internal": self = .internal
            default: self = .other(rawValue)
            }
        }
    }

    public let code: Code
    public let message: String
    /// `http`, `cloudflare`: the HTTP status.
    public let status: Int?
    /// `cloudflare`: the address that answered with the check.
    public let url: String?
    /// `network`: `dns`, `connect`, `timeout`, `tls` or `other`.
    public let kind: String?
    /// `invalidArguments`: which argument.
    public let argument: String?
    /// `extensionFailed`, `internal`: the exception's class name.
    public let exception: String?
    /// `extensionFailed`, `internal`: the failure and its causes with a few frames each, for logs.
    public let stack: [String]?
    /// `sourceNotFound`: the ID that was asked for.
    public let sourceId: String?
    /// `contractMismatch`: the version the app speaks and the one the host speaks.
    public let app: Int?
    public let host: Int?

    private enum CodingKeys: String, CodingKey {
        case code, message, status, url, kind, argument, exception, stack, sourceId, app, host
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = Code(rawValue: try c.decode(String.self, forKey: .code))
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        status = try c.decodeIfPresent(Int.self, forKey: .status)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        argument = try c.decodeIfPresent(String.self, forKey: .argument)
        exception = try c.decodeIfPresent(String.self, forKey: .exception)
        stack = try c.decodeIfPresent([String].self, forKey: .stack)
        sourceId = try c.decodeIfPresent(String.self, forKey: .sourceId)
        app = try c.decodeIfPresent(Int.self, forKey: .app)
        host = try c.decodeIfPresent(Int.self, forKey: .host)
    }
}

/// Everything `ExtensionService` can throw.
public enum ExtensionServiceError: Error, Sendable {
    /// The host answered with an `error`.
    case host(HostError)
    /// The VM or the call could not be reached.
    case transport(any Error)
    /// The host answered something this contract does not describe, or the request could not be built.
    case decoding(String)
    /// The calling task was cancelled, or the host reported `cancelled`.
    case cancelled
}
