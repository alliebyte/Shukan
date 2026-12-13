// SPDX-License-Identifier: MPL-2.0

import Foundation
import SwiftData

/// Only the first configuration will participate in sync. Keep the two files independent
/// even while both are offline, with no cross-store relationships or uniqueness constraints.
public enum AppStores {
    public static func open(in folder: URL, library: [any PersistentModel.Type] = [],
                            deviceOnly: [any PersistentModel.Type] = []) throws -> ModelContainer {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let shared = library + [RepositoryRecord.self, InstalledExtensionRecord.self, LegacyImport.self]
        let local = deviceOnly + [ExtensionFile.self]
        let configurations = [
            ModelConfiguration("Shared", schema: Schema(shared), url: folder.appending(path: "Shared.store"),
                               cloudKitDatabase: .none),
            ModelConfiguration("Local", schema: Schema(local), url: folder.appending(path: "Local.store"),
                               cloudKitDatabase: .none)
        ]
        return try ModelContainer(for: Schema(shared + local), configurations: configurations)
    }
}

@Model final class LegacyImport {
    var completed = Date()
    init() {}
}

@Model final class RepositoryRecord {
    var address = ""
    var position = 0
    // Keep the trusted key and the repository metadata together through future conflicts.
    var snapshot = Data()

    init(_ repo: Repo, position: Int) throws {
        address = repo.url.absoluteString
        self.position = position
        snapshot = try JSONEncoder().encode(repo)
    }
}

@Model final class InstalledExtensionRecord {
    var revision = UUID()
    var packageName = ""
    var position = 0
    var name = ""
    var versionCode = 0
    var versionName = ""
    var language = ""
    var warning = ""
    var iconURL: URL?
    var repo: URL?
    var signingKey = ""
    var installedAt = Date()
    var updatedAt: Date?

    init(_ item: InstalledExtension, position: Int) {
        packageName = item.packageName
        self.position = position
        name = item.name
        versionCode = item.versionCode
        versionName = item.versionName
        language = item.language
        warning = item.contentWarning.rawValue
        iconURL = item.iconURL
        repo = item.repo
        signingKey = item.signingKey
        installedAt = item.installedAt
        updatedAt = item.updatedAt
    }

    func value(file: ExtensionFile?) throws -> InstalledExtension {
        guard let file, let repo, let warning = ContentWarning(rawValue: warning) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return InstalledExtension(packageName: packageName, name: name, versionCode: versionCode,
                                  versionName: versionName, language: language, contentWarning: warning,
                                  iconURL: iconURL, repo: repo, signingKey: signingKey, jarFile: file.filename,
                                  sha256: file.sha256, size: file.size, installedAt: installedAt,
                                  updatedAt: updatedAt, convertedFromAPK: file.convertedFromAPK)
    }
}

@Model final class ExtensionFile {
    var revision = UUID()
    var filename = ""
    var sha256 = ""
    var size = 0
    var convertedFromAPK: Bool?

    init(_ item: InstalledExtension, revision: UUID) {
        self.revision = revision
        filename = item.jarFile
        sha256 = item.sha256
        size = item.size
        convertedFromAPK = item.convertedFromAPK
    }
}

extension ExtensionStore {
    /// A fresh context per operation keeps failed changes out of later saves. All access to
    /// these entities goes through the store actor, including the installer's read-modify-write.
    func context() throws -> ModelContext {
        if let container { return ModelContext(container) }
        let database = try openContainer()
        let context = ModelContext(database)
        if try context.fetchCount(FetchDescriptor<LegacyImport>()) == 0 {
            let repos = try legacyRepos()
            let installed = try legacyInstalled()
            try replaceRepos(repos, in: context)
            context.insert(LegacyImport())
            try replaceInstalled(installed, in: context)
        }
        container = database
        return context
    }

    func replaceRepos(_ repos: [Repo], in context: ModelContext) throws {
        for record in try context.fetch(FetchDescriptor<RepositoryRecord>()) { context.delete(record) }
        for (index, repo) in repos.enumerated() {
            context.insert(try RepositoryRecord(repo, position: index))
        }
    }

    func records(in context: ModelContext) throws -> [(InstalledExtensionRecord, InstalledExtension)] {
        let files = try context.fetch(FetchDescriptor<ExtensionFile>())
        let byID = Dictionary(grouping: files, by: \.revision)
        let records = try context.fetch(FetchDescriptor<InstalledExtensionRecord>(sortBy: [SortDescriptor(\.position)]))
        return try records.map { ($0, try $0.value(file: byID[$0.revision]?.first)) }
    }

    /// SQLite cannot atomically commit two files. Stage new local revisions first, then
    /// publish their IDs in one shared-store commit (including the import receipt on upgrade).
    /// Until that succeeds the previous records still point to intact local revisions.
    func replaceInstalled(_ items: [InstalledExtension], in context: ModelContext) throws {
        let local = ModelContext(context.container)
        let old = try records(in: context)
        var active = Set<UUID>()
        for (index, item) in items.enumerated() {
            if let (record, _) = old.first(where: { $0.1 == item }) {
                record.position = index
                active.insert(record.revision)
            } else {
                let record = InstalledExtensionRecord(item, position: index)
                context.insert(record)
                local.insert(ExtensionFile(item, revision: record.revision))
                active.insert(record.revision)
            }
        }
        for (record, _) in old where !active.contains(record.revision) { context.delete(record) }
        try local.save()
        try commit(context)
        // Cleanup is best effort. A failure here must never make the installer discard a
        // newly committed jar. A later write also reclaims revisions left by interruptions.
        if let files = try? local.fetch(FetchDescriptor<ExtensionFile>()) {
            for file in files where !active.contains(file.revision) { local.delete(file) }
            try? local.save()
        }
    }
}
