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
}
