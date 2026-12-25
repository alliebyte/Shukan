//
//  HostRuntime.swift
//  Shukan
//
//  The one Java VM and host of the process, shared by the installer (which checks jars through
//  `extension.inspect`) and the diagnostics screen. The VM can be started only once per process
//  and `host.init` is called once, so the first user starts both and later ones reuse them; a failed
//  start stays failed until the app restarts (in the Simulator without Java it always fails).
//

import Foundation
import ShukanBridge
import ShukanExtensions
import Synchronization
import UIKit

nonisolated final class HostRuntime: Sendable {
    static let shared = HostRuntime()

    /// The VM and the host after `host.init`.
    struct Startup: Sendable {
        let report: String
        let service: ExtensionService
        let info: HostInfo
    }

    private let startup = Mutex<Task<Startup, any Error>?>(nil)

    /// Starts the VM and the host the first time; `reused` says whether an earlier call did.
    func start() -> (task: Task<Startup, any Error>, reused: Bool) {
        startup.withLock { current in
            if let current { return (current, true) }
            let task = Task.detached(priority: .userInitiated) { () throws -> Startup in
                let start = JavaRuntime.start()
                guard start.status == 0 else { throw JNIHostTransport.Failure(description: start.report) }
                let service = ExtensionService(transport: JNIHostTransport())
                // Kept across launches: extension settings and the host's cookies (logins, Cloudflare
                // clearances).
                let dataFolder = URL.applicationSupportDirectory.appending(path: "Host", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
                let info = try await service.start(dataDirectory: dataFolder, persistentDirectory: dataFolder)
                Self.releaseMemoryWhenAsked()
                return Startup(report: start.report, service: service, info: info)
            }
            current = task
            return (task, false)
        }
    }

    /// The host gives memory back by itself after a pause (IdleMemory.kt). In the background there may be
    /// no time for a pause, and iOS ends the apps with the most memory first.
    private static func releaseMemoryWhenAsked() {
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.didReceiveMemoryWarningNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                DispatchQueue.global(qos: .userInitiated).async { shukan_java_release_memory() }
            }
        }
    }

    /// The host if something already started it, without starting it.
    func running() async -> ExtensionService? {
        guard let task = startup.withLock({ $0 }) else { return nil }
        return try? await task.value.service
    }
}

/// The installer's way to the host: starts the VM when a jar first needs checking, and says plainly
/// when it cannot be started. Unloading never starts it (nothing is loaded in a VM that is not running).
nonisolated struct AppExtensionHost: ExtensionHost {
    func inspect(jar: URL) async throws -> ExtensionInfo {
        try await service().inspect(jar: jar)
    }

    func convertAPK(_ apk: URL, to jar: URL, cache: URL, signingKey: String,
                    packageName: String, versionCode: Int) async throws -> ExtensionInfo {
        try await service().convertAPK(apk, to: jar, cache: cache, signingKey: signingKey,
                                       packageName: packageName, versionCode: versionCode)
    }

    private func service() async throws -> ExtensionService {
        do {
            return try await HostRuntime.shared.start().task.value.service
        } catch {
            throw ExtensionHostUnavailable(String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func unload(packageName: String, retiredJar: URL?) async throws -> Bool {
        guard let service = await HostRuntime.shared.running() else { return false }
        return try await service.unload(packageName: packageName, retiredJar: retiredJar)
    }
}
