//
//  ExtensionsView.swift
//  Shukan
//
//  Extensions, opened from Browse: updates and installed extensions first, then everything the
//  user's repositories offer that is not installed, one section per switched-on language, with a
//  name filter. Extensions with adult content are left out unless turned on in Settings ›
//  Extensions, installed ones included (they stay installed). Install and Update buttons sit on the
//  rows; installed rows are removed with a swipe or their context menu.
//

import ShukanExtensions
import SwiftUI

struct ExtensionsView: View {
    @Environment(ExtensionsModel.self) private var model
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @AppStorage(ExtensionSettings.languagesKey) private var storedLanguages = ""
    @State private var filterText = ""
    @State private var addingRepo = false
    @State private var removing: InstalledExtension?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isRegular: Bool { horizontalSizeClass == .regular }
    private var isPadRegular: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

    private var filter: CatalogFilter {
        CatalogFilter(languages: ExtensionSettings.languages(from: storedLanguages), showAdult: showAdult, text: filterText)
    }

    /// The guide at the top of the list for the built-in repository, while the user has added
    /// no repository of their own. Hidden while the built-in setup is running, while a name
    /// filter is in use, and when there is nothing at all (the empty state covers that case).
    private var showsAddRepositoryGuide: Bool {
        !model.hasUserRepository
            && !model.isPreparingBundled
            && filterText.trimmingCharacters(in: .whitespaces).isEmpty
            && !(model.repos.isEmpty && model.installed.isEmpty)
    }

