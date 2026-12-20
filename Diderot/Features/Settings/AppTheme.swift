import SwiftUI

/// The app icon the user chose, and the colors the app takes from it (Design/dezente_farbpaletten_f_r_diderot.html).
/// iOS keeps the icon; the choice is stored here too, so the views follow it.
enum AppTheme: String, CaseIterable, Identifiable {
    case sage, slate, stone, plum, moss, classic

    static let key = "appTheme"
    var id: String { rawValue }

    /// The icon set in the asset catalog (`Tools/icon/prepare-icon.swift`); nil for the primary icon.
    var iconName: String? { self == .sage ? nil : "AppIcon-\(rawValue.capitalized)" }

    /// The icon for the app's own views; the dark icon in dark mode.
    var logo: Image { Image("AppLogo-\(rawValue.capitalized)") }

    var title: LocalizedStringKey {
        switch self {
        case .sage: "Sage"
        case .slate: "Slate Blue"
        case .stone: "Warm Stone"
        case .plum: "Plum Grey"
        case .moss: "Moss Graphite"
        case .classic: "Classic"
        }
    }

    /// The palette's UI accent in light mode, the dark icon's letter in dark mode.
    var accentHex: (light: String, dark: String) {
        switch self {
        case .sage: ("#4C6456", "#AFC8B5")
        case .slate: ("#4E616E", "#AAC1D1")
        case .stone: ("#655D57", "#ECDFD6")
        case .plum: ("#655B6A", "#C5B6C9")
        case .moss: ("#424844", "#BDC2BC")
        case .classic: ("#1F5C3D", "#3E9A66")
        }
    }

    var accent: Color {
        let (light, dark) = accentHex
        return Color(uiColor: UIColor { UIColor(Color(hex: $0.userInterfaceStyle == .dark ? dark : light)!) })
    }
}

extension Color {
    /// Text and symbols on the accent: white on the dark accents of light mode, black on the light ones of dark mode,
    /// as on the dark icons.
    static let onAccent = Color(.systemBackground)
}

extension View {
    /// The chosen theme's accent. It doesn't reach into sheets: the root view applies it, and every presentation again
    /// (`linkSheet` and its siblings).
    func themeAccent() -> some View { modifier(ThemeAccent()) }
}

private struct ThemeAccent: ViewModifier {
    @AppStorage(AppTheme.key) private var theme = AppTheme.sage

    func body(content: Content) -> some View {
        // `Color.accentColor`, used throughout, follows only this modifier, not `tint(_:)`; controls follow it too.
        content.accentColor(theme.accent)
    }
}

/// The icons to choose from in Settings; the chosen one sets the app's colors too.
struct AppIconPicker: View {
    @AppStorage(AppTheme.key) private var theme = AppTheme.sage
    @State private var error: String?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 12)], spacing: 16) {
            ForEach(AppTheme.allCases) { item in
                Button { choose(item) } label: {
                    VStack(spacing: 6) {
                        item.logo
                            .resizable()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous))
                            .padding(4)
                            .overlay {
                                if item == theme {
                                    RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2.5)
                                }
                            }
                            .accessibilityHidden(true)
                        Text(item.title)
                            .font(.caption)
                            .foregroundStyle(item == theme ? Color.accentColor : .primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(item == theme ? .isSelected : [])
                .accessibilityIdentifier("app-icon-\(item.rawValue)")
            }
        }
        .padding(.vertical, 8)
        if let error {
            Text(error).font(.footnote).foregroundStyle(.red)
        }
    }

    private func choose(_ item: AppTheme) {
        guard item != theme else { return }
        // At once: iOS confirms the change with an alert of its own, which can take a few seconds to come.
        theme = item
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(item.iconName)
                error = nil
            } catch {
                theme = AppTheme.allCases.first { $0.iconName == UIApplication.shared.alternateIconName } ?? .sage
                self.error = error.userMessage
            }
        }
    }
}
