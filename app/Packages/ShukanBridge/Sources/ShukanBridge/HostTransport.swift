// SPDX-License-Identifier: MPL-2.0

import Foundation

/// How requests reach the Kotlin host: one request document in, one response document out
/// (docs/bridge-contract.md section 2). The app's real transport calls into the Java VM; tests
/// use one that replays recorded responses.
public protocol HostTransport: Sendable {
    /// Sends a request and waits for its response. Calls may overlap.
    func send(_ request: Data) async throws -> Data

    /// Sends a control request (`host.cancel`). It must be served even when every worker is busy
    /// with slow calls, so it must not queue behind `send`.
    func sendControl(_ request: Data) async throws -> Data
}
