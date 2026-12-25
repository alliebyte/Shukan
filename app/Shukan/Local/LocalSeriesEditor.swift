// SPDX-License-Identifier: MPL-2.0
//
//  LocalSeriesEditor.swift
//  Shukan
//
//  Renaming, describing and deleting a local series.
//

import PhotosUI
import ShukanBridge
import SwiftUI
import UniformTypeIdentifiers

/// What an edit left of the series it began with.
nonisolated enum LocalEditOutcome: Equatable {
    /// Its path now, which may be the one it had.
    case changed(String)
    case deleted
}

/// A series to edit, for `sheet(item:)`.
struct LocalEditRequest: Identifiable {
    let series: String
    var id: String { series }
}

struct LocalSeriesEditor: View {
    /// Told after each change that was made, also when a later one then failed.
    let onChange: (LocalEditOutcome) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryUpdateManager.self) private var updater: LibraryUpdateManager?
    /// Where the series is now.
    @State private var path: String
    @State private var name: String
    @State private var author = ""
    @State private var artist = ""
    @State private var genres = ""
    @State private var synopsis = ""
    /// Nil until the files have been read.
    @State private var loaded: LocalSeriesInfo?
    @State private var cover: UIImage?
    @State private var coverChange = LocalLibrary.CoverChange.keep
    @State private var hasCoverFile = false
    @State private var photo: PhotosPickerItem?
    @State private var choosingPhoto = false
    @State private var choosingFile = false
    @State private var deleting = false
    @State private var working = false
    @State private var failure: String?

    private var files: LocalLibrary { LocalFiles.library }

    init(series: String, onChange: @escaping (LocalEditOutcome) -> Void) {
        self.onChange = onChange
        _path = State(initialValue: series)
        _name = State(initialValue: LocalLibrary.displayName(of: series))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        CoverArtwork(image: cover, placeholderFont: .title)
                            .frame(width: 90)
                            .accessibilityHidden(true)
                        Menu("Change Cover", systemImage: "photo") {
                            Button("Choose Photo", systemImage: "photo.on.rectangle") { choosingPhoto = true }
                            Button("Choose File", systemImage: "folder") { choosingFile = true }
                            if canUseFirstPage {
                                Button("Use First Page", systemImage: "book.pages") {
                                    coverChange = .remove
                                    cover = nil
                                }
                            }
                        }
                    }
                } footer: {
                    if coverChange == .remove {
                        Text("The first page will be the cover once you save.")
                    }
                }
                Section("Name") {
                    TextField("Name", text: $name)
                        .autocorrectionDisabled()
                }
                Section {
                    TextField("Author", text: $author)
                    TextField("Artist", text: $artist)
                    TextField("Genres, separated by commas", text: $genres)
                    TextField("Description", text: $synopsis, axis: .vertical)
                        .lineLimit(3...10)
                } header: {
                    Text("Details")
                } footer: {
                    Text("The name is also the name in the Files app. Details and the cover are saved beside the chapters, so a single file is moved into a folder of its own for them.")
                }
                Section {
                    Button("Delete Series", systemImage: "trash", role: .destructive) { deleting = true }
                        .foregroundStyle(.red)
                }
            }
            .disabled(working || loaded == nil)
            .navigationTitle("Edit Series")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(working)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            .disabled(loaded == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
            .onChange(of: photo) {
                guard let photo else { return }
                self.photo = nil
                Task { use(try? await photo.loadTransferable(type: Data.self)) }
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
                guard case .success(let file) = result else { return }
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                use(try? Data(contentsOf: file))
            }
            .alert("Delete “\(LocalLibrary.displayName(of: path))”?", isPresented: $deleting) {
                Button("Delete", role: .destructive, action: delete)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its files are deleted for good, from iCloud Drive and your other devices too if they are there.")
            }
            .alert("Couldn’t Edit", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") {}
            } message: {
                Text(failure ?? "")
            }
        }
        .interactiveDismissDisabled(working)
        .task { await load() }
    }

    private var canUseFirstPage: Bool {
        switch coverChange {
        case .keep: hasCoverFile
        case .set: true
        case .remove: false
        }
    }

    private func load() async {
        guard loaded == nil else { return }
        let info: LocalSeriesInfo
        do {
            info = try await files.info(series: path)
        } catch {
            // Saving stays off, so that nothing unread is written over.
            failure = SourceMessages.text(for: error)
            return
        }
        author = info.author ?? ""
        artist = info.artist ?? ""
        synopsis = info.description ?? ""
        genres = info.genres.joined(separator: ", ")
        hasCoverFile = await files.hasCoverFile(series: path)
        // As the form shows it, so that nothing is written when nothing was typed.
        loaded = typed
        let manga = await files.series().first { $0.url == path }
        let image = await CoverCache.load(source: LocalFiles.source.id, package: LocalFiles.package,
                                          urlString: manga?.thumbnailUrl) { LocalSource() }
        if coverChange == .keep { cover = image }
    }

    private var typed: LocalSeriesInfo {
        func text(_ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return LocalSeriesInfo(author: text(author), artist: text(artist), description: text(synopsis),
                               genres: genres.split(separator: ",").compactMap { text(String($0)) })
    }

    private func use(_ data: Data?) {
        guard let data, let jpeg = Self.coverData(from: data), let image = UIImage(data: jpeg) else {
            failure = String(localized: "That image couldn’t be read.")
            return
        }
        coverChange = .set(jpeg)
        cover = image
    }

    /// A JPEG no larger than a cover needs to be.
    static func coverData(from data: Data, longestSide: Int = 1600) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // Transparent parts turn white rather than black.
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private func save() {
        working = true
        Task {
            defer { working = false }
            do {
                if name != LocalLibrary.displayName(of: path) {
                    apply(try await files.rename(series: path, to: name))
                }
                // Details not typed over are written back as they were, whatever their spacing.
                let info = typed == loaded ? try await files.info(series: path) : typed
                apply(try await files.edit(series: path, info: info, cover: coverChange))
                await library.refreshLocal(series: path)
                onChange(.changed(path))
                dismiss()
            } catch {
                await library.refreshLocal(series: path)
                failure = SourceMessages.text(for: error)
            }
        }
    }

    private func apply(_ move: LocalMove) {
        library.follow(move, from: path)
        path = move.series
        onChange(.changed(path))
    }

    private func delete() {
        working = true
        Task {
            defer { working = false }
            do {
                try await files.delete(series: path)
                for id in library.forgetLocal(series: path) { updater?.removeUnseenDiscoveries(forEntryID: id) }
                onChange(.deleted)
                dismiss()
            } catch {
                failure = SourceMessages.text(for: error)
            }
        }
    }
}

