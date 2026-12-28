import Testing
@testable import Diderot

/// A space's address, made of its name until the person types one.
struct SpaceSlugTests {
    @Test(arguments: [("Handbook", "handbook"), ("Über uns 2", "uber-uns-2"), ("  R&D / Labs  ", "r-d-labs"), ("手册", "shou-ce"), ("🎉", "")])
    func addressesComeFromNames(name: String, slug: String) {
        #expect(SpaceSlug.suggestion(for: name) == slug)
    }

    @Test func theServersRules() {
        #expect(["ab", "Docs_2", "0-a"].allSatisfy(SpaceSlug.isValid))
        #expect(!["a", "-ab", "über", "a b", "", String(repeating: "a", count: 101)].contains(where: SpaceSlug.isValid))
    }
}
