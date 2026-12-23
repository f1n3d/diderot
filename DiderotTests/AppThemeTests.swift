import SwiftUI
import Testing
@testable import Diderot

/// Each theme's icon is one iOS can switch to, and its logo is in the asset catalog.
struct AppThemeTests {
    @Test func everyAlternateIconIsInTheApp() throws {
        let icons = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let alternates = try #require(icons["CFBundleAlternateIcons"] as? [String: Any])
        let names = AppTheme.allCases.compactMap(\.iconName)
        #expect(Set(alternates.keys) == Set(names))
        #expect(names.count == AppTheme.allCases.count - 1)
    }

    @Test(arguments: AppTheme.allCases)
    func logoAndAccentExist(theme: AppTheme) {
        #expect(UIImage(named: "AppLogo-\(theme.rawValue.capitalized)") != nil)
        #expect(Color(hex: theme.accentHex.light) != nil && Color(hex: theme.accentHex.dark) != nil)
    }

    /// Text on the theme's colors can be read (WCAG's 4.5:1), light and dark; the classic theme leaves them to iOS.
    @Test(arguments: AppTheme.allCases, [false, true])
    func colorsAreReadable(theme: AppTheme, dark: Bool) throws {
        guard theme != .classic else {
            #expect(ThemeStyle.Role.allCases.allSatisfy { theme.rgb($0, dark: dark) == nil })
            return
        }
        func color(_ role: ThemeStyle.Role) throws -> UInt32 { try #require(theme.rgb(role, dark: dark)) }
        let paper: UInt32 = dark ? 0x000000 : 0xFFFFFF
        let behind = [paper] + (try [.ground, .card, .block, .fill, .tile, .bar].map(color))
        for background in behind {
            // Headings and what stands on a bar; the accent (buttons, links, bullets).
            for text in [try color(.ink), try color(.mark)] {
                let ratio = contrast(text, background)
                #expect(ratio >= 4.5, "\(String(text, radix: 16)) on \(String(background, radix: 16)): \(ratio)")
            }
        }
    }

    private func contrast(_ one: UInt32, _ other: UInt32) -> Double {
        func luminance(_ rgb: UInt32) -> Double {
            zip([16, 8, 0], [0.2126, 0.7152, 0.0722]).reduce(0) { sum, part in
                let value = Double(rgb >> part.0 & 0xFF) / 255
                return sum + part.1 * (value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4))
            }
        }
        let (light, dark) = (max(luminance(one), luminance(other)), min(luminance(one), luminance(other)))
        return (light + 0.05) / (dark + 0.05)
    }
}
