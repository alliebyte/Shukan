//
//  JNIHostTransport.swift
//  Shukan
//
//  The real transport to the Kotlin host: request documents go into the Java VM through the C
//  glue (ShukanJava.c) and the answers come back. The glue blocks the calling thread, so every
//  call is made on a Dispatch thread, never on the Swift concurrency pool or the main thread.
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

    private func run(_ request: Data, control: Bool) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                #if DEBUG
                let began = ProcessInfo.processInfo.systemUptime
                #endif
                var text = request
                text.append(0)   // the glue takes a NUL-terminated string
                var response: UnsafeMutablePointer<CChar>?
                let status = text.withUnsafeBytes { raw in
                    shukan_java_call(raw.bindMemory(to: CChar.self).baseAddress, control ? 1 : 0, &response)
                }
                guard let response else {
                    continuation.resume(throwing: Failure(description: "the Java call returned no answer"))
                    return
                }
                defer { shukan_java_free(response) }
                let answer = Data(bytes: response, count: strlen(response))
                #if DEBUG
                Self.log(request: request, answer: answer, began: began, ended: ProcessInfo.processInfo.systemUptime)
                #endif
                if status == 0 {
                    continuation.resume(returning: answer)
                } else {
                    continuation.resume(throwing: Failure(description: String(decoding: answer, as: UTF8.self)))
                }
            }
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
