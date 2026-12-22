import Darwin
import Foundation
import Testing
@testable import MobcleanKit

/// A home folder of a test's own: no test reads or writes the user's.
@MainActor
private final class Home {
    static let helper = "/Applications/mobclean.app/Contents/Helpers/mobclean"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mobclean-home-\(UUID().uuidString)", isDirectory: true)
    var data: URL { url.appendingPathComponent("data") }
    let store: AgentStore
    var connector: AgentConnector

    init(_ files: [String: String] = [:], helper: HelperPath = .usable(Home.helper), connections: [AgentConnection] = []) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent("data"), withIntermediateDirectories: true)
        store = AgentStore(directory: url.appendingPathComponent("data"))
        for c in connections { try store.connect(c) }
        for (path, text) in files {
            let file = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        connector = AgentConnector(store: store, helper: helper, home: url, applications: [url.appendingPathComponent("Apps")],
                                   commandFolders: [url.appendingPathComponent("bin").path], directory: url.appendingPathComponent("data"))
        // Nothing is read until Settings > Agents asks.
        #expect(connector.rows.isEmpty)
        connector.refresh()
    }

    deinit {
        for path in [".claude.json", ".codex", "data", ""] { chmod(url.appendingPathComponent(path).path, 0o700) }
        try? FileManager.default.removeItem(at: url)
    }

    func text(_ path: String) -> String? { try? String(contentsOf: url.appendingPathComponent(path), encoding: .utf8) }
    func mode(_ path: String) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(path).path))?[.posixPermissions] as? Int }
    var copies: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: data.appendingPathComponent("agent-settings-copies").path)) ?? []).sorted() }
    var drafts: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0.hasPrefix(".mobclean-") } }

    func plan(_ agent: SupportedAgent) throws -> AgentConnector.Plan {
        connector.askToConnect(agent)
        guard case .connect(let plan) = connector.step else { throw Failure(step: connector.step) }
        return plan
    }

    func status(_ id: String) -> AgentConnector.Status? { connector.rows.first { $0.id == id }?.status }
    struct Failure: Error { var step: AgentConnector.Step? }
}

private let someSettings = "{\n  \"numStartups\": 3,\n  \"mcpServers\": {\n    \"docs\": {}\n  }\n}\n"
private func obstacle(_ agent: SupportedAgent, _ p: SettingsProblem) -> AgentConnector.Obstacle { .init(agent: agent, problem: p) }

@MainActor
@Suite("Connecting agents")
struct AgentConnectorTests {
    @Test func findsTheAgentsOfThisMac() throws {
        #expect(try Home().connector.rows.isEmpty)
        // Gemini CLI's folder isn't Antigravity.
        #expect(try Home([".gemini/settings.json": "{}"]).connector.rows.isEmpty)
        let h = try Home([".claude/x": "", ".codex/x": "", "Apps/Claude.app/x": "", ".gemini/config/x": ""],
                         connections: [AgentConnection(id: "cursor", name: "Cursor")])
        #expect(h.connector.rows.map(\.id) == ["claude-code", "codex", "antigravity", "claude-desktop", "cursor"])
        #expect(h.connector.rows.map(\.isConnected) == [false, false, false, false, true])
        #expect(h.connector.rows[1].file == "~/.codex/config.toml")
        #expect(h.status("cursor") == .byHand)
    }

    @Test func keepsAGrokSetUpByHand() throws {
        let h = try Home([".grok/x": ""], connections: [AgentConnection(id: "grok-build", name: "My Grok")])
        #expect(h.status("grok-build") == .byHand)
        #expect(h.connector.rows.map(\.connection.name) == ["My Grok"])
    }

