import AppKit
import SwiftUI

@MainActor
enum BalloonIcon {
    nonisolated static let fallbackSymbol = "balloon"

    static let image: Image = {
        guard let image = Bundle.module.image(forResource: "MenuBarIcon") else {
            return Image(systemName: fallbackSymbol)
        }
        image.isTemplate = true
        image.size = NSSize(width: 16, height: 16)
        return Image(nsImage: image).renderingMode(.template)
    }()

    static func label(_ title: LocalizedStringKey) -> some View {
        Label { Text(title) } icon: { image }
    }
}
