// SPDX-License-Identifier: MPL-2.0

import SwiftData
import SwiftUI

struct LibrarySettingsView: View {
    @AppStorage(Grouping.launchKey) private var launch = ""
    @State private var managing = false

    var body: some View {
        Form {
            Section("Grouping at launch") {
                Picker("Grouping at launch", selection: $launch) {
                    Text("Remember last choice").tag("")
                    ForEach(Grouping.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section {
                Button("Manage Categories", systemImage: "folder") { managing = true }
                NavigationLink("Updates & Smart Filters") { UpdatesSettingsView() }
            }
        }
        .navigationTitle("Library")
        .sheet(isPresented: $managing) { CategoryEditor(entry: nil) }
    }
}

struct CategoryEditor: View {
    let entry: LibraryEntry?
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Query(sort: LibraryCategory.displayOrder) private var categories: [LibraryCategory]
    @Query private var links: [CategoryMembership]
    @State private var editing: LibraryCategory?
    @State private var naming = false
    @State private var deleting: LibraryCategory?
    @State private var name = ""

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        categories.contains { $0 !== editing && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
    }

    private func categoryRow(_ category: LibraryCategory) -> some View {
        HStack {
            if let entry {
                let link = links.first { $0.entryID == entry.uuid && $0.categoryID == category.uuid }
                Button {
                    library.write { context in
                        if let link { context.delete(link) }
                        else { context.insert(CategoryMembership(entry: entry, category: category)) }
                    }
                } label: {
                    Label(category.name, systemImage: link == nil ? "circle" : "checkmark.circle.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(link == nil ? [] : .isSelected)
            } else {
                Image(systemName: "line.3.horizontal")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)
                Text(category.name)
                Spacer()
            }
            Menu {
                Button("Rename", systemImage: "pencil") {
                    editing = category
                    name = category.name
                    naming = true
                }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = category }
            } label: {
                Label("Edit Category", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.borderless)
    }

    private func move(from offsets: IndexSet, to destination: Int) {
        var ordered = categories
        ordered.move(fromOffsets: offsets, toOffset: destination)
        library.write { _ in
            for (index, category) in ordered.enumerated() where category.position != index {
                category.position = index
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(categories) { category in
                        categoryRow(category)
                            .moveDisabled(entry != nil)
                    }
                    .onMove(perform: move)
                    Button("New Category", systemImage: "folder.badge.plus") {
                        editing = nil
                        name = ""
                        naming = true
                    }
                } footer: {
                    if entry != nil { Text("Select all categories that apply. New categories are selected automatically.") }
                }
            }
            .navigationTitle("Categories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert(editing == nil ? "New Category" : "Rename Category", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Save") {
                    library.write { context in
                        if let editing {
                            editing.name = trimmed
                        } else {
                            let category = LibraryCategory(name: trimmed)
                            category.position = (categories.last?.position ?? -1) + 1
                            context.insert(category)
                            if let entry { context.insert(CategoryMembership(entry: entry, category: category)) }
                        }
                    }
                }
                .disabled(trimmed.isEmpty || duplicate)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Choose a unique name.")
            }
            .confirmationDialog("Delete category?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { category in
                Button("Delete", role: .destructive) {
                    library.write { context in
                        for link in links where link.categoryID == category.uuid { context.delete(link) }
                        context.delete(category)
                    }
                }
            } message: { category in
                Text("Delete “\(category.name)”? Its series will stay in your library.")
            }
        }
    }
}