    @Test(arguments: SupportedAgent.allCases)
    func connectsAndDisconnects(agent: SupportedAgent) throws {
        let before = agent == .codex || agent == .grokBuild ? "# mine\nmodel = \"x\"\n" : someSettings
        let h = try Home([agent.settingsPath: before])
        chmod(h.connector.url(agent).path, 0o640)
        let plan = try h.plan(agent)
        #expect(plan.kind == .add && !plan.isNew)
        // Asking writes nothing.
        #expect(h.text(agent.settingsPath) == before && h.store.connections.isEmpty && h.copies.isEmpty)
        h.connector.connect(plan)
        #expect(h.connector.step == .connected(agent))
        #expect(h.store.connection(agent.id)?.name == agent.name)
        #expect(h.status(agent.id) == .connected)
        #expect(h.mode(agent.settingsPath) == 0o640)
        #expect(h.copies.count == 1)
        let copy = "data/agent-settings-copies/" + h.copies[0]
        #expect(h.text(copy) == before && h.mode(copy) == 0o600 && h.mode("data/agent-settings-copies") == 0o700)
        // Once more: nothing to write.
        let again = try h.plan(agent)
        #expect(again.kind == .nothing && again.lines.allSatisfy { $0.kind == .same })
        h.connector.connect(again)
        #expect(h.copies.count == 1)

        let c = try #require(h.store.connection(agent.id))
        h.connector.askToDisconnect(c)
        #expect(h.connector.step == .disconnect(c))
        h.connector.disconnect(c)
        #expect(h.connector.step == nil && h.store.connections.isEmpty)
        #expect(h.text(agent.settingsPath) == before)
        #expect(h.status(agent.id) == .notConnected)
    }

    @Test func makesAFileThatIsntThere() throws {
        let h = try Home(["Apps/Antigravity.app/x": ""])
        let plan = try h.plan(.antigravity)
        #expect(plan.isNew)
        h.connector.connect(plan)
        #expect(h.status("antigravity") == .connected && h.copies.isEmpty)
        #expect(h.mode(SupportedAgent.antigravity.settingsPath) == 0o600)
    }

