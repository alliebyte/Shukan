// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Where an installed extension stands against its repository's index.
public enum InstalledStatus: Hashable, Sendable {
    case upToDate
    /// Its repository lists a newer version.
    case updateAvailable(CatalogExtension)
    /// Its jar is gone from the device (the repository's version can put it back).
    case missingFile(CatalogExtension?)
    /// The repository it came from was removed, so it gets no updates.
    case repoRemoved
    /// The repository no longer lists it, or its list could not be loaded.
    case notListed
}

/// An installed extension with its status, as the Extensions screen lists it.
public struct InstalledItem: Hashable, Sendable, Identifiable {
    public var id: String { installed.packageName }
    public var installed: InstalledExtension
    public var status: InstalledStatus

    public init(installed: InstalledExtension, status: InstalledStatus) {
        self.installed = installed
        self.status = status
    }
}

public enum InstallStatus {
    /// The status of each installed extension. `indexes` holds the current index of each added
    /// repository whose list is trusted (keyed by `Repo.url`); `fileExists` says whether a jar is on
    /// the device.
    public static func items(_ installed: [InstalledExtension], repos: [Repo], indexes: [URL: RepoIndex],
                             fileExists: (InstalledExtension) -> Bool) -> [InstalledItem] {
        installed.map { record in
            let listed = indexes[record.repo]?.extensions.first { $0.packageName == record.packageName }
            let status: InstalledStatus
            if !fileExists(record) {
                status = .missingFile(listed.flatMap { $0.versionCode >= record.versionCode ? $0 : nil })
            } else if !repos.contains(where: { $0.url == record.repo }) {
                status = .repoRemoved
            } else if let listed, listed.versionCode > record.versionCode {
                status = .updateAvailable(listed)
            } else if listed == nil {
                status = .notListed
            } else {
                status = .upToDate
            }
            return InstalledItem(installed: record, status: status)
        }
    }

    /// Whether `filter` shows an installed extension: adult content and the name filter apply, the
    /// languages do not (an installed extension stays visible whatever languages are switched on).
    public static func allows(_ record: InstalledExtension, filter: CatalogFilter) -> Bool {
        guard filter.showAdult || !record.contentWarning.isAdult else { return false }
        let needle = filter.text.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return record.name.localizedStandardContains(needle) || record.packageName.localizedStandardContains(needle)
    }
}
