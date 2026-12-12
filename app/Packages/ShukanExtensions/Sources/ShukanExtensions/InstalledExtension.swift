// SPDX-License-Identifier: MPL-2.0

import Foundation

/// An extension the user installed: what the index said about it when it was installed, where it
/// came from, the key it is signed with, and its jar on the device.
///
/// M11 splits this into the synced `InstalledExtensionRecord` (package, version, repository) and the
/// local `ExtensionFile` (the jar's file and checksum).
public struct InstalledExtension: Hashable, Sendable, Codable, Identifiable {
    public var id: String { packageName }
    public var packageName: String
    public var name: String
    public var versionCode: Int
    public var versionName: String
    public var language: String
    public var contentWarning: ContentWarning
    public var iconURL: URL?
    /// The repository it was installed from (`Repo.url`, the address as the user typed it).
    public var repo: URL
    /// SHA-256 of the certificate on the verified download, as the host reported it.
    public var signingKey: String
    /// The jar's file name in the store's `jars` folder. Only the name is kept, because the app's
    /// container moves when the app is reinstalled or restored.
    public var jarFile: String
    /// SHA-256 of the jar file, 64 lowercase hex digits.
    public var sha256: String
    public var size: Int
    public var installedAt: Date
    public var updatedAt: Date?
    /// The signer belongs to the APK. The generated jar is checked against its recorded hash.
    public var convertedFromAPK: Bool?

    public init(packageName: String, name: String, versionCode: Int, versionName: String, language: String,
                contentWarning: ContentWarning, iconURL: URL?, repo: URL, signingKey: String, jarFile: String,
                sha256: String, size: Int, installedAt: Date, updatedAt: Date? = nil, convertedFromAPK: Bool? = nil) {
        self.packageName = packageName
        self.name = name
        self.versionCode = versionCode
        self.versionName = versionName
        self.language = language
        self.contentWarning = contentWarning
        self.iconURL = iconURL
        self.repo = repo
        self.signingKey = signingKey
        self.jarFile = jarFile
        self.sha256 = sha256
        self.size = size
        self.installedAt = installedAt
        self.updatedAt = updatedAt
        self.convertedFromAPK = convertedFromAPK
    }
}

extension ExtensionStore {
    /// The format version of `installed.json`.
    static let installedFormat = 1

    private struct InstalledFile: Codable {
        var format: Int
        var extensions: [InstalledExtension]
    }

    private var installedFile: URL { folder.appending(path: "installed.json") }

    /// Where the installed jars live.
    public nonisolated var jarsFolder: URL { folder.appending(path: "jars") }

    /// The installed extension's jar.
    public nonisolated func jar(of installed: InstalledExtension) -> URL {
        jarsFolder.appending(path: installed.jarFile)
    }

    /// The installed extensions, in the order they were installed. Empty if none were saved yet.
    public func installed() throws -> [InstalledExtension] {
        guard FileManager.default.fileExists(atPath: installedFile.path) else { return [] }
        return try Self.decoder.decode(InstalledFile.self, from: Data(contentsOf: installedFile)).extensions
    }

    /// Reads the installed list, lets `change` edit it and saves it, with nothing else touching the
    /// list in between. If `change` throws, nothing is saved.
    @discardableResult
    public func updateInstalled<T: Sendable>(_ change: @Sendable (inout [InstalledExtension]) throws -> T) throws -> T {
        var list = try installed()
        let result = try change(&list)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(InstalledFile(format: Self.installedFormat, extensions: list))
        try data.write(to: installedFile, options: .atomic)
        return result
    }
}
