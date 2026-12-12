//
//  SourceSettingsView.swift
//  Shukan
//
//  Native SwiftUI settings screen for a configurable Mihon source (`source.preferences` and
//  `source.setPreference`, docs/bridge-contract.md sections 4 and 5). Values are persisted by
//  the host under `<dataDirectory>/shared_prefs/` and survive across app launches.
//

import Observation
import ShukanBridge
import SwiftUI

/// The preference bridge calls, behind a protocol so previews and tests need no Java VM.
protocol SourcePreferencesServing: Sendable {
    func preferences(_ source: SourceID) async throws -> [SourcePreference]
    func setPreference(_ source: SourceID, key: String, value: PreferenceValue) async throws -> PreferenceUpdate
}

extension ExtensionService: SourcePreferencesServing {}

@MainActor @Observable
final class SourceSettingsModel {
    enum Phase: Equatable {
        case idle, loading, loaded, empty
        case failed(String)
    }

    let source: SourceInfo
    private(set) var phase: Phase = .idle
    private(set) var preferences: [SourcePreference] = []
    private(set) var isSaving = false
    private(set) var notice: String?
    private(set) var didChange = false

    private let provider: @Sendable () async throws -> any SourcePreferencesServing
    private var loadTask: Task<Void, Never>?

    init(source: SourceInfo, provider: @escaping @Sendable () async throws -> any SourcePreferencesServing) {
        self.source = source
        self.provider = provider
    }

    func start() {
        guard phase == .idle else { return }
        load()
    }

    func load() {
        phase = .loading
        notice = nil
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let service = try await provider()
                try Task.checkCancellation()
                let loaded = try await service.preferences(source.id)
                guard !Task.isCancelled else { return }
                preferences = loaded
                phase = loaded.contains(where: \.visible) ? .loaded : .empty
            } catch {
                guard !Task.isCancelled else { return }
                if SourceModel.isCancelled(error) { return }
                phase = .failed(SourceMessages.text(for: error))
            }
        }
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
    }

    /// Sends a change to the host and returns whether the extension accepted it.
    /// Only one save runs at a time per sheet so replies cannot arrive out of order.
    @discardableResult
    func set(key: String, title: String?, value: PreferenceValue) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        notice = nil
        defer { isSaving = false }
        do {
            let service = try await provider()
            let update = try await service.setPreference(source.id, key: key, value: value)
            preferences = update.preferences
            phase = update.preferences.contains(where: \.visible) ? .loaded : .empty
            if update.accepted {
                didChange = true
                return true
            } else {
                let label = title?.isEmpty == false ? title! : key
                notice = String(localized: "“\(label)” did not accept that value.")
                return false
            }
        } catch {
            if !SourceModel.isCancelled(error) {
                notice = SourceMessages.text(for: error)
            }
            return false
        }
    }

    func clearNotice() {
        notice = nil
    }
}

struct SourceSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: SourceSettingsModel
    private let onDismiss: ((Bool) -> Void)?

    init(source: SourceInfo, onDismiss: ((Bool) -> Void)? = nil) {
        self.onDismiss = onDismiss
        _model = State(initialValue: SourceSettingsModel(source: source) {
            try await HostRuntime.shared.start().task.value.service
        })
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .idle, .loading:
                    ProgressView("Loading settings…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't load settings", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { model.load() }
                            .buttonStyle(.borderedProminent)
                    }
                case .empty:
                    ContentUnavailableView(
                        "No settings",
                        systemImage: "gearshape",
                        description: Text("This source has no settings.")
                    )
                case .loaded:
                    Form {
                        if let notice = model.notice {
                            Section {
                                HStack(spacing: 10) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .accessibilityHidden(true)
                                    Text(notice)
                                        .font(.subheadline)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Button("Dismiss", systemImage: "xmark") {
                                        model.clearNotice()
                                    }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Section {
                            ForEach(visibleIndices, id: \.self) { index in
                                let pref = model.preferences[index]
                                PreferenceRow(preference: pref, model: model)
                                    .disabled(!pref.enabled || model.isSaving)
                            }
                        }
                    }
                }
            }
            .navigationTitle("\(model.source.name) Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(model.isSaving)
                }
            }
        }
        .interactiveDismissDisabled(model.isSaving)
        .task { model.start() }
        .onDisappear {
            model.cancel()
            onDismiss?(model.didChange)
        }
    }

    private var visibleIndices: [Int] {
        model.preferences.indices.filter { model.preferences[$0].visible }
    }
}

private struct PreferenceRow: View {
    let preference: SourcePreference
    let model: SourceSettingsModel

    private var label: String {
        if let title = preference.title, !title.isEmpty { return title }
        return preference.key ?? ""
    }

