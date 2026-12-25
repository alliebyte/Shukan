//
//  SettingsView.swift
//  Shukan
//

import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { ReaderSettingsView() } label: { Label("Reader", systemImage: "book") }
                    NavigationLink { LibrarySettingsView() } label: { Label("Library", systemImage: "books.vertical") }
                    NavigationLink { UpdatesSettingsView() } label: { Label("Updates", systemImage: "arrow.clockwise") }
                    NavigationLink { DownloadSettingsView() } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                    NavigationLink { SearchSettingsView() } label: { Label("Search", systemImage: "magnifyingglass") }
                    NavigationLink { StorageView() } label: { Label("Storage", systemImage: "internaldrive") }
                }
                Section("Extensions") {
                    NavigationLink {
                        ExtensionSettingsView()
                    } label: {
                        LabeledContent("Adult Content") { Text(showAdult ? "On" : "Off") }
                    }
                }
                Section("Appearance") {
                    NavigationLink { AppIconView() } label: { Label("App Icon", systemImage: "app") }
                }
                Section("Developer") {
                    NavigationLink("Bridge diagnostics") { BridgeDiagnosticsView() }
                    Toggle("Always Show First-Install Cards", isOn: $alwaysShowGuides)
                    #if DEBUG
                    NavigationLink("Page Image Timings") {
                        Form { ReaderTimingSettings() }.navigationTitle("Page Image Timings").pushedScreen()
                    }
                    #endif
                }
                Section("About") {
                    LabeledContent("Version", value: version)
                    LabeledContent("Branch", value: Self.branch)
                    NavigationLink("Privacy & Storage") {
                        List {
                            Text("Your library, including covers and chapter lists, reading history and reader settings are stored on this device and don’t sync.")
                            Text("Local files stay in Shūkan’s folder in the Files app: on this device, or in iCloud Drive, which Apple syncs between your devices. Removing a series from your library never deletes its files.")
                            Text("Browsing, updates and reading contact repositories and sources. Extensions can make network requests. Reader page files are temporary and removed when you leave a chapter.")
                            Text("Downloaded chapters stay on this device until you delete them in Settings > Storage, remove their series from your library, or finish reading them with Delete After Reading turned on.")
                        }
                        .navigationTitle("Privacy & Storage")
                        .pushedScreen()
                    }
                    NavigationLink("Open-source licenses") {
                        LicenseNoticesView()
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }

    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @AppStorage(ExtensionSettings.alwaysShowGuidesKey) private var alwaysShowGuides = false
    /// The version being worked on. TestFlight builds keep an older `CFBundleShortVersionString`.
    private var version: String { Bundle.main.infoDictionary?["ShukanVersion"] as? String ?? "?" }
    /// Written by `tools/check-app-inputs.sh`: the branch this build came from, or its release tag.
    private static let branch = Bundle.main.url(forResource: "Branch", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "?"
}

private struct LicenseNoticesView: View {
    var body: some View {
        List {
            if let notice = Bundle.main.url(forResource: "NOTICE", withExtension: "txt") {
                noticeText(notice)
            }
            if let legal = Bundle.main.resourceURL?.appendingPathComponent("jre/legal") {
                ForEach(entries(in: legal), id: \.self) { module in
                    Section(module.lastPathComponent) {
                        ForEach(entries(in: module), id: \.self) { file in
                            NavigationLink(file.lastPathComponent) {
                                ScrollView { noticeText(file).padding() }
                                    .navigationTitle(file.lastPathComponent)
                                    .navigationBarTitleDisplayMode(.inline)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Open-source licenses")
        .pushedScreen()
    }

    private func entries(in directory: URL) -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )
        return (files ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func noticeText(_ file: URL) -> some View {
        Text(verbatim: (try? String(contentsOf: file, encoding: .utf8)) ?? "")
            .font(.footnote)
            .textSelection(.enabled)
    }
}

#Preview {
    SettingsView()
}
