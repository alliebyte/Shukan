// SPDX-License-Identifier: MPL-2.0

#if DEBUG
import ShukanBridge
import SwiftUI

/// Only the latest chapter. No page identities, paths or URLs leave the reader.
@MainActor @Observable final class ReaderTimings {
    static let key = "debug.readerTimings"
    static var latest: ReaderTimings?
    var fetch: [Double] = []
    var decode: [Double] = []

    nonisolated static func milliseconds(_ elapsed: Duration) -> Double {
        let parts = elapsed.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    func recordFetch(_ elapsed: Duration) {
        fetch.append(Self.milliseconds(elapsed))
    }
}

struct TimedImages: PageImageProvider {
    let provider: any PageImageProvider
    let timings: ReaderTimings

    nonisolated func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage {
        let start = ContinuousClock.now
        let image = try await provider.image(for: page, saveTo: destination)
        let elapsed = start.duration(to: .now)
        if !Task.isCancelled { await timings.recordFetch(elapsed) }
        return image
    }
}

struct ReaderTimingSettings: View {
    @AppStorage(ReaderTimings.key) private var enabled = false

    var body: some View {
        Section {
            Toggle("Measure Page Images", isOn: $enabled)
                .onChange(of: enabled) { if !enabled { ReaderTimings.latest = nil } }
            if enabled, let timings = ReaderTimings.latest {
                summary("Fetch", timings.fetch)
                summary("Decode", timings.decode)
            }
        } footer: {
            Text("Open a chapter, then return here for the latest chapter’s successful fetch and decode times. Shows sample count, median and p95 in milliseconds. Results stay in memory.")
        }
    }

    private func summary(_ title: LocalizedStringKey, _ values: [Double]) -> some View {
        let sorted = values.sorted()
        let n = sorted.count
        return LabeledContent(title) {
            if n > 0 {
                let median = (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
                let p95 = sorted[Int(ceil(Double(n) * 0.95)) - 1]
                Text("\(n) · \(median, specifier: "%.1f") / \(p95, specifier: "%.1f") ms")
                    .monospacedDigit()
            } else {
                Text("No samples")
            }
        }
    }
}
#endif
