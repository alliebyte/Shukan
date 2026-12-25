//
//  LanguagesView.swift
//  Shukan
//
//  Which languages the Extensions screen lists, one switch per language the repositories offer.
//  Until the user changes something, the device's languages and multi-language extensions are on.
//

import ShukanExtensions
import SwiftUI

struct LanguagesView: View {
    @Environment(ExtensionsModel.self) private var model
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @AppStorage(ExtensionSettings.languagesKey) private var storedLanguages = ""

    var body: some View {
        let enabled = ExtensionSettings.languages(from: storedLanguages)
        List {
            Section {
                ForEach(Catalog.languages(model.catalogInputs, showAdult: showAdult), id: \.code) { language in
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
                Text("Extensions in languages that are switched off aren't listed.")
            }
        }
        .overlay {
            if model.catalogInputs.isEmpty {
                ContentUnavailableView("No languages yet", systemImage: "character.bubble",
                                       description: Text("Add a repository to see the languages its extensions are in."))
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
    NavigationStack { LanguagesView() }
        .environment(ExtensionsModel.live())
}
