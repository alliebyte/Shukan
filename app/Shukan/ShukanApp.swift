//
//  ShukanApp.swift
//  Shukan
//

import SwiftUI

@main
struct ShukanApp: App {
    @State private var extensions = ExtensionsModel.live()

    init() {
        // Before the VM starts, so the host knows it can pass Cloudflare checks and run WebViews.
        WebBridge.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(extensions)
        }
    }
}
