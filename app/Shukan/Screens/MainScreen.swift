//
//  MainScreen.swift
//  Shukan
//
//  What every main screen (Library, Updates, Browse) shares: its bold title inline with the
//  toolbar, and the gear button that opens Settings.
//

import SwiftUI

/// Opens the Settings sheet; RootView supplies it.
struct ShowSettingsAction {
    var action: () -> Void = {}

    func callAsFunction() {
        action()
    }
}

extension EnvironmentValues {
    @Entry var showSettings = ShowSettingsAction()
}

extension View {
    /// The bold title in line with the toolbar, and the Settings button.
    func mainScreen(_ title: LocalizedStringKey) -> some View {
        modifier(MainScreenChrome(title: title))
    }
}

private struct MainScreenChrome: ViewModifier {
    let title: LocalizedStringKey
    @Environment(\.showSettings) private var showSettings

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text(title)
                        .font(.title2.bold())
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityAddTraits(.isHeader)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .principal) {
                    Color.clear.frame(width: 1, height: 1)
                        .accessibilityHidden(true)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") {
                        showSettings()
                    }
                }
            }
    }
}
