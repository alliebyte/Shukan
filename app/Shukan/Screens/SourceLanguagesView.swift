//
//  SourceLanguagesView.swift
//  Shukan
//
//  Which languages' installed sources Browse lists, one switch per language the loaded sources
//  are in — the counterpart of the Extensions Languages page, with its own list. Until the user
//  changes something, English, Japanese, the device's languages and multi-language sources are
//  on, so a multi-language extension's other sources don't fill Browse. Switching a language
//  off only hides its sources; they stay loaded and listed here.
//

import ShukanExtensions
import SwiftUI

struct SourceLanguagesView: View {
    let browse: BrowseModel
    @AppStorage(ExtensionSettings.sourceLanguagesKey) private var storedLanguages = ""

    var body: some View {
        let enabled = ExtensionSettings.sourceLanguages(from: storedLanguages)
        List {
            Section {
                ForEach(browse.sourceLanguages, id: \.code) { language in
                    Toggle(isOn: Binding(
                        get: { enabled.contains(language.code) },
                        set: { on in
                            var updated = enabled
                            if on { updated.insert(language.code) } else { updated.remove(language.code) }
                            storedLanguages = ExtensionSettings.store(updated)
                        })
                    ) {
                        LabeledContent(Languages.displayName(language.code) ?? String(localized: "Multiple languages"),
                                       value: language.count, format: .number)
                    }
                }
            } footer: {
                Text("Sources in languages that are switched off aren't shown in Browse.")
            }
        }
        .overlay {
            if browse.sourceLanguages.isEmpty {
                ContentUnavailableView("No languages yet", systemImage: "character.bubble",
                                       description: Text("Your installed extensions offer no sources yet."))
            }
        }
        .navigationTitle("Languages")
        .pushedScreen()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reset") { storedLanguages = "" }
                    .disabled(storedLanguages.isEmpty)
            }
        }
    }
}

#Preview {
    NavigationStack { SourceLanguagesView(browse: BrowseModel.live(ExtensionsModel.live())) }
}
