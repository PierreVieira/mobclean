import AppKit
import MobcleanKit
import Testing
@testable import mobclean

/// The logos of others in the asset catalog: each agent mobclean sets up has one, and it is there.
@MainActor
struct BrandMarkTests {
    @Test func everySupportedAgentHasItsLogo() throws {
        for agent in SupportedAgent.allCases {
            let name = try #require(AgentMark.logo(id: agent.id), "\(agent.id)")
            let image = try #require(NSImage(named: name), "\(name)")
            #expect(image.isTemplate, "\(name)")
        }
        #expect(NSImage(named: "GitHubMark")?.isTemplate == true)
    }

    @Test func everySectionLogoIsInTheCatalog() {
        for name in SidebarSection.allCases.compactMap(\.brandMark) {
            #expect(NSImage(named: name)?.isTemplate == true, "\(name)")
        }
    }

    @Test func grokSetUpByHandHasItsLogo() {
        #expect(AgentMark.logo(id: "grok") == "GrokMark")
        #expect(AgentMark.logo(id: AgentConnector.suggestedID("Grok Build")) == "GrokMark")
        #expect(NSImage(named: "GrokMark")?.isTemplate == true)
    }

    @Test func anyOtherAgentSetUpByHandKeepsItsInitials() {
        #expect(AgentMark.logo(id: "my-agent") == nil)
        #expect(AgentMark.logo(id: "claude") == nil)
        #expect(AgentMark.logo(id: "grokking") == nil)
    }
}
