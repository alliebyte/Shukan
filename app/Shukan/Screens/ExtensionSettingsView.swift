//
//  ExtensionSettingsView.swift
//  Shukan
//
//  Settings › Extensions: whether extensions with adult content are listed. Off by default;
//  turning it on asks the user to confirm they are 18 or older (App Review Guideline 4.7.5).
//

import SwiftUI

struct ExtensionSettingsView: View {
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @State private var confirmingAge = false

    var body: some View {
        List {
            Section {
                Toggle("Show adult extensions", isOn: Binding(
                    get: { showAdult },
                    set: { on in
                        if on {
                            confirmingAge = true
                        } else {
                            showAdult = false
                            CoverCache.cache.removeAllObjects()
                        }
                    }))
            } footer: {
                Text("When this is off, only extensions that their repository marks as safe are listed. Extensions marked as mixed or adult can show sexual content.")
            }
        }
        .navigationTitle("Adult Content")
        .pushedScreen()
        .alert("Show adult extensions?", isPresented: $confirmingAge) {
            Button("I'm 18 or Older") { showAdult = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Extensions marked as mixed or adult can show sexual content. You must be 18 or older to turn this on.")
        }
    }
}

#Preview {
    NavigationStack { ExtensionSettingsView() }
}
