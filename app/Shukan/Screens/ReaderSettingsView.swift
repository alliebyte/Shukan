// SPDX-License-Identifier: MPL-2.0

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI

/// Independent of library membership, including after removal and re-adding.
@Model final class SeriesReaderChoice {
    var sourceID = ""
    var seriesURL = ""
    var data = Data()

    init(sourceID: String, seriesURL: String) {
        self.sourceID = sourceID
        self.seriesURL = seriesURL
    }
}

private let globalKey = "reader.defaults"
private func sourceKey(_ id: String) -> String { "reader.source.\(id)" }

/// Both the active reader and its sheet observe the same three backing stores.
struct SeriesPreferences: DynamicProperty {
    @AppStorage(globalKey) private var global = Data()
    @AppStorage private var source: Data
    @Query private var choices: [SeriesReaderChoice]
    private let id: String
    private let url: String

    init(_ route: SeriesRoute?) {
        let id = route?.source.id.rawValue ?? ""
        let url = route?.manga.url ?? ""
        self.id = id
        self.url = url
        _source = AppStorage(wrappedValue: Data(), sourceKey(id))
        _choices = Query(filter: #Predicate { $0.sourceID == id && $0.seriesURL == url })
    }

    var sourceValues: ReaderOverrides { ReaderOverrides(data: source) }
    var values: ReaderOverrides { ReaderOverrides(data: choices.first?.data ?? Data()) }
    var inherited: ReaderSettings { ReaderSettings(global: ReaderOverrides(data: global), source: sourceValues) }
    var resolved: ReaderSettings {
        ReaderSettings(global: ReaderOverrides(data: global), source: sourceValues, series: values)
    }

    func save(_ values: ReaderOverrides, in library: LibraryStore) -> Bool {
        library.write { context in
            if values == ReaderOverrides() {
                for choice in choices { context.delete(choice) }
            } else {
                let choice = choices.first ?? SeriesReaderChoice(sourceID: id, seriesURL: url)
                choice.data = try values.encoded
                if choices.isEmpty { context.insert(choice) }
            }
        }
    }
}

struct SeriesReaderSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @State private var failed = false
    private var preferences: SeriesPreferences
    private let title: String

    init(_ route: SeriesRoute) {
        preferences = SeriesPreferences(route)
        title = route.manga.title
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(title).font(.headline)
                    if preferences.values != ReaderOverrides() {
                        Text("Custom")
                    } else if preferences.sourceValues != ReaderOverrides() {
                        Text("Source Override")
                    } else {
                        Text("Using Default")
                    }
                } footer: {
                    Text("Default follows the source settings, then your reader defaults.")
                }
                ReaderFields(values: Binding(get: { preferences.values }, set: {
                    failed = !preferences.save($0, in: library)
                }), inherited: preferences.inherited)
            }
            .navigationTitle("Series Reader Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Couldn’t save reader settings", isPresented: $failed) { Button("OK") {} }
        }
    }
}

struct ReaderSettingsView: View {
    @AppStorage(globalKey) private var global = Data()

    var body: some View {
        Form {
            Section {
                NavigationLink("Source Overrides") { ReaderSources() }
            } footer: {
                Text("These defaults apply unless a source or series has its own settings.")
            }
            ReaderFields(values: preferences($global), inherited: nil)
        }
        .navigationTitle("Reader")
    }
}

private func preferences(_ data: Binding<Data>) -> Binding<ReaderOverrides> {
    Binding(get: { ReaderOverrides(data: data.wrappedValue) }, set: {
        if let encoded = try? $0.encoded { data.wrappedValue = encoded }
    })
}

private struct ReaderSources: View {
    @Environment(ExtensionsModel.self) private var extensions
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @Query private var entries: [LibraryEntry]
    @State private var browse: BrowseModel?

    private var sources: [(id: String, name: String)] {
        let hidden = Set(extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        var names: [String: String] = [:]
        for entry in entries where showAdult || (!entry.adult && !hidden.contains(entry.package)) {
            names[entry.sourceID] = entry.sourceName
        }
        for section in browse?.sections ?? [] {
            for row in section.rows where showAdult || (!row.adult && !hidden.contains(row.packageName)) {
                names[row.source.id.rawValue] = "\(row.source.name) (\(section.title))"
            }
        }
        return names.map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            if browse?.isLoading == true { ProgressView() }
            ForEach(sources, id: \.id) { source in
                SourceReaderLink(id: source.id, name: source.name)
            }
            if browse?.isLoading == false && sources.isEmpty {
                Text("No installed or library sources.")
            }
            if browse?.problems.isEmpty == false { Text("Some sources couldn’t load. Check Browse for details.") }
        }
        .navigationTitle("Source Overrides")
        .task {
            if browse == nil { browse = BrowseModel.live(extensions) }
            await extensions.loadSaved()
            sync()
        }
        .onChange(of: extensions.installed) { sync() }
        .onChange(of: extensions.missingJars) { sync() }
        .onChange(of: extensions.working) { sync() }
        .onChange(of: showAdult) { sync() }
    }

