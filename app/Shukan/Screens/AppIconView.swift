import SwiftUI
import UIKit

struct AppIconView: View {
    private enum Icon: String, CaseIterable {
        case sunrise = "Sunrise"
        case tideSeal = "TideSeal"
        case crescent = "Crescent"

        var alternateName: String? { self == .sunrise ? nil : rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .sunrise: "Sunrise"
            case .tideSeal: "Tide Seal"
            case .crescent: "Crescent"
            }
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var activeName = UIApplication.shared.alternateIconName
    @State private var changing = false
    @State private var failed = false

    var body: some View {
        List(Icon.allCases, id: \.self) { icon in
            let selected = activeName == icon.alternateName
            Button {
                guard !selected, !changing else { return }
                changing = true
                Task {
                    do {
                        try await UIApplication.shared.setAlternateIconName(icon.alternateName)
                    } catch {
                        failed = true
                    }
                    activeName = UIApplication.shared.alternateIconName
                    changing = false
                }
            } label: {
                HStack(spacing: 16) {
                    Image(icon.rawValue + "Preview")
                        .resizable()
                        .frame(width: 56, height: 56)
                        .accessibilityHidden(true)
                    Text(icon.title).foregroundStyle(.primary)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .disabled(changing)
        }
        .navigationTitle("App Icon")
        .pushedScreen()
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active {
                activeName = UIApplication.shared.alternateIconName
            }
        }
        .alert("Couldn’t change the app icon", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Please try again later.")
        }
    }
}
