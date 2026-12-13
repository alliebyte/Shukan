//
//  BrowseView.swift
//  Shukan
//
//  The Browse tab: the sources of the installed extensions, grouped by language. Each
//  extension is loaded on its own (BrowseModel), so a broken or missing one shows its own
//  message with a way forward and never blocks the others. The Extensions button and the
//  empty state's button open Extensions. Downloads is a disabled placeholder until M16.
//

import ShukanBridge
import ShukanExtensions
import SwiftUI

struct BrowseView: View {
    @Environment(ExtensionsModel.self) private var extensions
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @State private var browse: BrowseModel?
    @State private var showingExtensions = false
    @State private var settingsRow: SourceRow?

    var body: some View {
        NavigationStack {
            List {
                if let browse {
                    ForEach(browse.sections, id: \.language) { section in
                        Section(section.title) {
                            ForEach(section.rows) { row in
                                NavigationLink(value: row) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row.source.name)
                                        Text(row.extensionName)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .accessibilityElement(children: .combine)
                                }
                                .contextMenu {
                                    if row.source.isConfigurable {
                                        Button("Source Settings", systemImage: "gearshape") {
                                            settingsRow = row
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if !browse.problems.isEmpty {
                        Section("Needs attention") {
                            ForEach(browse.problems, id: \.record.packageName) { problem in
                                problemRow(problem.record, problem.state, browse: browse)
                            }
                        }
                    }
                }
            }
            .overlay { emptyState }
            .mainScreen("Browse")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Downloads", systemImage: "arrow.down.circle") {}
                        .disabled(true)
                    Button("Extensions", systemImage: "puzzlepiece.extension") {
                        showingExtensions = true
                    }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            .navigationDestination(isPresented: $showingExtensions) {
                ExtensionsView()
            }
            .navigationDestination(for: SourceRow.self) { row in
                SourceView(row: row)
            }
            .sheet(item: $settingsRow) { row in
                SourceSettingsView(source: row.source)
            }
            .refreshable {
                browse?.refresh(installed: extensions.installed, missingJars: extensions.missingJars, showAdult: showAdult, busy: extensions.working)
            }
        }
        .task {
            if browse == nil {
                browse = BrowseModel.live(extensions)
            }
            await extensions.loadSaved()
            sync()
        }
        .onChange(of: extensions.installed) { sync() }
        .onChange(of: extensions.missingJars) { sync() }
        .onChange(of: extensions.working) { sync() }
        .onChange(of: showAdult) { sync() }
    }

    private func sync() {
        browse?.sync(installed: extensions.installed, missingJars: extensions.missingJars, showAdult: showAdult, busy: extensions.working)
    }

    private func problemRow(_ record: InstalledExtension, _ state: BrowseModel.ExtensionState, browse: BrowseModel) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(record.name)
                switch state {
                case .failed(let message):
                    Text(message).font(.caption).foregroundStyle(.orange)
                case .missingFile:
                    Text("Its file is missing. Reinstall it from Extensions to use its sources.")
                        .font(.caption).foregroundStyle(.orange)
                case .loading, .loaded:
                    EmptyView()
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if case .failed = state {
                Button("Try Again") { browse.retry(record) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text("Try \(record.name) again"))
            }
            Button("Extensions") { showingExtensions = true }
                .buttonStyle(.bordered)
                .accessibilityLabel(Text("Open Extensions for \(record.name)"))
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if let browse, browse.sections.isEmpty, browse.problems.isEmpty {
            if extensions.installed.isEmpty, extensions.isPreparingBundled {
                ProgressView("Setting up sources…")
            } else if extensions.installed.isEmpty {
                ContentUnavailableView {
                    Label("No sources yet", systemImage: "globe")
                } description: {
                    Text("Install extensions to get sources.")
                } actions: {
                    Button("Extensions") { showingExtensions = true }
                        .buttonStyle(.borderedProminent)
                }
            } else if browse.isLoading {
                ProgressView("Loading sources…")
            } else if !showAdult, extensions.installed.contains(where: { $0.contentWarning.isAdult }) {
                ContentUnavailableView {
                    Label("No sources to show", systemImage: "globe")
                } description: {
                    Text("Your installed extensions have adult content, which is hidden. You can show it in Settings › Extensions.")
                } actions: {
                    Button("Extensions") { showingExtensions = true }
                        .buttonStyle(.bordered)
                }
            } else {
                ContentUnavailableView {
                    Label("No sources yet", systemImage: "globe")
                } description: {
                    Text("Your extensions offered no sources Browse can show. Open Extensions to check them.")
                } actions: {
                    Button("Extensions") { showingExtensions = true }
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

#Preview {
    BrowseView()
        .environment(ExtensionsModel.live())
}

extension BrowseModel {
    static func live(_ model: ExtensionsModel) -> BrowseModel {
        BrowseModel { record in
            // The shared startup does not propagate this task's cancellation, so
            // check explicitly before dispatching the load to the host.
            let service = try await HostRuntime.shared.start().task.value.service
            try Task.checkCancellation()
            return try await service.load(jar: model.jar(of: record),
                                          sha256: record.convertedFromAPK == true ? record.sha256 : nil)
        }
    }
}
