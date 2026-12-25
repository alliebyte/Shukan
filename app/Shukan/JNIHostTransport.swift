//
//  JNIHostTransport.swift
//  Shukan
//
//  The real transport to the Kotlin host: request documents go into the Java VM through the C
//  glue (ShukanJava.c) and the answers come back on a thread of the glue. No thread of the app
//  waits meanwhile: Dispatch has 64 for everybody, and calls to a site that does not answer once
//  used them all, so that not even their own cancelling could run.
//

import Foundation
import ShukanBridge

nonisolated struct JNIHostTransport: HostTransport {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    func send(_ request: Data) async throws -> Data {
        try await run(request, control: false)
    }

    func sendControl(_ request: Data) async throws -> Data {
        try await run(request, control: true)
    }

    /// What the glue keeps while a call is running.
    private final class Pending: Sendable {
        let request: Data
        let began = ProcessInfo.processInfo.systemUptime
        let continuation: CheckedContinuation<Data, any Error>

        init(request: Data, continuation: CheckedContinuation<Data, any Error>) {
            self.request = request
            self.continuation = continuation
        }
    }

    private func run(_ request: Data, control: Bool) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let pending = Unmanaged.passRetained(Pending(request: request, continuation: continuation))
            var text = request
            text.append(0)   // the glue takes a NUL-terminated string
            text.withUnsafeBytes { raw in
                shukan_java_call_async(raw.bindMemory(to: CChar.self).baseAddress, control ? 1 : 0, { context, status, response in
                    guard let context else { return }
                    let pending = Unmanaged<Pending>.fromOpaque(context).takeRetainedValue()
                    JNIHostTransport.finish(pending, status: status, response: response)
                }, pending.toOpaque())
            }
        }
    }

    private static func finish(_ pending: Pending, status: Int32, response: UnsafeMutablePointer<CChar>?) {
        guard let response else {
            pending.continuation.resume(throwing: Failure(description: "the Java call returned no answer"))
            return
        }
        defer { shukan_java_free(response) }
        let answer = Data(bytes: response, count: strlen(response))
        #if DEBUG
        log(request: pending.request, answer: answer, began: pending.began, ended: ProcessInfo.processInfo.systemUptime)
        #endif
        if status == 0 {
            pending.continuation.resume(returning: answer)
        } else {
            pending.continuation.resume(throwing: Failure(description: String(decoding: answer, as: UTF8.self)))
        }
    }

    #if DEBUG
    /// One line per call: when it was handed to the glue and when it came back (seconds of uptime),
    /// and how long the host itself reports. Overlapping calls show as overlapping windows.
    private static func log(request: Data, answer: Data, began: TimeInterval, ended: TimeInterval) {
        let method = (try? JSONSerialization.jsonObject(with: request) as? [String: Any])?["method"] as? String ?? "?"
        let host = (try? JSONSerialization.jsonObject(with: answer) as? [String: Any])?["elapsedMs"] as? Int
        let from = String(format: "%.3f", began), to = String(format: "%.3f", ended)
        print("[bridge] \(method) from \(from) s to \(to) s (\(Int((ended - began) * 1000)) ms, host \(host.map(String.init) ?? "?") ms)")
    }
    #endif
}