    var body: some View {
        let filter = filter
        let installedItems = model.installedItems.filter { InstallStatus.allows($0.installed, filter: filter) }
        let updates = installedItems.filter(\.offersUpdate)
        let current = installedItems.filter { !$0.offersUpdate }
        let installedPackages = Set(model.installed.map(\.packageName))
        let sections = Catalog.sections(model.catalogInputs, filter: filter).compactMap { section -> CatalogSection? in
            var section = section
            section.entries.removeAll { installedPackages.contains($0.item.packageName) }
            return section.entries.isEmpty ? nil : section
        }
        List {
            ForEach(model.repos.filter { model.problems[$0.url] != nil }) { repo in
                if let problem = model.problems[repo.url] {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(repo.name).font(.headline)
                                Text(ExtensionMessages.text(problem)).font(.subheadline)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                }
            }
            if !updates.isEmpty {
                Section("Updates") {
                    ForEach(updates) { installedRow($0) }
                }
            }
            if !current.isEmpty {
                Section("Installed") {
                    ForEach(current) { installedRow($0) }
                }
            }
            ForEach(sections) { section in
                Section(sectionTitle(section.language)) {
                    ForEach(section.entries) { entry in
                        ExtensionRow(name: entry.item.name, version: entry.item.versionName, iconURL: entry.item.iconURL,
                                     isAdult: entry.item.contentWarning.isAdult, repoBadge: repoBadge(entry.repo)) {
                            if model.working.contains(entry.item.packageName) {
                                ProgressView()
                            } else {
                                Button("Install") { Task { await model.install(entry) } }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .accessibilityLabel(Text("Install \(entry.item.name)"))
                            }
                        }
                    }
                }
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 0, for: .scrollContent)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 10) {
                // At the very top, directly under the toolbar and above the search bar, until the
                // user adds a repository of their own. (With no repositories at all the empty state
                // covers the same workflow.)
                if showsAddRepositoryGuide {
                    AddRepositoryGuide()
                }
                ExtensionFilterBar(text: $filterText)
            }
            .padding(.horizontal, isRegular ? 20 : 16)
            .padding(.top, isPadRegular ? -48 : 4)
            .padding(.bottom, 8)
            .background(Color(uiColor: .systemGroupedBackground))
        }
        .overlay {
            emptyState(isEmpty: sections.isEmpty && installedItems.isEmpty)
        }
        .refreshable {
            await model.refresh()
        }
        .navigationTitle("Extensions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text("Extensions")
                    .font(.title2.bold())
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityAddTraits(.isHeader)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .principal) {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink {
                    LanguagesView()
                } label: {
                    Label("Languages", systemImage: "character.bubble")
                }
                NavigationLink {
                    RepositoriesView()
                } label: {
                    Label("Repositories", systemImage: "shippingbox")
                }
            }
        }
        .sheet(isPresented: $addingRepo) {
            AddRepositoryView()
        }
        .confirmationDialog("Remove this extension?", isPresented: .init(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing
        ) { record in
            Button("Remove \(record.name)", role: .destructive) {
                Task { await model.remove(record) }
            }
        } message: { _ in
            Text("Its sources will no longer be available. You can install it again from its repository.")
        }
        .alert(model.failure.map(ExtensionMessages.title) ?? "", isPresented: .init(
            get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }), presenting: model.failure
        ) { _ in
        } message: { failure in
            Text(ExtensionMessages.text(failure.error))
        }
        .task {
            await model.start()
        }
    }

    private func installedRow(_ item: InstalledItem) -> some View {
        let record = item.installed
        return ExtensionRow(name: record.name, version: record.versionName, iconURL: record.iconURL,
                            isAdult: record.contentWarning.isAdult, repoBadge: repoBadge(record.repo),
                            note: InstalledNote.text(item.status)) {
            if model.working.contains(record.packageName) {
                ProgressView()
            } else if case .updateAvailable = item.status {
                Button("Update") { Task { await model.update(item) } }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .accessibilityLabel(Text("Update \(record.name)"))
            } else if case .missingFile(.some) = item.status {
                Button("Reinstall") { Task { await model.update(item) } }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityLabel(Text("Reinstall \(record.name)"))
            }
        }
        .swipeActions {
            Button("Remove", role: .destructive) { removing = record }
                .disabled(model.working.contains(record.packageName))
        }
        .contextMenu {
            Button("Remove", systemImage: "trash", role: .destructive) { removing = record }
                .disabled(model.working.contains(record.packageName))
            #if DEBUG
            Button("Mark as Outdated (Debug)", systemImage: "clock.arrow.circlepath") {
                Task { await model.markOutdated(record) }
            }
            #endif
        }
    }

    private func sectionTitle(_ language: String) -> String {
        Languages.displayName(language) ?? String(localized: "Multiple languages")
    }

    /// With more than one repository, each row says which one it comes from.
    private func repoBadge(_ url: URL) -> String? {
        guard model.repos.count > 1, let repo = model.repos.first(where: { $0.url == url }) else { return nil }
        return repo.badgeLabel ?? repo.name
    }

    @ViewBuilder
    private func emptyState(isEmpty: Bool) -> some View {
        if model.repos.isEmpty, let failure = model.loadFailure {
            ContentUnavailableView("Couldn't read your repositories", systemImage: "exclamationmark.triangle",
                                   description: Text(failure))
        } else if !isEmpty {
            EmptyView()
        } else if model.repos.isEmpty && model.installed.isEmpty {
            NoRepositoriesView { addingRepo = true }
        } else if model.repos.isEmpty {
            // Only hidden installed extensions are left (their repositories were removed).
            ContentUnavailableView("No extensions to show", systemImage: "puzzlepiece.extension",
                                   description: Text("Your installed extensions have adult content, which is hidden. Add a repository to see more extensions."))
        } else if model.catalogInputs.isEmpty && model.isRefreshing {
            ProgressView("Loading extensions…")
        } else if model.catalogInputs.isEmpty {
            ContentUnavailableView("Couldn't load extensions", systemImage: "wifi.exclamationmark",
                                   description: Text("Pull down to try again."))
        } else if !filterText.trimmingCharacters(in: .whitespaces).isEmpty {
            ContentUnavailableView.search(text: filterText)
        } else {
            ContentUnavailableView("No extensions to show", systemImage: "character.bubble",
                                   description: Text("None of your repositories has extensions in the languages you've chosen. Choose more in Languages."))
        }
    }
}

