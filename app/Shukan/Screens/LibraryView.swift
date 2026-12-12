//
//  LibraryView.swift
//  Shukan
//
//  The Library tab. Shows its empty state until the library exists (M11). The History button is a
//  disabled placeholder until History arrives (M12).
//

import SwiftUI

struct LibraryView: View {
    var body: some View {
        NavigationStack {
            List {
            }
            .overlay {
                ContentUnavailableView("Your library is empty", systemImage: "books.vertical",
                                       description: Text("Series you add from Browse appear here."))
            }
            .mainScreen("Library")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("History", systemImage: "clock.arrow.circlepath") {}
                        .disabled(true)
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
        }
    }
}

#Preview {
    LibraryView()
}
