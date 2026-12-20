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
}