    var body: some View {
        switch preference.kind {
        case .switch(let value), .checkbox(let value):
            if let key = preference.key {
                Toggle(isOn: Binding(
                    get: { value },
                    set: { newValue in
                        Task { await model.set(key: key, title: preference.title, value: .bool(newValue)) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                        if let summary = preference.summary, !summary.isEmpty {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                infoRow
            }

        case .text(let value, let dialogTitle, let dialogMessage):
            if let key = preference.key {
                NavigationLink {
                    TextPreferenceEditor(
                        title: dialogTitle ?? label,
                        message: dialogMessage,
                        initialValue: value ?? "",
                        model: model,
                        save: { newValue in
                            await model.set(key: key, title: preference.title, value: .string(newValue))
                        }
                    )
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                        let detail = preference.summary ?? (value?.isEmpty == false ? value : nil)
                        if let detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            } else {
                infoRow
            }

        case .list(let entries, let entryValues, let value, _, _):
            if let key = preference.key {
                let options = Array(zip(entries, entryValues))
                let hasCurrent = value.map { entryValues.contains($0) } ?? false
                let selectedEntry = value.flatMap { v in entryValues.firstIndex(of: v).flatMap { $0 < entries.count ? entries[$0] : nil } }
                VStack(alignment: .leading, spacing: 2) {
                    Picker(label, selection: Binding<String?>(
                        get: { hasCurrent ? value : nil },
                        set: { newValue in
                            guard let newValue else { return }
                            Task { await model.set(key: key, title: preference.title, value: .string(newValue)) }
                        }
                    )) {
                        if !hasCurrent {
                            Text("Not set").tag(Optional<String>.none)
                        }
                        ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                            Text(option.0).tag(Optional(option.1))
                        }
                    }
                    if let summary = preference.summary, !summary.isEmpty, summary != selectedEntry {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                infoRow
            }

        case .multiSelect(let entries, let entryValues, let value, let dialogTitle, let dialogMessage):
            if let key = preference.key {
                NavigationLink {
                    MultiSelectPreferenceEditor(
                        title: dialogTitle ?? label,
                        message: dialogMessage,
                        entries: entries,
                        entryValues: entryValues,
                        selected: value,
                        model: model,
                        save: { newValues in
                            await model.set(key: key, title: preference.title, value: .stringSet(newValues))
                        }
                    )
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                        let detail = multiSelectDetail(entries: entries, entryValues: entryValues, selected: value)
                        if !detail.isEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            } else {
                infoRow
            }

        case .info:
            if preference.key == nil, preference.summary == nil, let title = preference.title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
            } else {
                infoRow
            }

        case .unknown:
            LabeledContent {
                Text("Not supported")
            } label: {
                Text(label)
            }
            .foregroundStyle(.secondary)
        }
    }

    private var infoRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !label.isEmpty {
                Text(label)
            }
            if let summary = preference.summary, !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func multiSelectDetail(entries: [String], entryValues: [String], selected: [String]) -> String {
        if let summary = preference.summary, !summary.isEmpty { return summary }
        let selectedSet = Set(selected)
        let names = zip(entries, entryValues).compactMap { entry, val in selectedSet.contains(val) ? entry : nil }
        return names.isEmpty ? String(localized: "None") : names.joined(separator: ", ")
    }
}

private struct TextPreferenceEditor: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let message: String?
    let model: SourceSettingsModel
    let save: (String) async -> Bool
    @State private var text: String

    init(title: String, message: String?, initialValue: String, model: SourceSettingsModel, save: @escaping (String) async -> Bool) {
        self.title = title
        self.message = message
        self.model = model
        self.save = save
        _text = State(initialValue: initialValue)
    }

    var body: some View {
        Form {
            Section {
                TextField(title, text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .disabled(model.isSaving)
                    .onSubmit { commit() }
            } footer: {
                if let message, !message.isEmpty {
                    Text(message)
                }
            }
            if let notice = model.notice {
                Section {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.subheadline)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if model.isSaving {
                    ProgressView()
                } else {
                    Button("Save") { commit() }
                }
            }
        }
        .onAppear { model.clearNotice() }
    }

    private func commit() {
        guard !model.isSaving else { return }
        let value = text
        Task {
            if await save(value) {
                dismiss()
            }
        }
    }
}

private struct MultiSelectPreferenceEditor: View {
    let title: String
    let message: String?
    let entries: [String]
    let entryValues: [String]
    let model: SourceSettingsModel
    let save: ([String]) async -> Bool
    @State private var selection: Set<String>

    init(title: String, message: String?, entries: [String], entryValues: [String], selected: [String],
         model: SourceSettingsModel, save: @escaping ([String]) async -> Bool) {
        self.title = title
        self.message = message
        self.entries = entries
        self.entryValues = entryValues
        self.model = model
        self.save = save
        _selection = State(initialValue: Set(selected))
    }

    var body: some View {
        let options = Array(zip(entries, entryValues))
        Form {
            if let notice = model.notice {
                Section {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.subheadline)
                }
            }
            Section {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    Button {
                        guard !model.isSaving else { return }
                        var next = selection
                        if next.contains(option.1) { next.remove(option.1) } else { next.insert(option.1) }
                        let previous = selection
                        selection = next
                        Task {
                            let accepted = await save(next.sorted())
                            if !accepted { selection = previous }
                        }
                    } label: {
                        HStack {
                            Text(option.0)
                                .foregroundStyle(.primary)
                            Spacer()
                            if selection.contains(option.1) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .disabled(model.isSaving)
                }
            } footer: {
                if let message, !message.isEmpty {
                    Text(message)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.clearNotice() }
    }
}