extension InstalledItem {
    /// Listed under Updates: a newer version, or a missing jar that can be put back.
    var offersUpdate: Bool {
        switch status {
        case .updateAvailable, .missingFile(.some): true
        case .upToDate, .missingFile(.none), .repoRemoved, .notListed: false
        }
    }
}

/// The line under an installed extension's version that says where it stands.
enum InstalledNote {
    static func text(_ status: InstalledStatus) -> String? {
        switch status {
        case .upToDate:
            nil
        case .updateAvailable(let newer):
            String(localized: "Version \(newer.versionName) available")
        case .missingFile(.some):
            String(localized: "Its file is missing. Reinstall it to use it.")
        case .missingFile(.none):
            String(localized: "Its file is missing, and its repository doesn't offer it. Remove it.")
        case .repoRemoved:
            String(localized: "No updates: repository removed")
        case .notListed:
            String(localized: "No updates: not in its repository's list")
        }
    }
}

/// Inline filter bar placed below the top guide card in Extensions so the guide's arrow
/// sits directly beneath the Repositories toolbar button with nothing in between.
private struct ExtensionFilterBar: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filter by name", text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear filter"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.fill.tertiary, in: Capsule())
    }
}

/// Reusable onboarding card pinned directly underneath the trailing toolbar button it points at.
/// On iPhone it spans the list width with the arrow aligned under the target button; on
/// regular-width iPad it stays a compact trailing card under that button rather than stretching
/// across the whole screen.
struct ToolbarGuideCard: View {
    let title: LocalizedStringKey
    let systemImage: String
    let message: LocalizedStringKey
    /// Extra trailing inset when another toolbar button (e.g. Settings on Browse) sits to the
    /// right of the target button.
    var arrowTrailingOffset: CGFloat = 0

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isRegular: Bool { horizontalSizeClass == .regular }
    private var isPadRegular: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

    var body: some View {
        let card = VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(title, systemImage: systemImage)
                    .font(.headline)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Text("Tap above")
                    Image(systemName: "arrow.up")
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.trailing, isRegular ? 0 : arrowTrailingOffset)
            }
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: isRegular ? 360 : .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

        HStack(spacing: 0) {
            if isRegular {
                Spacer(minLength: 0)
            }
            card
                .padding(.trailing, isRegular ? arrowTrailingOffset : 0)
        }
    }
}

/// How to get more extensions than the built-in repository's, shown at the top directly under
/// the toolbar button that leads there until the user adds a repository of their own.
struct AddRepositoryGuide: View {
    var body: some View {
        ToolbarGuideCard(
            title: "Add a repository",
            systemImage: "shippingbox",
            message: "Extensions come from repositories. Add a repository's address to see the extensions it offers, then install the ones you want."
        )
    }
}

/// The state with no repositories at all (the built-in one removed, or a build without it).
struct NoRepositoriesView: View {
    let add: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No repositories", systemImage: "puzzlepiece.extension")
        } description: {
            Text("Add a repository's address to see the extensions it offers.")
        } actions: {
            Button("Add Repository", action: add)
                .buttonStyle(.borderedProminent)
        }
    }
}

struct ExtensionRow<Accessory: View>: View {
    let name: String
    let version: String
    let iconURL: URL?
    let isAdult: Bool
    let repoBadge: String?
    var note: String? = nil
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                ExtensionIcon(url: iconURL)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    HStack(spacing: 6) {
                        Text(version)
                        if isAdult {
                            Text("18+")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 4)
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(.red, lineWidth: 1))
                        }
                        if let repoBadge {
                            Text(repoBadge)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let note {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            accessory()
        }
    }
}

/// The icon from the repository's index, or a puzzle piece while it loads or if it can't be had.
struct ExtensionIcon: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
            } else {
                Image(systemName: "puzzlepiece.extension")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.fill.tertiary)
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(.rect(cornerRadius: 9))
        .accessibilityHidden(true)
    }
}

#Preview {
    NavigationStack { ExtensionsView() }
        .environment(ExtensionsModel.live())
}