/// Editing from a series' own screen. What that shows is tied to the series' path, so it is made
/// again after a change, and closed once the series is deleted.
struct LocalSeriesEditing: ViewModifier {
    let route: SeriesRoute
    @Binding var editing: Bool
    @Binding var renaming: Chapter?
    @Binding var removing: Chapter?
    let onChange: (LocalEditOutcome) -> Void
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryUpdateManager.self) private var updater: LibraryUpdateManager?
    @Environment(\.dismiss) private var dismiss
    @State private var outcome: LocalEditOutcome?
    @State private var name = ""
    @State private var failure: String?

    private var series: String { route.manga.url }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $editing, onDismiss: finish) {
                LocalSeriesEditor(series: series) { outcome = $0 }
            }
            .alert("Rename Chapter", isPresented: presence($renaming), presenting: renaming) { chapter in
                TextField("Name", text: $name)
                    .autocorrectionDisabled()
                Button("Rename") { rename(chapter) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Chapters are read in the order of their names.")
            }
            .onChange(of: renaming) { _, chapter in
                if let chapter { name = chapter.name }
            }
            .alert("Delete “\(removing?.name ?? "")”?", isPresented: presence($removing), presenting: removing) { chapter in
                Button("Delete", role: .destructive) { delete(chapter) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its files are deleted for good, from iCloud Drive and your other devices too if they are there.")
            }
            .alert("Couldn’t Edit", isPresented: presence($failure)) {
                Button("OK") {}
            } message: {
                Text(failure ?? "")
            }
    }

    private func presence<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func finish() {
        guard let done = outcome else { return }
        outcome = nil
        if done == .deleted { dismiss() } else { onChange(done) }
    }

    private func rename(_ chapter: Chapter) {
        let name = name
        Task {
            do {
                let move = try await LocalFiles.library.rename(chapter: chapter.url, series: series, to: name)
                guard !move.chapters.isEmpty else { return }
                library.follow(move, from: series)
                await library.refreshLocal(series: series)
                onChange(.changed(series))
            } catch {
                failure = SourceMessages.text(for: error)
            }
        }
    }

    private func delete(_ chapter: Chapter) {
        Task {
            do {
                if try await LocalFiles.library.delete(chapter: chapter.url, series: series) {
                    for id in library.forgetLocal(series: series) { updater?.removeUnseenDiscoveries(forEntryID: id) }
                    dismiss()
                } else {
                    library.forgetLocal(chapter: chapter.url, series: series)
                    await library.refreshLocal(series: series)
                    onChange(.changed(series))
                }
            } catch {
                failure = SourceMessages.text(for: error)
            }
        }
    }
}
