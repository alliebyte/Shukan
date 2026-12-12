//
//  SettingsView.swift
//  Shukan
//
//  Settings arrive with the features they control.
//

import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Settings arrive with the features they control.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    NavigationLink("Appearance") {
                        List {
                            NavigationLink("App Icon") { AppIconView() }
                        }
                        .navigationTitle("Appearance")
                    }
                    NavigationLink("Library") { LibrarySettingsView() }
                    NavigationLink("Updates") { UpdatesSettingsView() }
                    NavigationLink("Search") {
                        SearchSettingsView()
                    }
                    NavigationLink("Extensions") {
                        ExtensionSettingsView()
                    }
                }
                Section("Developer") {
                    NavigationLink("Bridge diagnostics") {
                        BridgeDiagnosticsView()
                    }
                }
                Section("About") {
                    LabeledContent("Version", value: version)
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

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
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
        .navigationBarTitleDisplayMode(.inline)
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
