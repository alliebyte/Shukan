//
//  MainScreen.swift
//  Shukan
//
//  What every main screen (Library, Updates, Browse, Search) shares: its name as a large title on
//  the same row as the toolbar, and the gear button that opens Settings. On a full-width iPad the
//  tab bar takes that row, so the title goes on its own line under it.
//

import SwiftUI
import UIKit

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
    /// The large title in line with the toolbar, and the Settings button.
    func mainScreen(_ title: LocalizedStringKey) -> some View {
        modifier(MainScreenChrome(title: title))
    }
}

private struct MainScreenChrome: ViewModifier {
    let title: LocalizedStringKey
    @Environment(\.showSettings) private var showSettings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// The tab bar sits at the top only on an iPad at regular width (not in narrow split view, and
    /// never on iPhone, even a wide one in landscape).
    private var tabBarAtTop: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .toolbarTitleDisplayMode(tabBarAtTop ? .large : .inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") {
                        showSettings()
                    }
                }
            }
    }
}
