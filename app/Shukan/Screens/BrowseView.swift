//
//  BrowseView.swift
//  Shukan
//
//  The Browse tab: the sources of the installed extensions, grouped by language. Each
//  extension is loaded on its own (BrowseModel), so a broken or missing one shows its own
//  message with a way forward and never blocks the others. The Languages button switches
//  languages' sources on and off; English, Japanese, the device's languages and
//  multi-language sources are on until changed. The Extensions button and the
//  empty state's button open Extensions. The Downloads button opens the download queue.
//

import ShukanBridge
import ShukanExtensions
import SwiftUI

struct BrowseView: View {
    @Environment(ExtensionsModel.self) private var extensions
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @AppStorage(ExtensionSettings.sourceLanguagesKey) private var storedSourceLanguages = ""
    @State private var browse: BrowseModel?
    @State private var showingExtensions = false
    @State private var settingsRow: SourceRow?

    private var isPadRegular: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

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
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let browse, showsAddSourceGuide(browse) {
                    AddSourceGuide()
                        .padding(.horizontal, horizontalSizeClass == .regular ? 20 : 16)
                        .padding(.top, isPadRegular ? -48 : 4)
                        .padding(.bottom, 8)
                        .background(Color(uiColor: .systemGroupedBackground))
                }
            }
            .overlay { emptyState }
            .mainScreen("Browse")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let browse {
                        NavigationLink {
                            SourceLanguagesView(browse: browse)
                        } label: {
                            Label("Languages", systemImage: "character.bubble")
                        }
                    }
                    NavigationLink {
                        DownloadsView()
                    } label: {
                        Label("Downloads", systemImage: "arrow.down.circle")
                    }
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
            applyLanguageFilter()
            await extensions.loadSaved()
            sync()
        }
        .onChange(of: extensions.installed) { sync() }
        .onChange(of: extensions.missingJars) { sync() }
        .onChange(of: extensions.working) { sync() }
        .onChange(of: showAdult) { sync() }
        .onChange(of: storedSourceLanguages) { applyLanguageFilter() }
    }

    private func sync() {
        browse?.sync(installed: extensions.installed, missingJars: extensions.missingJars, showAdult: showAdult, busy: extensions.working)
    }

    /// The guide at the top of the list for the built-in extension, while the user has
    /// installed no extension of their own. Hidden while its sources are still loading (the
    /// empty state covers that wait), when every installed extension is adult-hidden, or when
    /// every source is hidden by language.
    private func showsAddSourceGuide(_ browse: BrowseModel) -> Bool {
        !extensions.installed.isEmpty
            && !extensions.hasUserInstalledExtension
            && !browse.visible.isEmpty
            && !browse.sections.isEmpty
            && !browse.isLoading
    }

    /// The stored source languages, applied without reloading any extension: filtering is
    /// only how the loaded sources are listed.
    private func applyLanguageFilter() {
        browse?.shownLanguages = ExtensionSettings.sourceLanguages(from: storedSourceLanguages)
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
            // Languages before adult content: loaded sources hidden only by language can be
            // switched back on, so that remedy is offered even if a hidden adult extension
            // is also installed (see SourceListEmptyReason).
            switch SourceListEmptyReason.resolve(
                installedCount: extensions.installed.count,
                isLoading: browse.isLoading,
                showAdult: showAdult,
                hasAdultInstalled: extensions.installed.contains(where: { $0.contentWarning.isAdult }),
                hiddenByLanguageCount: browse.hiddenByLanguageCount
            ) {
            case .noInstalledExtensions:
                if extensions.isPreparingBundled {
                    ProgressView("Setting up sources…")
                } else {
                    ContentUnavailableView {
                        Label("No sources yet", systemImage: "globe")
                    } description: {
                        Text("Install extensions to get sources.")
                    } actions: {
                        Button("Extensions") { showingExtensions = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
            case .loading:
                ProgressView("Loading sources…")
            case .languagesHidden:
                ContentUnavailableView {
                    Label("No sources to show", systemImage: "globe")
                } description: {
                    Text("All your installed sources are in languages that are switched off. Choose more in Languages.")
                } actions: {
                    NavigationLink {
                        SourceLanguagesView(browse: browse)
                    } label: {
                        Text("Languages")
                    }
                    .buttonStyle(.bordered)
                }
            case .adultContentHidden:
                ContentUnavailableView {
                    Label("No sources to show", systemImage: "globe")
                } description: {
                    Text("Your installed extensions have adult content, which is hidden. You can show it in Settings › Extensions.")
                } actions: {
                    Button("Extensions") { showingExtensions = true }
                        .buttonStyle(.bordered)
                }
            case .noSourcesOffered:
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

/// How to get more sources than the built-in extension's, shown at the top directly under
/// the Extensions toolbar button until the user installs an extension of their own.
private struct AddSourceGuide: View {
    var body: some View {
        ToolbarGuideCard(
            title: "More sources",
            systemImage: "puzzlepiece.extension",
            message: "Sources come from installed extensions. Open Extensions to install more extensions, or add a repository there to see extensions from other repositories.",
            arrowTrailingOffset: 54
        )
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
