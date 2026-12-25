//
//  ExtensionSettings.swift
//  Shukan
//
//  The extension settings, saved on the device with @AppStorage (they move into the synced
//  settings in M21): whether extensions with adult content are shown, and which languages the
//  catalogue lists and Browse shows sources in.
//

import Foundation
import ShukanExtensions

enum ExtensionSettings {
    /// Off by default. Turning it on asks the user to confirm they are 18 or older.
    static let showAdultKey = "showAdultExtensions"

    /// The switched-on language codes as a JSON array; empty until the user changes the list,
    /// which means the device's languages plus multi-language extensions.
    static let languagesKey = "extensionLanguages"

    /// The languages whose installed sources Browse shows, stored like `languagesKey` but with
    /// its own list: a multi-language extension's sources are switched on and off here without
    /// changing which extensions the catalogue lists. Empty until changed, which means English,
    /// Japanese, the device's languages and multi-language sources (see `Languages`).
    static let sourceLanguagesKey = "installedSourceLanguages"

    /// Settings › Developer: keeps the guide cards of a first install on screen.
    static let alwaysShowGuidesKey = "developer.alwaysShowGuides"

    static func languages(from stored: String) -> Set<String> {
        storedLanguages(stored) ?? Languages.defaults()
    }

    static func sourceLanguages(from stored: String, preferred: [String] = Locale.preferredLanguages) -> Set<String> {
        // Canonical, so the toggles and the filter agree whatever spelling was stored.
        storedLanguages(stored).map { Set($0.map(Languages.normalized)) } ?? Languages.sourceDefaults(preferred: preferred)
    }

    /// The codes the user chose, or `nil` while they never did (or the stored list is unreadable).
    private static func storedLanguages(_ stored: String) -> Set<String>? {
        guard !stored.isEmpty, let codes = try? JSONDecoder().decode([String].self, from: Data(stored.utf8)) else {
            return nil
        }
        return Set(codes)
    }

    static func store(_ languages: Set<String>) -> String {
        let data = (try? JSONEncoder().encode(languages.sorted())) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// The app's wording for what went wrong (the package only reports codes).
enum ExtensionMessages {
    static func text(_ error: AddRepoError) -> String {
        switch error {
        case .address(.invalid):
            String(localized: "That doesn't look like a web address.")
        case .address(.notHTTPS):
            String(localized: "Only secure addresses (starting with https://) can be added.")
        case .alreadyAdded:
            String(localized: "This repository is already added.")
        case .fetch(let fetch):
            text(fetch)
        }
    }

    static func title(_ failure: ExtensionActionFailure) -> String {
        switch failure.action {
        case .install: String(localized: "Couldn't install \(failure.name)")
        case .update: String(localized: "Couldn't update \(failure.name)")
        case .remove: String(localized: "Couldn't remove \(failure.name)")
        }
    }

    static func text(_ error: ExtensionActionError) -> String {
        switch error {
        case .repoKeyChanged:
            text(RepoProblem.keyChanged)
        case .repoMissing:
            String(localized: "The repository it comes from has been removed. Add the repository again to install or update this extension.")
        case .notListed:
            String(localized: "Its repository no longer lists a version of this extension to install. Pull down on Extensions to refresh the list.")
        case .install(let install):
            text(install)
        }
    }

    static func text(_ error: InstallError) -> String {
        switch error {
        case .busy:
            String(localized: "This extension is already being installed or removed. Wait for that to finish.")
        case .alreadyInstalled:
            String(localized: "This version is already installed.")
        case .notInstalled:
            String(localized: "This extension isn't installed any more.")
        case .repoClosing:
            String(localized: "Its repository is being removed.")
        case .installedFromAnotherRepo:
            String(localized: "This extension is installed from another repository and is updated only from that one. To switch, remove it, then install it from here.")
        case .badJarAddress:
            String(localized: "The repository lists this extension at an address that isn't secure (https), so Shūkan won't download it. Ask the people who run the repository.")
        case .badPackageName:
            String(localized: "The repository lists this extension under a name Shūkan can't use. Ask the people who run the repository.")
        case .download(.tooLarge):
            String(localized: "The file is far too large to be an extension, so it wasn't installed.")
        case .download(.http(404)):
            String(localized: "The extension's file wasn't found on the server (error 404). Pull down on Extensions to refresh the list, then try again.")
        case .download(let fetch):
            text(fetch)
        case .hostUnavailable(let detail):
            String(localized: "Shūkan couldn't start its extension runtime, so it can't check this extension's signature and didn't install it. Restart the app and try again.") + details(detail)
        case .damaged(let detail):
            String(localized: "The downloaded file is damaged or doesn't match its signature, so it wasn't installed. Try again; if it keeps happening, the repository's copy is broken.") + details(detail)
        case .unsigned:
            String(localized: "This extension isn't signed, so Shūkan can't tell who made it and didn't install it.")
        case .wrongSigner:
            String(localized: "This extension isn't signed with the repository's key, so it wasn't installed: it may have been tampered with. Ask the people who run the repository.")
        case .signerChanged:
            String(localized: "This update is signed with a different key from the installed version, so it wasn't installed. If you trust the new key, remove the extension and install it again.")
        case .notTheListedExtension:
            String(localized: "The downloaded file isn't the extension or version the repository lists, so it wasn't installed. Pull down on Extensions to refresh the list, then try again.")
        case .checkFailed(let detail):
            String(localized: "Shūkan couldn't check this extension, so it wasn't installed. Try again.") + details(detail)
        case .cancelled:
            String(localized: "Cancelled.")
        case .storage(let detail):
            String(localized: "Shūkan couldn't save the extension on this device. Make sure there's free space, then try again.") + details(detail)
        }
    }

    /// Technical details under a message, for reporting a problem.
    private static func details(_ detail: String) -> String {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "" : "\n\n" + String(localized: "Details: \(trimmed)")
    }

    static func text(_ problem: RepoProblem) -> String {
        switch problem {
        case .fetch(let fetch):
            text(fetch)
        case .keyChanged:
            String(localized: "This repository's signing key has changed since you added it, so its list is no longer updated and nothing from it will be installed. If you trust the change, remove the repository and add it again.")
        }
    }

    static func text(_ error: RepoFetchError) -> String {
        switch error {
        case .network(URLError.Code.notConnectedToInternet.rawValue):
            String(localized: "You're offline. Connect to the internet and try again.")
        case .network:
            String(localized: "Couldn't reach this address. Check the address and your connection.")
        case .http(404):
            String(localized: "Nothing was found at this address (error 404). Check the address.")
        case .http(let status):
            String(localized: "The server answered with error \(status). Try again later.")
        case .tooLarge:
            String(localized: "The file at this address is too large to be an extension list.")
        case .index(.notJSON), .index(.notAnIndex):
            String(localized: "This address doesn't point to an extension repository. Use the repository's address, which usually ends in index.pb, index.json or repo.json.")
        case .index(.legacyNeedsSigningKey):
            String(localized: "This repository needs a valid SHA-256 signing key fingerprint.")
        case .index(.unsigned):
            String(localized: "This repository doesn't say which key its extensions are signed with, so Shūkan can't check them and won't add it.")
        case .index(.noExtensions):
            String(localized: "This repository doesn't offer any extensions.")
        case .index(.keyMismatch):
            String(localized: "This repository's details and its extension list name different signing keys, so Shūkan won't trust it. Ask the people who run it.")
        }
    }
}
