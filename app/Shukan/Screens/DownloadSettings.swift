// SPDX-License-Identifier: MPL-2.0
//
//  Settings › Downloads: new chapters of library series downloading on their own, and finished
//  chapters being deleted. Both start off.
//

import SwiftUI

/// The user's download choices, kept on this device.
struct DownloadSettings: Equatable {
    static let downloadNewKey = "downloads.downloadNew"
    static let wifiOnlyKey = "downloads.automaticWiFiOnly"
    static let deleteFinishedKey = "downloads.deleteFinished"

    var downloadNew = false
    var wifiOnly = true
    var deleteFinished = false

    static func current(from defaults: UserDefaults = .standard) -> DownloadSettings {
        DownloadSettings(
            downloadNew: defaults.bool(forKey: downloadNewKey),
            wifiOnly: defaults.object(forKey: wifiOnlyKey) == nil || defaults.bool(forKey: wifiOnlyKey),
            deleteFinished: defaults.bool(forKey: deleteFinishedKey)
        )
    }
}

struct DownloadSettingsView: View {
    @Environment(LibraryStore.self) private var library
    @AppStorage(DownloadSettings.downloadNewKey) private var downloadNew = false
    @AppStorage(DownloadSettings.wifiOnlyKey) private var wifiOnly = true
    @AppStorage(DownloadSettings.deleteFinishedKey) private var deleteFinished = false

    var body: some View {
        Form {
            Section {
                Toggle("Download New Chapters", isOn: $downloadNew)
                if downloadNew {
                    Toggle("Only on Wi-Fi", isOn: $wifiOnly)
                }
            } footer: {
                Text("When an update finds new chapters of a series in your library, they download while Shūkan is open. Chapters you download yourself use any connection.")
            }
            Section {
                Toggle("Delete After Reading", isOn: $deleteFinished)
            } footer: {
                Text("Deletes a chapter's download when you finish it and leave it. Bookmarked chapters are kept, and so is your reading progress.")
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: wifiOnly) { library.downloads.conditionsChanged() }
    }
}

#Preview {
    let library = try! LibraryStore(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
    NavigationStack { DownloadSettingsView() }
        .environment(library)
}
