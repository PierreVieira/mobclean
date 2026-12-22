import AppKit
import MobcleanKit
import Testing
@testable import mobclean

/// The logos of others that MobcleanKit names are in the asset catalog, as templates.
@MainActor
struct BrandMarkTests {
    @Test func everyLogoIsInTheCatalog() {
        let agents = SupportedAgent.allCases.map(\.logo) + [AgentConnection(id: "grok", name: "Grok").logo].compactMap { $0 }
        let sections = SidebarSection.allCases.compactMap(\.brandMark)
        for name in Set(agents + sections + ["GitHubMark", "GitHubTab"]) {
            #expect(NSImage(named: name)?.isTemplate == true, "\(name)")
        }
    }

    /// The About panel shows Credits.rtf from the bundle: the credit that CC BY asks for, with
    /// the license's address, in each language of the app.
    @Test(arguments: AppLocale.supported)
    func theAboutPanelCreditsTheLogosThatAskForIt(language: String) throws {
        let url = try #require(Bundle.main.url(forResource: "Credits", withExtension: "rtf", subdirectory: nil, localization: language))
        let credits = try NSAttributedString(url: url, options: [:], documentAttributes: nil)
        #expect(credits.string.contains("Jason Long") && credits.string.contains("Google"), "\(language)")
        let license = (credits.string as NSString).range(of: "Creative Commons")
        try #require(license.location != NSNotFound, "\(language)")
        let link = credits.attribute(.link, at: license.location, effectiveRange: nil)
        #expect((link as? URL)?.absoluteString == "https://creativecommons.org/licenses/by/3.0/", "\(language)")
        #expect(!credits.string.hasSuffix("\n"), "\(language)")
    }
}
