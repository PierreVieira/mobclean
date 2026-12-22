import AppKit
import MobcleanKit
import Testing
@testable import mobclean

/// The logos of others that MobcleanKit names are in the asset catalog, as templates, and the
/// About panel credits them.
@MainActor
struct BrandMarkTests {
    /// Every logo of others the app carries, by its name in the asset catalog.
    static var logos: Set<String> {
        let agents = SupportedAgent.allCases.map(\.logo) + [AgentConnection(id: "grok", name: "Grok").logo].compactMap { $0 }
        return Set(agents + SidebarSection.allCases.compactMap(\.brandMark) + ["GitHubMark", "GitHubTab"])
    }

    @Test func everyLogoIsInTheCatalog() {
        for name in Self.logos {
            #expect(NSImage(named: name)?.isTemplate == true, "\(name)")
        }
    }

    /// The About panel shows Credits.rtf from the bundle: the credit that CC BY asks for, with
    /// the license's address, and the name of every logo the app carries, in each language.
    @Test(arguments: AppLocale.supported)
    func theAboutPanelCreditsTheLogos(language: String) throws {
        let url = try #require(Bundle.main.url(forResource: "Credits", withExtension: "rtf", subdirectory: nil, localization: language))
        let credits = try NSAttributedString(url: url, options: [:], documentAttributes: nil)
        #expect(credits.string.contains("Jason Long") && credits.string.contains("Google"), "\(language)")
        let license = (credits.string as NSString).range(of: "Creative Commons")
        try #require(license.location != NSNotFound, "\(language)")
        // The reader gives a link as a URL or as a String.
        let link = credits.attribute(.link, at: license.location, effectiveRange: nil)
        #expect(((link as? URL)?.absoluteString ?? link as? String) == "https://creativecommons.org/licenses/by/3.0/", "\(language)")
        #expect(!credits.string.hasSuffix("\n"), "\(language)")
        // An asset is named after its owner: ClaudeMark is Claude's.
        for logo in Self.logos where logo != "GitHubTab" {
            let owner = String(logo.dropLast("Mark".count))
            #expect(logo.hasSuffix("Mark") && credits.string.contains(owner), "\(owner) in \(language)")
        }
    }
}
