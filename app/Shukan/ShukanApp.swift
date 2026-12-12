// SPDX-License-Identifier: MPL-2.0

import SwiftData
import SwiftUI

@main
struct ShukanApp: App {
    @State private var library: LibraryStore?

    init() {
        WebBridge.install()
        _library = State(initialValue: try? LibraryStore())
    }

    var body: some Scene {
        WindowGroup {
            if let library {
                @Bindable var library = library
                RootView()
                    .environment(library)
                    .environment(library.extensions)
                    .modelContainer(library.database)
                    .task { await library.extensions.loadSaved() }
                    .alert("Couldn’t save library changes", isPresented: $library.saveFailed) {
                        Button("OK") {}
                    } message: {
                        Text("Check the available storage on this device and try again.")
                    }
            } else {
                ContentUnavailableView {
                    Label("Couldn’t open storage", systemImage: "externaldrive.badge.exclamationmark")
                } actions: {
                    Button("Try Again") { library = try? LibraryStore() }
                }
            }
        }
    }
}
