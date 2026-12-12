//
//  UpdatesView.swift
//  Shukan
//
//  The Updates tab. Shows its empty state until updates are checked (M13).
//

import SwiftUI

struct UpdatesView: View {
    var body: some View {
        NavigationStack {
            List {
            }
            .overlay {
                ContentUnavailableView("No new chapters", systemImage: "bell",
                                       description: Text("New chapters of series in your library appear here."))
            }
            .mainScreen("Updates")
        }
    }
}

#Preview {
    UpdatesView()
}
