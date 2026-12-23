import SwiftUI

/// The app icon the user chose, and the colors the app takes from it (Design/dezente_farbpaletten_f_r_diderot.html).
/// iOS keeps the icon; the choice is stored here too, so the views follow it.
nonisolated enum AppTheme: String, CaseIterable, Identifiable {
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

/// What the theme colors besides the accent, drawn in the theme and color scheme of the place it is used in. The page
/// itself stays paper: white, or black in dark mode.
nonisolated struct ThemeStyle: ShapeStyle {
    enum Role: CaseIterable {
        /// Behind lists, the home screen and settings.
        case ground
        /// Rows and cards on the ground.
        case card
        /// Code, table headers and cards on the page.
        case block
        /// Small capsules.
        case fill
        /// Behind a space's letter and a page's icon.
        case tile
        /// Borders and dividers on the page.
        case line
        /// Bullets, numbers and checkboxes.
        case mark
        /// Headings and titles, and what stands on a capsule or a bar.
        case ink
        /// The keyboard's bar and the bars at the page's edge, and a block's menu.
        case bar
    }

    let role: Role

    func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        if let rgb = environment.appTheme.rgb(role, dark: environment.colorScheme == .dark) { return AnyShapeStyle(Color(rgb: rgb)) }
        // The classic theme: iOS's own surfaces.
        return switch role {
        case .ground: AnyShapeStyle(Color(.systemGroupedBackground))
        case .card: AnyShapeStyle(Color(.secondarySystemGroupedBackground))
        case .block: AnyShapeStyle(Color(.secondarySystemBackground))
        case .fill: AnyShapeStyle(Color(.secondarySystemFill))
        case .tile: AnyShapeStyle(Color.accentColor.opacity(0.18))
        case .line: AnyShapeStyle(Color(.separator))
        case .mark: AnyShapeStyle(Color.secondary)
        case .ink: AnyShapeStyle(Color.primary)
        case .bar: AnyShapeStyle(.regularMaterial)
        }
    }
}

nonisolated extension ShapeStyle where Self == ThemeStyle {
    static var themeGround: ThemeStyle { ThemeStyle(role: .ground) }
    static var themeCard: ThemeStyle { ThemeStyle(role: .card) }
    static var themeBlock: ThemeStyle { ThemeStyle(role: .block) }
    static var themeFill: ThemeStyle { ThemeStyle(role: .fill) }
    static var themeTile: ThemeStyle { ThemeStyle(role: .tile) }
    static var themeLine: ThemeStyle { ThemeStyle(role: .line) }
    static var themeMark: ThemeStyle { ThemeStyle(role: .mark) }
    static var themeInk: ThemeStyle { ThemeStyle(role: .ink) }
    static var themeBar: ThemeStyle { ThemeStyle(role: .bar) }
}

nonisolated extension EnvironmentValues {
    /// Set with the accent (`themeAccent`).
    @Entry var appTheme = AppTheme.sage
    /// In a sheet that can stand at half height (`partSheet`).
    @Entry var isPartSheet = false
}

nonisolated extension AppTheme {
    /// A role's color, mixed from the palette's soft tint, base and depth; nil in the classic theme, which has iOS's.
    func rgb(_ role: ThemeStyle.Role, dark: Bool) -> UInt32? {
        let (soft, base, deep): (UInt32, UInt32, UInt32)
        switch self {
        case .sage: (soft, base, deep) = (0xCFE9D8, 0x354C3F, 0x1F352A)
        case .slate: (soft, base, deep) = (0xD1E5F5, 0x364956, 0x20333E)
        case .stone: (soft, base, deep) = (0xEDE0D8, 0x4A413A, 0x362F2A)
        case .plum: (soft, base, deep) = (0xECDEF0, 0x4D4352, 0x362D3B)
        case .moss: (soft, base, deep) = (0xDEE4DE, 0x2C322E, 0x171D19)
        case .classic: return nil
        }
        let accent = UInt32((dark ? accentHex.dark : accentHex.light).dropFirst(), radix: 16)!
        let paper: UInt32 = dark ? 0x000000 : 0xFFFFFF
        func mix(_ color: UInt32, _ share: Double) -> UInt32 {
            [16, 8, 0].reduce(0) { mixed, shift in
                let part = Double(color >> shift & 0xFF) * share + Double(paper >> shift & 0xFF) * (1 - share)
                return mixed | UInt32(part.rounded()) << shift
            }
        }
        return switch role {
        case .ground: dark ? mix(deep, 0.45) : mix(soft, 0.6)
        case .card: dark ? mix(base, 0.65) : paper
        case .block: dark ? mix(base, 0.6) : mix(soft, 0.5)
        case .fill, .tile: dark ? base : soft
        case .line: mix(accent, 0.3)
        case .mark: accent
        case .ink: dark ? soft : deep
        case .bar: dark ? base : mix(soft, 0.85)
        }
    }

    /// Behind inline code and formulas. Not a `ThemeStyle`, which an attributed string can't hold, so it looks the theme
    /// up itself; one value, as the editor tells code by it (`EditorText.codeBackground`).
    static let codeBackground = Color(uiColor: UIColor { traits in
        let theme = UserDefaults.standard.string(forKey: key).flatMap(AppTheme.init) ?? .sage
        return (theme == .classic ? .secondarySystemFill : UIColor(theme.accent).withAlphaComponent(0.14)).resolvedColor(with: traits)
    })
}

/// A list on the theme's ground. Forms are `ThemedForm`.
struct ThemedList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View { List { Group { content }.modifier(ThemedRow()) }.modifier(ThemedGround()) }
}

extension ThemedList {
    init<Data: RandomAccessCollection, Row: View>(_ data: Data, @ViewBuilder row: @escaping (Data.Element) -> Row)
        where Data.Element: Identifiable, Content == ForEach<Data, Data.Element.ID, Row> {
        self.init { ForEach(data, content: row) }
    }
}

struct ThemedForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View { Form { Group { content }.modifier(ThemedRow()) }.modifier(ThemedGround()) }
}

private struct ThemedGround: ViewModifier {
    func body(content: Content) -> some View { content.scrollContentBackground(.hidden).background(.themeGround) }
}

/// A list row's color. Only where iOS's own isn't the theme's: a row with a color set doesn't show that it is pressed.
struct ThemedRow: ViewModifier {
    var isHighlighted = false
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isPartSheet) private var isPartSheet

    func body(content: Content) -> some View {
        content.listRowBackground(isHighlighted ? Rectangle().fill(AnyShapeStyle(Color.accentColor.opacity(0.14)))
            : theme != .classic && (colorScheme == .dark || isPartSheet) ? Rectangle().fill(AnyShapeStyle(.themeCard)) : nil)
    }
}

extension View {
    /// The theme's ground behind a list's whole screen, also while it loads or has nothing to show.
    func themedScreen() -> some View { containerBackground(.themeGround, for: .navigation) }

    /// A sheet that opens at half height, where iOS draws a list's rows see-through, made for its glass and not for the
    /// theme's ground.
    func partSheet() -> some View { presentationDetents([.medium, .large]).environment(\.isPartSheet, true) }
}

nonisolated extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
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
        content.accentColor(theme.accent).environment(\.appTheme, theme)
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