    private func sync() {
        browse?.sync(installed: extensions.installed, missingJars: extensions.missingJars,
                     showAdult: showAdult, busy: extensions.working)
    }
}

private struct SourceReaderLink: View {
    let name: String
    @AppStorage(globalKey) private var global = Data()
    @AppStorage private var data: Data

    init(id: String, name: String) {
        self.name = name
        _data = AppStorage(wrappedValue: Data(), sourceKey(id))
    }

    var body: some View {
        NavigationLink {
            Form {
                ReaderFields(values: preferences($data), inherited: ReaderSettings(global: ReaderOverrides(data: global)))
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
        } label: {
            VStack(alignment: .leading) {
                Text(name)
                Text(ReaderOverrides(data: data) == ReaderOverrides() ? "Using Default" : "Source Override")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ReaderFields: View {
    @Binding var values: ReaderOverrides
    /// Only the global editor has no inheritance option.
    let inherited: ReaderSettings?

    var body: some View {
        Section("Display") {
            choice("Reading Mode", $values.mode, \.mode, ReadingMode.allCases, ReaderView.title)
            choice("Background", $values.background, \.background, ReaderBackground.allCases) {
                switch $0 {
                case .black: "Black"
                case .darkGray: "Dark Gray"
                case .white: "White"
                }
            }
            flag("Show Page Number", $values.pageNumber, \.pageNumber)
            flag("Keep Screen Awake", $values.keepAwake, \.keepAwake)
        }
        Section {
            flag("Tap to Navigate", $values.tapNavigation, \.tapNavigation)
            flag("Invert Horizontal Taps", $values.invertHorizontal, \.invertHorizontal)
            choice("Preload Ahead", $values.preload, \.preload, ReaderPreload.allCases) {
                $0 == .minimal ? "1 Page" : "4 Pages"
            }
        } header: {
            Text("Navigation")
        } footer: {
            Text("With tap navigation off, tap anywhere to show controls. Inversion swaps left and right in horizontal modes.")
        }
        Section {
            choice("Page Layout", $values.pageLayout, \.pageLayout, PageLayout.allCases) {
                switch $0 {
                case .single: "Single Page"
                case .landscape: "Dual Page in Landscape"
                case .dual: "Dual Page"
                }
            }
            flag("First Page Alone", $values.firstPageAlone, \.firstPageAlone)
            choice("Image Scaling", $values.scaling, \.scaling, PageScaling.allCases) {
                switch $0 {
                case .screen: "Fit Screen"
                case .width: "Fit Width"
                case .height: "Fit Height"
                }
            }
        } header: {
            Text("Paged Modes")
        } footer: {
            Text("Dual pages apply to horizontal reading. First Page Alone pairs pages 2–3, 4–5 and so on. Turn it off to pair 1–2, 3–4 instead.")
        }
        Section("Webtoon") {
            choice("Side Padding", $values.padding, \.padding, StripPadding.allCases) {
                switch $0 {
                case .none: "None"
                case .narrow: "Narrow"
                case .wide: "Wide"
                }
            }
        }
        Section {
            Button("Reset to Default") { values = ReaderOverrides() }
                .disabled(values == ReaderOverrides())
        }
    }

    @ViewBuilder
    private func flag(_ label: LocalizedStringKey, _ field: Binding<Bool?>,
                      _ key: KeyPath<ReaderSettings, Bool>) -> some View {
        if inherited == nil {
            Toggle(label, isOn: Binding(get: { field.wrappedValue ?? ReaderSettings()[keyPath: key] },
                                        set: { field.wrappedValue = $0 }))
        } else {
            choice(label, field, key, [true, false]) { $0 ? "On" : "Off" }
        }
    }

    private func choice<T: Hashable>(_ label: LocalizedStringKey, _ field: Binding<T?>,
                                     _ key: KeyPath<ReaderSettings, T>, _ options: [T],
                                     _ title: @escaping (T) -> LocalizedStringKey) -> some View {
        let selection = Binding<T?>(get: {
            if inherited == nil { return field.wrappedValue ?? ReaderSettings()[keyPath: key] }
            return field.wrappedValue
        }, set: { field.wrappedValue = $0 })
        return Picker(label, selection: selection) {
            if let inherited {
                Text("Default (\(Text(title(inherited[keyPath: key]))))").tag(T?.none)
            }
            ForEach(options, id: \.self) { option in
                Text(title(option)).tag(Optional(option))
            }
        }
    }
}
