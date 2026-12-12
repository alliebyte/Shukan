//
//  BridgeDiagnostics.swift
//  Shukan
//
//  Runs the whole chain on the device through ExtensionService, one step at a time: start the VM,
//  the Java self-test, then, with an installed extension (chosen on the screen), check its
//  signature, load it, popular, details and chapters, a chapter's pages, a page image through the
//  page image provider, four images at once, and a cancelled call. The VM is the app's shared one
//  (HostRuntime). The app bundles no extension. Each step is reported as
//  it finishes. A diagnostic, not a feature: reached from Settings › Developer, and removed or
//  hidden before the App Store release.
//

import Foundation
import ImageIO
import ShukanBridge

nonisolated struct DiagnosticStep: Identifiable, Sendable {
    let id: Int
    let title: String
    let ok: Bool
    let detail: String
    let milliseconds: Int
    /// A finished image on disk to show, if the step produced one.
    let imagePath: String?
}

/// An installed extension for the diagnostics to walk through.
nonisolated struct DiagnosticExtension: Hashable, Sendable {
    let name: String
    let jar: URL
    /// The signer recorded at install; nil for a jar given with `--extension` (Debug).
    let signingKey: String?
    var convertedJarSHA256: String? = nil
}

nonisolated enum BridgeDiagnostics {
    /// Runs the steps; the extension steps use `installed` (chosen on the screen) or are skipped.
    static func run(installed: DiagnosticExtension?) -> AsyncStream<DiagnosticStep> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                await execute(installed) { step in
                    print("[\(step.ok ? "ok" : "FAIL")] \(step.title) (\(step.milliseconds) ms)\n\(step.detail)")
                    continuation.yield(step)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct DiagnosticFailure: Error, CustomStringConvertible {
        let description: String
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case ExtensionServiceError.host(let host):
            var text = "\(host.code): \(host.message)"
            if let status = host.status { text += " [HTTP \(status)]" }
            return text
        case ExtensionServiceError.transport(let underlying): return "transport: \(underlying)"
        case ExtensionServiceError.decoding(let message): return "decoding: \(message)"
        case ExtensionServiceError.cancelled: return "cancelled"
        default: return "\(error)"
        }
    }

    private static func pixelSize(of path: String) -> String {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return "not an image the system can read" }
        return "\(width) x \(height) px"
    }

    private static func execute(_ installed: DiagnosticExtension?, _ report: @Sendable (DiagnosticStep) -> Void) async {
        var number = 0
        let clock = ContinuousClock()

        /// Times one step, turns a thrown error into a failed step, and returns the value on success.
        func step<T>(_ title: String, _ body: () async throws -> (value: T, detail: String, image: String?)) async -> T? {
            number += 1
            let began = clock.now
            do {
                let result = try await body()
                report(DiagnosticStep(id: number, title: title, ok: true, detail: result.detail,
                                      milliseconds: Int((clock.now - began) / .milliseconds(1)), imagePath: result.image))
                return result.value
            } catch {
                report(DiagnosticStep(id: number, title: title, ok: false, detail: describe(error),
                                      milliseconds: Int((clock.now - began) / .milliseconds(1)), imagePath: nil))
                return nil
            }
        }

        // 1. The VM and the host.
        guard let service = await step("Start the Java VM and host.init", {
            let (task, reused) = HostRuntime.shared.start()
            let startup = try await task.value
            let detail = (reused ? "Already running (started by an earlier run).\n" : "") + startup.report
                + "contract \(startup.info.contractVersion), host \(startup.info.hostVersion), Java \(startup.info.java)"
            return (startup.service, detail, nil)
        }) else { return }

        // 2. The Java self-test of M1d, still valid.
        _ = await step("Java self-test", {
            let text = JavaRuntime.runSelfTest()
            guard !text.contains("FAIL  ") else { throw JNIHostTransport.Failure(description: text) }
            let lines = text.split(separator: "\n")
            return ((), lines.last.map(String.init) ?? "no output", nil)
        })

        guard let installed else {
            _ = await step("extension steps", {
                ((), "Skipped: no extension is installed. Install one from Browse › Extensions; the app bundles none.", nil)
            })
            return
        }

        // 3. The installed extension's signature, checked without running its code: it must be
        // signed, every entry must match the signature, and the signer must be the one recorded at install.
        guard let jar = await step("extension.inspect", {
            let jar = installed.jar
            let info = try await service.inspect(jar: jar)
            if installed.convertedJarSHA256 != nil {
                let key = installed.signingKey.map { String($0.prefix(16)) } ?? "unknown"
                return (jar, "\(info.packageName) \(info.versionName) converted from an APK verified at install (signer \(key)…).", nil)
            }
            guard let key = info.signingKey else { throw DiagnosticFailure(description: "\(jar.lastPathComponent) is not signed") }
            if let recorded = installed.signingKey, key != recorded {
                throw DiagnosticFailure(description: "signed by \(key.prefix(16))…, but installed as signed by \(recorded.prefix(16))…")
            }
            let note = installed.signingKey == nil ? "" : ", as recorded at install"
            return (jar, "\(installed.name): \(info.packageName) \(info.versionName) (versionCode \(info.versionCode.map(String.init) ?? "none"))\nsigned by \(key.prefix(16))…\(note)", nil)
        }) else { return }

        // 4. A real extension.
        guard let loaded = await step("extension.load", {
            let loaded = try await service.load(jar: jar, sha256: installed.convertedJarSHA256)
            let names = loaded.sources.map { "\($0.name) (\($0.lang))" }.joined(separator: ", ")
            return (loaded, "\(loaded.info.packageName) \(loaded.info.versionName): \(names)", nil)
        }), let source = loaded.sources.first?.id else { return }

        // 5. Popular.
        guard let popular = await step("source.popular, page 1", {
            let page = try await service.popular(source, page: 1)
            let titles = page.mangas.prefix(6).map(\.title).joined(separator: "\n")
            return (page, "\(page.mangas.count) titles, next page: \(page.hasNextPage)\n\(titles)", nil)
        }), !popular.mangas.isEmpty else { return }

        // 6. Details and chapters of the first series (not a single chapter, if the list has both).
        let manga = popular.mangas.first { $0.url.hasPrefix("/series/") } ?? popular.mangas[0]
        guard let update = await step("source.mangaUpdate", {
            let update = try await service.mangaUpdate(source, manga: manga)
            let d = update.manga
            return (update, "\(d.title)\n\(update.chapters.count) chapters, status \(d.status.rawValue), genres: \(d.genres.prefix(4).joined(separator: ", "))", nil)
        }), let chapter = update.chapters.first else { return }

        // 7. Pages.
        guard let pages = await step("source.pages", {
            let pages = try await service.pages(source, chapter: chapter)
            return (pages, "\(chapter.name): \(pages.count) pages, first has image address: \(pages.first?.imageUrl != nil)", nil)
        }), !pages.isEmpty else { return }

        // 8. One image through the page image provider.
        let provider: any PageImageProvider = JavaPageImageProvider(service: service)
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "pages")
        func reference(_ index: Int) -> PageRef { PageRef(source: source, chapterURL: chapter.url, page: pages[index]) }
        func destination(_ ref: PageRef) -> URL { folder.appending(path: ref.cacheKey + ".img") }

        _ = await step("PageImageProvider, page 1", {
            let ref = reference(0)
            let image = try await provider.image(for: ref, saveTo: destination(ref))
            let size = (try? FileManager.default.attributesOfItem(atPath: image.file.path)[.size] as? Int) ?? 0
            return ((), "\(size) bytes, \(image.contentType ?? "no content type"), \(pixelSize(of: image.file.path))\nkey \(image.cacheKey.prefix(12))…", image.file.path)
        })

        // 9. Several at once: if the calls overlap, the total is well under the sum.
        let count = min(4, pages.count)
        if count > 1 {
            _ = await step("\(count) images at once", {
                let began = clock.now
                let times = try await withThrowingTaskGroup(of: Int.self) { group in
                    for index in 0..<count {
                        let ref = reference(index)
                        group.addTask {
                            let each = clock.now
                            _ = try await provider.image(for: ref, saveTo: folder.appending(path: "parallel-\(index).img"))
                            return Int((clock.now - each) / .milliseconds(1))
                        }
                    }
                    return try await group.reduce(into: [Int]()) { $0.append($1) }
                }
                let total = Int((clock.now - began) / .milliseconds(1))
                let sum = times.reduce(0, +)
                return ((), "wall time \(total) ms; each took \(times.sorted().map(String.init).joined(separator: ", ")) ms (sum \(sum) ms)", nil)
            })
        }

        // 10. Cancelling a call that is under way.
        _ = await step("cancel a running call", {
            let ref = reference(pages.count - 1)
            let began = clock.now
            let task = Task { try await provider.image(for: ref, saveTo: folder.appending(path: "cancelled.img")) }
            try await Task.sleep(for: .milliseconds(30))
            task.cancel()
            do {
                _ = try await task.value
                return ((), "finished before the cancel arrived (\(Int((clock.now - began) / .milliseconds(1))) ms), inconclusive", nil)
            } catch ExtensionServiceError.cancelled {
                let leftover = FileManager.default.fileExists(atPath: folder.appending(path: "cancelled.img").path)
                return ((), "cancelled after \(Int((clock.now - began) / .milliseconds(1))) ms; file left behind: \(leftover)", nil)
            }
        })

    }
}
