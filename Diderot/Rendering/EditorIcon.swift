import SwiftUI

/// One of the web editor's icons: Docmost's client shows Tabler Icons (MIT), from which Tools/tabler-icons.py takes them.
/// Decoration for VoiceOver: what shows it has a label.
struct EditorIcon: View {
    let icon: ImageResource
    var size: CGFloat = 20

    init(_ icon: ImageResource, size: CGFloat = 20) {
        self.icon = icon
        self.size = size
    }

    var body: some View {
        Image(icon)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