    @Test func aDamagedFileIsLeftAlone() throws {
        let bad = "{\n  \"a\": 1\n  \"b\": 2\n}"
        let h = try Home([".claude.json": bad])
        h.connector.askToConnect(.claudeCode)
        #expect(h.connector.step == .cantConnect(obstacle(.claudeCode, .syntax(.init(line: 3, reason: .expectedComma)))))
        #expect(h.text(".claude.json") == bad && h.store.connections.isEmpty)
        // One connected before the damage keeps its access, and can lose it.
        try h.store.connect(.init(id: "claude-code", name: "Claude Code"))
        h.connector.refresh()
        #expect(h.status("claude-code") == .unknown(.syntax(.init(line: 3, reason: .expectedComma))))
        h.connector.disconnect(try #require(h.store.connection("claude-code")))
        #expect(h.store.connections.isEmpty)
        #expect(h.connector.step == .linesLeft(obstacle(.claudeCode, .syntax(.init(line: 3, reason: .expectedComma)))))
        #expect(h.text(".claude.json") == bad)
        // Fixed, it finishes.
        try Data(someSettings.utf8).write(to: h.connector.url(.claudeCode))
        h.connector.removeLines(.claudeCode)
        #expect(h.connector.step == nil)
    }

    @Test func aReadOnlyFileIsRespected() throws {
        let h = try Home([".claude.json": someSettings])
        let plan = try h.plan(.claudeCode)
        chmod(h.connector.url(.claudeCode).path, 0o400)
        h.connector.connect(plan)
        #expect(h.connector.step == .cantConnect(obstacle(.claudeCode, .readOnly)))
        // No access without the lines.
        #expect(h.store.connections.isEmpty && h.text(".claude.json") == someSettings && h.drafts.isEmpty)

        chmod(h.connector.url(.claudeCode).path, 0o600)
        h.connector.connect(try h.plan(.claudeCode))
        chmod(h.connector.url(.claudeCode).path, 0o400)
        let connected = h.text(".claude.json")
        h.connector.disconnect(try #require(h.store.connection("claude-code")))
        #expect(h.store.connections.isEmpty)
        #expect(h.connector.step == .linesLeft(obstacle(.claudeCode, .readOnly)))
        #expect(h.text(".claude.json") == connected)
    }

    @Test func aReadOnlyFolderAndAnUnreadableFile() throws {
        let h = try Home([".codex/config.toml": "a = 1\n"])
        let plan = try h.plan(.codex)
        chmod(h.url.appendingPathComponent(".codex").path, 0o500)
        h.connector.connect(plan)
        #expect(h.connector.step == .cantConnect(obstacle(.codex, .readOnly)))
        chmod(h.url.appendingPathComponent(".codex").path, 0o700)
        chmod(h.connector.url(.codex).path, 0)
        h.connector.askToConnect(.codex)
        guard case .cantConnect(let o) = h.connector.step, case .unreadable = o.problem else { Issue.record("\(String(describing: h.connector.step))"); return }
        chmod(h.connector.url(.codex).path, 0o600)
    }

    @Test func followsALink() throws {
        let h = try Home(["dotfiles/claude.json": someSettings])
        let link = h.url.appendingPathComponent(".claude.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "dotfiles/claude.json")
        h.connector.connect(try h.plan(.claudeCode))
        #expect(h.connector.step == .connected(.claudeCode))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "dotfiles/claude.json")
        #expect(h.text("dotfiles/claude.json")?.contains("mobclean") == true)
        // A link to nothing isn't a missing file.
        try FileManager.default.removeItem(at: h.url.appendingPathComponent("dotfiles/claude.json"))
        h.connector.refresh()
        guard case .unknown(.unreadable) = h.status("claude-code") else { Issue.record("\(String(describing: h.status("claude-code")))"); return }
        // Nor is a folder a file.
        try FileManager.default.createDirectory(at: h.url.appendingPathComponent("dotfiles/claude.json"), withIntermediateDirectories: true)
        h.connector.refresh()
        guard case .unknown(.unreadable) = h.status("claude-code") else { Issue.record("a folder was read"); return }
    }

    @Test func aFileThatChangedIsNotWritten() throws {
        let h = try Home([".claude.json": someSettings])
        let plan = try h.plan(.claudeCode)
        let changed = someSettings.replacingOccurrences(of: "3", with: "4")
        try Data(changed.utf8).write(to: h.connector.url(.claudeCode))
        h.connector.connect(plan)
        #expect(h.text(".claude.json") == changed && h.store.connections.isEmpty && h.copies.isEmpty)
        // The screen now has the lines of the new file, and says so.
        #expect(h.connector.hasNewLines)
        h.connector.connect(plan)
        #expect(h.connector.step == .connected(.claudeCode))
        #expect(h.text(".claude.json")?.contains("\"numStartups\": 4") == true)
    }

    @Test func aFileThatChangesAtTheLastMomentIsNotWritten() throws {
        let h = try Home([".claude.json": someSettings])
        let plan = try h.plan(.claudeCode)
        let file = h.connector.url(.claudeCode)
        SettingsFile.$beforeReplacing.withValue({ try? Data("{}".utf8).write(to: file) }) { h.connector.connect(plan) }
        #expect(h.text(".claude.json") == "{}" && h.store.connections.isEmpty && h.drafts.isEmpty)
        // The copy of a change that wasn't made doesn't push older ones out.
        #expect(h.copies.isEmpty)
        // Nor one that appears where there was none.
        let missing = try Home(["Apps/Antigravity.app/x": ""])
        let new = try missing.plan(.antigravity), path = missing.connector.url(.antigravity)
        SettingsFile.$beforeReplacing.withValue({ try? Data("{}".utf8).write(to: path) }) { missing.connector.connect(new) }
        #expect(missing.text(SupportedAgent.antigravity.settingsPath) == "{}" && missing.store.connections.isEmpty)
    }

    /// Something else writes the file while the lines are taken out: tried three times.
    @Test(arguments: [2, 3]) func disconnectingTriesAgain(changes: Int) throws {
        let h = try Home([".claude.json": someSettings])
        h.connector.connect(try h.plan(.claudeCode))
        let file = h.connector.url(.claudeCode), connection = try #require(h.store.connection("claude-code"))
        let tries = Collector<Int>()
        SettingsFile.$beforeReplacing.withValue({
            tries.add(1)
            guard tries.values.count <= changes, let text = try? String(contentsOf: file, encoding: .utf8) else { return }
            try? Data((text + "\n").utf8).write(to: file)
        }) { h.connector.disconnect(connection) }
        #expect(tries.values.count == 3 && h.store.connections.isEmpty)
        #expect(h.connector.step == (changes == 3 ? .linesLeft(obstacle(.claudeCode, .changed)) : nil))
        #expect(h.text(".claude.json")?.contains("mobclean") == (changes == 3))
    }

    @Test func theScreenFollowsTheFile() throws {
        let h = try Home([".claude.json": someSettings])
        let plan = try h.plan(.claudeCode)
        h.connector.lookAgain()
        #expect(h.connector.step == .connect(plan))
        // Something else in the file: the same lines still hold.
        try Data(someSettings.replacingOccurrences(of: "3", with: "4").utf8).write(to: h.connector.url(.claudeCode))
        h.connector.lookAgain()
        #expect(!h.connector.hasNewLines && h.connector.step != .connect(plan))
        // Caught halfway through a write: it waits before it says the file has an error.
        let whole = try #require(h.text(".claude.json")), before = h.connector.step
        try Data("{\n".utf8).write(to: h.connector.url(.claudeCode))
        h.connector.lookAgain()
        h.connector.lookAgain()
        #expect(h.connector.step == before)
        try Data(whole.utf8).write(to: h.connector.url(.claudeCode))
        h.connector.lookAgain()
        #expect(h.connector.step == before)
        try Data("{\n".utf8).write(to: h.connector.url(.claudeCode))
        for _ in 1...3 { h.connector.lookAgain() }
        #expect(h.connector.step == .cantConnect(obstacle(.claudeCode, .syntax(.init(line: 2, reason: .endsEarly)))))
        try Data(whole.utf8).write(to: h.connector.url(.claudeCode))
        h.connector.askToConnect(.claudeCode)
        // A `mobclean` that wasn't there: the lines are others, and a click on the old ones does nothing.
        try Data(someSettings.replacingOccurrences(of: "\"docs\": {}", with: "\"mobclean\": {\"url\": \"x\"}").utf8).write(to: h.connector.url(.claudeCode))
        h.connector.lookAgain()
        #expect(h.connector.hasNewLines)
        h.connector.connect(plan)
        #expect(h.store.connections.isEmpty)
        guard case .connect(let new) = h.connector.step else { Issue.record("no lines"); return }
        #expect(new.kind == .replace)
        h.connector.close()
        h.connector.lookAgain()
        h.connector.connect(new)
        #expect(h.connector.step == nil && h.store.connections.isEmpty)
    }

    @Test func anEntryOfSomethingElseIsShownAndKept() throws {
        let other = "{\n  \"mcpServers\": {\n    \"mobclean\": {\n      \"command\": \"/usr/local/bin/mobclean\",\n      \"args\": [\"mcp\"]\n    }\n  }\n}"
        let h = try Home([".claude.json": other], connections: [AgentConnection(id: "claude-code", name: "Claude Code")])
        #expect(h.status("claude-code") == .linesMissing)
        h.connector.disconnect(try #require(h.store.connection("claude-code")))
        // Nothing of mobclean's was there to take out.
        #expect(h.connector.step == nil && h.store.connections.isEmpty)
        #expect(h.text(".claude.json") == other)
        let plan = try h.plan(.claudeCode)
        #expect(plan.kind == .replace && plan.lines.contains { $0.kind == .removed && $0.text.contains("/usr/local/bin") })
        h.connector.connect(plan)
        #expect(h.status("claude-code") == .connected)
        #expect(h.copies.count == 1)
    }

    /// Homebrew links the command: by the link's path or by its name, it is this helper.
    @Test func aLinkToTheHelperIsOurs() throws {
        let h = try Home(["App/mobclean.app/Contents/Helpers/mobclean": "x", "other/mobclean": "x"])
        let helper = h.url.appendingPathComponent("App/mobclean.app/Contents/Helpers/mobclean").path
        try FileManager.default.createDirectory(at: h.url.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let link = h.url.appendingPathComponent("bin/mobclean").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: helper)
        h.connector = AgentConnector(store: h.store, helper: .usable(helper), home: h.url, applications: [], commandFolders: [h.url.appendingPathComponent("bin").path], directory: h.data)
        try h.store.connect(.init(id: "claude-code", name: "Claude Code"))
        func status(_ command: String) throws -> AgentConnector.Status? {
            try Data(#"{"mcpServers": {"mobclean": {"command": "\#(command)", "args": ["mcp", "--agent", "claude-code"]}}}"#.utf8).write(to: h.connector.url(.claudeCode))
            h.connector.refresh()
            return h.status("claude-code")
        }
        #expect(try status(h.url.path + "/other/mobclean") == .linesMissing)
        #expect(try status("nothing-here") == .linesMissing && status("./mobclean") == .linesMissing)
        #expect(try status(link) == .connected)
        #expect(try status("mobclean") == .connected)
        #expect(try h.plan(.claudeCode).kind == .nothing)
        h.connector.disconnect(try #require(h.store.connection("claude-code")))
        #expect(h.text(".claude.json") == #"{"mcpServers": {}}"#)
    }

    @Test func theAppMoved() throws {
        let old = Home.helper.replacingOccurrences(of: "/Applications", with: "/Users/dev/Downloads")
        let toml = "[mcp_servers.mobclean]\ncommand = \"\(old)\"\nargs = [\"mcp\", \"--agent\", \"codex\"]\ntool_timeout_sec = 90\n"
        let codex = AgentConnection(id: "codex", name: "Codex")
        let h = try Home([".codex/config.toml": toml], connections: [codex])
        #expect(h.status("codex") == .elsewhere(oldIsThere: false))
        let plan = try h.plan(.codex)
        #expect(plan.kind == .move && plan.lines.filter { $0.kind != .same }.count == 2)
        h.connector.connect(plan)
        #expect(h.status("codex") == .connected)
        #expect(h.text(".codex/config.toml") == toml.replacingOccurrences(of: old, with: Home.helper))

        // From a disk image, nothing says to update, and nothing is written.
        let image = try Home([".codex/config.toml": toml], helper: .temporary, connections: [codex])
        #expect(image.status("codex") == .connected)
        image.connector.askToConnect(.codex)
        #expect(image.connector.step == nil)
        #expect(image.connector.commandLine("codex") == nil)
        // Its own lines go wherever the app is.
        image.connector.disconnect(codex)
        #expect(image.text(".codex/config.toml") == "")
    }

    @Test func anotherCopyThatIsStillThere() throws {
        let h = try Home()
        let copy = h.url.appendingPathComponent("Old/mobclean.app/Contents/Helpers/mobclean")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: copy.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        try FileManager.default.createDirectory(at: h.url.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try Data("[mcp_servers.mobclean]\ncommand = \"\(copy.path)\"\nargs = [\"mcp\", \"--agent\", \"codex\"]\n".utf8).write(to: h.connector.url(.codex))
        try h.store.connect(.init(id: "codex", name: "Codex"))
        h.connector.refresh()
        #expect(h.status("codex") == .elsewhere(oldIsThere: true))
        // Where the app is: only a place that lasts is written.
        let app = copy.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        #expect(HelperPath(app: app) == .usable(app.path + "/Contents/Helpers/mobclean"))
        #expect(HelperPath(app: h.url) == .missing)
        #expect(HelperPath(helper: "/Volumes/mobclean/mobclean.app/Contents/Helpers/mobclean", isReadOnly: true) == .temporary)
        #expect(HelperPath(helper: "/private/var/folders/x/AppTranslocation/Y/d/mobclean.app/Contents/Helpers/mobclean", isReadOnly: false) == .temporary)
    }

    @Test func aListOfAgentsThatCantBeWritten() throws {
        let h = try Home([".claude.json": someSettings])
        let plan = try h.plan(.claudeCode)
        let damaged = h.data.appendingPathComponent("agents.json")
        try Data("{".utf8).write(to: damaged)
        h.connector.connect(plan)
        #expect(h.connector.step == .notSaved(.init(id: "claude-code", name: "Claude Code")))
        #expect(h.text(".claude.json") == someSettings && h.store.isUnreadable)
        h.connector.setUp(name: "Cursor", id: "cursor")
        #expect(h.connector.step == .notSaved(.init(id: "cursor", name: "Cursor")))
        try FileManager.default.removeItem(at: damaged)

        // Its access stays, and so do its lines.
        h.connector.connect(try h.plan(.claudeCode))
        let connected = h.text(".claude.json")
        chmod(h.data.path, 0o500)
        let c = try #require(h.store.connection("claude-code"))
        h.connector.disconnect(c)
        chmod(h.data.path, 0o700)
        #expect(h.connector.step == .notSaved(c) && h.store.connection("claude-code") != nil)
        #expect(h.text(".claude.json") == connected)
    }

    @Test func withoutACopyNothingIsWritten() throws {
        let h = try Home([".claude.json": someSettings, "data/agent-settings-copies": "in the way"])
        h.connector.connect(try h.plan(.claudeCode))
        guard case .cantConnect(let o) = h.connector.step, case .copyFailed = o.problem else { Issue.record("\(String(describing: h.connector.step))"); return }
        #expect(h.text(".claude.json") == someSettings && h.store.connections.isEmpty)
    }

    /// A connection there was before isn't lost when its lines can't be written again.
    @Test func reconnectingThatFailsKeepsTheAccess() throws {
        let h = try Home([".claude.json": someSettings], connections: [AgentConnection(id: "claude-code", name: "Claude Code")])
        #expect(h.status("claude-code") == .linesMissing)
        let plan = try h.plan(.claudeCode)
        chmod(h.connector.url(.claudeCode).path, 0o400)
        h.connector.connect(plan)
        #expect(h.connector.step == .cantConnect(obstacle(.claudeCode, .readOnly)))
        #expect(h.store.connection("claude-code") != nil && h.status("claude-code") == .linesMissing)
    }

    @Test func keepsTheNewestCopies() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mobclean-copies-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let copies = SettingsCopies(folder: folder)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try copies.save([0], of: "codex", fileExtension: "toml", now: now)
        for i in 1...6 { _ = try copies.save([UInt8(i)], of: "claude-code", fileExtension: "json", now: now.addingTimeInterval(Double(i / 2))) }
        copies.dropOld(of: "claude-code")
        let all = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(all.filter { $0.hasPrefix("claude-code_") }.count == 5 && all.filter { $0.hasPrefix("codex_") }.count == 1)
        #expect(try Data(contentsOf: folder.appendingPathComponent(all[0])) == Data([2]))
    }

    @Test func byHand() throws {
        let h = try Home()
        #expect(AgentConnector.suggestedID("My Ágent 2!") == "my-agent-2")
        #expect(AgentConnector.suggestedID("日本") == "")
        #expect(h.connector.issue(id: "") == .invalid && h.connector.issue(id: "A") == .invalid)
        #expect(h.connector.issue(id: "codex") == .taken && h.connector.issue(id: "cursor") == nil)
        h.connector.askToSetUp()
        #expect(h.connector.step == .setUp)
        h.connector.setUp(name: " \n", id: "cursor")
        h.connector.setUp(name: "Codex", id: "codex")
        #expect(h.store.connections.isEmpty)
        h.connector.setUp(name: "Cur\nsor", id: "cursor")
        #expect(h.connector.step == nil && h.store.connection("cursor")?.name == "Cur sor")
        #expect(h.connector.issue(id: "cursor") == .taken)
        #expect(h.connector.commandLine("cursor") == Home.helper + " mcp --agent cursor")
        let spaced = AgentConnector(store: h.store, helper: .usable("/My Apps/it's/mobclean"), home: h.url, applications: [], directory: h.data)
        #expect(spaced.commandLine("x") == #"'/My Apps/it'\''s/mobclean' mcp --agent x"#)
        let c = try #require(h.store.connection("cursor"))
        h.connector.showCommand(c)
        #expect(h.connector.step == .command(c))
        h.connector.disconnect(c)
        #expect(h.connector.step == nil && h.connector.rows.isEmpty)
    }

    @Test func disconnectingCancelsAndFixturesAreCopied() throws {
        let scanner = FixtureScanner(directory: Fixtures.url("standard"))
        let prefs = Preferences(defaults: freshDefaults())
        #expect(prefs.notifyAgentRequests)
        prefs.notifyAgentRequests = false
        let home = Fixtures.url("agents-home")
        let service = try AgentService(scanner: scanner, preferences: prefs, requests: nil, home: home)
        let connector = service.connector
        connector.refresh()
        #expect(connector.rows.map(\.id) == ["claude-code", "codex", "antigravity", "claude-desktop"])
        #expect(connector.rows[1].status == .elsewhere(oldIsThere: false))
        connector.askToConnect(.claudeDesktop)
        guard case .connect(let plan) = connector.step else { Issue.record("no plan"); return }
        connector.connect(plan)
        #expect(connector.rows[3].status == .connected)
        #expect(try String(contentsOf: home.appendingPathComponent(SupportedAgent.claudeDesktop.settingsPath), encoding: .utf8) == "{}\n")
        connector.askToConnect(.antigravity)
        guard case .cantConnect = connector.step else { Issue.record("a damaged file was read"); return }
        #expect(MobcleanFolder.home(environment: ["HOME": "/x"]).path == "/x")
    }
}
