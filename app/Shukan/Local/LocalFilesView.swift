// SPDX-License-Identifier: MPL-2.0
//
//  LocalFilesView.swift
//  Shukan
//
//  Local Files, opened from Browse: the series in Shūkan's folder in the Files app, and Import to
//  copy files into it. Files another app opens in Shūkan arrive here too.
//

import ShukanBridge
import SwiftUI
import UniformTypeIdentifiers

/// Files and folders offered for import together.
struct ImportRequest: Identifiable, Equatable {
    let id = UUID()
    let files: [URL]
}

/// What one window is importing.
@Observable final class ImportInbox {
    /// Files another app asked Shūkan to open, until Local Files takes them.
    var incomingFiles: [URL] = []
    /// The import whose sheet is open. Files that arrive meanwhile wait in `incomingFiles`.
    var importing: ImportRequest?
}

/// Local Files in Browse's navigation.
struct LocalFilesRoute: Hashable {}

struct LocalFilesView: View {
    @Environment(ImportInbox.self) private var imports
    @Environment(\.scenePhase) private var scenePhase
    /// Nil until the folders have been read once.
    @State private var series: [Manga]?
    @State private var choosing = false
    /// Files and folders are chosen apart: a picker for both offers to open the folder it is
    /// showing, so one early tap would import everything in it.
    @State private var choosingFolder = false
    @State private var opened: SeriesRoute?
    @State private var message: String?
    @State private var editing: LocalEditRequest?
    @State private var failure: String?
    @State private var deleting: Manga?
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryUpdateManager.self) private var updater: LibraryUpdateManager?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 160), spacing: 12, alignment: .top)], spacing: 16) {
                ForEach(series ?? [], id: \.url) { manga in
                    NavigationLink(value: LocalFiles.route(manga)) {
                        MangaCell(manga: manga, source: LocalFiles.source.id, package: LocalFiles.package) { LocalSource() }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { editing = LocalEditRequest(series: manga.url) }
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = manga }
                    }
                }
            }
            .padding([.horizontal, .bottom])
        }
        .overlay {
            if let series {
                if series.isEmpty { emptyState }
            } else {
                ProgressView("Loading…")
            }
        }
        .navigationTitle("Local Files")
        .pushedScreen()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                importMenu
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .task { await InboxCopies.shared.discard([]) }
        .onChange(of: scenePhase) {
            // Files may have changed in the Files app meanwhile.
            if scenePhase == .active { Task { await load() } }
        }
        .task {
            for await _ in LocalFiles.cloudChanges() { await load() }
        }
        .task(id: imports.incomingFiles) { await receive() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: choosingFolder ? [.folder] : Self.archiveTypes,
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files):
                // The picker returns them in the order they were tapped.
                if !files.isEmpty {
                    imports.importing = ImportRequest(files: files.sorted {
                        $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                    })
                }
            case .failure: message = String(localized: "The files couldn’t be opened.")
            }
        }
        .onChange(of: imports.importing) { ended, _ in
            if let ended { Task { await InboxCopies.shared.discard(ended.files) } }
        }
        .sheet(item: Bindable(imports).importing, onDismiss: { Task { await receive() } }) { request in
            ImportView(files: request.files) { result in
                message = Self.summary(result)
                Task { await load() }
            }
        }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { request in
            LocalSeriesEditor(series: request.series) { _ in }
        }
        .alert("Delete “\(deleting?.title ?? "")”?",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { manga in
            Button("Delete", role: .destructive) { delete(manga) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its files are deleted for good, from iCloud Drive and your other devices too if they are there.")
        }
        .alert("Couldn’t Delete", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
        .alert("Import", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: {
            Text(message ?? "")
        }
        .navigationDestination(for: SeriesRoute.self) { SeriesView(route: $0) { LocalSource() } }
        .navigationDestination(item: $opened) { SeriesView(route: $0) { LocalSource() } }
    }

    private func delete(_ manga: Manga) {
        Task {
            do {
                try await LocalFiles.library.delete(series: manga.url)
                for id in library.forgetLocal(series: manga.url) { updater?.removeUnseenDiscoveries(forEntryID: id) }
            } catch {
                failure = SourceMessages.text(for: error)
            }
            await load()
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No local files yet", systemImage: "folder")
        } description: {
            Text("Import CBZ or ZIP files, or put them in Shūkan’s folder in the Files app. Each folder there is a series.")
        } actions: {
            importMenu
                .labelStyle(.titleOnly)
                .buttonStyle(.borderedProminent)
        }
    }

    private var importMenu: some View {
        Menu("Import", systemImage: "plus") {
            Button("Import Files", systemImage: "doc.zipper") { choose(folder: false) }
            Button("Import Folder", systemImage: "folder") { choose(folder: true) }
        }
    }

    private func choose(folder: Bool) {
        choosingFolder = folder
        choosing = true
    }

    private func load() async {
        let found = await LocalFiles.library.series()
        if !Task.isCancelled { series = found }
    }

    /// A file already in Shūkan's folder opens its series; any other is offered for import. Files that
    /// arrive during an import wait until it ends.
    private func receive() async {
        let files = imports.incomingFiles
        guard !files.isEmpty else { return }
        let path = files.count == 1 ? await LocalFiles.library.path(of: files[0]) : nil
        guard imports.importing == nil, imports.incomingFiles == files else { return }
        imports.incomingFiles = []
        if let path {
            let name = String(path.prefix { $0 != "/" })
            if let manga = await LocalFiles.library.series().first(where: { $0.url == name }) {
                opened = LocalFiles.route(manga)
            }
            return
        }
        imports.importing = ImportRequest(files: files)
    }

    /// Other apps may have given CBZ a type of their own, so every type known for it is allowed.
    private static let archiveTypes: [UTType] =
        [.zip] + UTType.types(tag: "cbz", tagClass: .filenameExtension, conformingTo: nil)

    /// Says what was left out; an import where everything was added needs no message.
    private static func summary(_ result: LocalLibrary.ImportResult) -> String? {
        var parts: [String] = []
        if result.skipped > 0 {
            parts.append(plain(AttributedString(localized: "^[\(result.skipped) item](inflect: true) already there, so not copied again.")))
        }
        if result.failed > 0 {
            parts.append(plain(AttributedString(localized: "^[\(result.failed) item](inflect: true) couldn’t be copied. Shūkan reads CBZ and ZIP files and folders of images.")))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// Only attributed text matches a word to its number.
    private static func plain(_ text: AttributedString) -> String { String(text.characters) }
}

/// Asks which series the chosen files belong to, then copies them.
private struct ImportView: View {
    let files: [URL]
    let onFinish: (LocalLibrary.ImportResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var existing: [String] = []
    /// The folder to add to; nil makes a new one called `name`.
    @State private var target: String?
    @State private var name: String
    @State private var working = false

    private let archives: [URL]

    init(files: [URL], onFinish: @escaping (LocalLibrary.ImportResult) -> Void) {
        self.files = files
        self.onFinish = onFinish
        archives = files.filter { !$0.hasDirectoryPath }
        _name = State(initialValue: LocalLibrary.suggestedSeries(for: archives.map(\.lastPathComponent)))
    }

    private var series: String { target ?? LocalLibrary.folderName(name) }

    var body: some View {
        NavigationStack {
            Form {
                if !archives.isEmpty {
                    Section {
                        if !existing.isEmpty {
                            Picker("Add to", selection: $target) {
                                Text("New Series").tag(String?.none)
                                ForEach(existing, id: \.self) { Text($0).tag(String?.some($0)) }
                            }
                        }
                        if target == nil {
                            TextField("Series name", text: $name)
                                .autocorrectionDisabled()
                        }
                    } header: {
                        Text("Series")
                    } footer: {
                        Text("Each file becomes a chapter of this series.")
                    }
                }
                Section {
                    ForEach(files, id: \.self) { file in
                        Label(file.lastPathComponent, systemImage: file.hasDirectoryPath ? "folder" : "doc.zipper")
                            .lineLimit(2)
                    }
                } header: {
                    Text(archives.isEmpty ? "Folders" : "Files")
                } footer: {
                    if archives.isEmpty {
                        Text("Each folder becomes a series, with its CBZ and ZIP files and folders of images as chapters.")
                    }
                }
            }
            .disabled(working)
            .navigationTitle("Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(working)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Import", action: start).disabled(!archives.isEmpty && series.isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(working)
        .task {
            existing = await LocalFiles.library.seriesFolders()
            // More chapters of a series that is already there.
            target = existing.first { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
        }
    }

    private func start() {
        working = true
        Task {
            var result = LocalLibrary.ImportResult()
            do {
                result = try await LocalFiles.library.importItems(files, series: series)
            } catch {
                result.failed = files.count
            }
            onFinish(result)
            dismiss()
        }
    }
}
