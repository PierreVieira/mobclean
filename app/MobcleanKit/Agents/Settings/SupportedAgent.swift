import Foundation

/// The agents whose settings mobclean can edit.
public enum SupportedAgent: String, CaseIterable, Sendable, Identifiable {
    case claudeCode = "claude-code"
    case codex
    case antigravity
    case grokBuild = "grok-build"
    case claudeDesktop = "claude-desktop"

    /// Of its connection: what its settings pass as `--agent`.
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .grokBuild: "Grok Build"
        case .claudeDesktop: "Claude Desktop"
        }
    }

    var connection: AgentConnection { AgentConnection(id: id, name: name) }

    /// Its maker's logo, in the app's asset catalog.
    public var logo: String {
        switch self {
        case .claudeCode, .claudeDesktop: "ClaudeMark"
        case .codex: "OpenAIMark"
        case .antigravity: "AntigravityMark"
        case .grokBuild: "GrokMark"
        }
    }

    /// From the home folder, as each vendor documents it:
    /// - https://code.claude.com/docs/en/mcp (user scope)
    /// - https://learn.chatgpt.com/docs/extend/mcp (shared by the ChatGPT app, the CLI and the IDE extension)
    /// - https://antigravity.google/docs/mcp/ (global configuration)
    /// - https://docs.grok.com/build/features/mcp-servers
    /// - https://modelcontextprotocol.io/docs/develop/connect-local-servers
    var settingsPath: String {
        switch self {
        case .claudeCode: ".claude.json"
        case .codex: ".codex/config.toml"
        case .antigravity: ".gemini/config/mcp_config.json"
        case .grokBuild: ".grok/config.toml"
        case .claudeDesktop: "Library/Application Support/Claude/claude_desktop_config.json"
        }
    }

    func document(_ bytes: [UInt8]) throws -> any SettingsDocument {
        self == .codex || self == .grokBuild ? try TOMLSettings(bytes) : try JSONSettings(bytes)
    }

    /// What tells it is on this Mac: folders it makes in the home folder, and its app.
    private var traces: (home: [String], app: String?) {
        switch self {
        case .claudeCode: ([".claude.json", ".claude"], nil)
        case .codex: ([".codex"], "Codex.app")
        // ~/.gemini alone can be Gemini CLI's.
        case .antigravity: ([".gemini/antigravity", ".gemini/config"], "Antigravity.app")
        case .grokBuild: ([".grok"], nil)
        case .claudeDesktop: (["Library/Application Support/Claude"], "Claude.app")
        }
    }

    func isFound(home: URL, applications: [URL]) -> Bool {
        let files = FileManager.default
        return traces.home.contains { files.fileExists(atPath: home.appendingPathComponent($0).path) }
            || traces.app.map { app in applications.contains { files.fileExists(atPath: $0.appendingPathComponent(app).path) } } ?? false
    }
}

/// The command inside the app, which an agent's settings have to name.
public enum HelperPath: Hashable, Sendable {
    case usable(String)
    /// The app runs from a disk image, or from the temporary place macOS opens a download
    /// in: that path won't last.
    case temporary
    /// This build has no command inside it.
    case missing

    static let inBundle = ".app/Contents/Helpers/mobclean"

    public init(app: URL = Bundle.main.bundleURL) {
        let helper = app.appendingPathComponent("Contents/Helpers/mobclean").path
        guard helper.hasSuffix(Self.inBundle), FileManager.default.isExecutableFile(atPath: helper) else {
            self = .missing
            return
        }
        // Disk images mobclean comes in, and what macOS translocates, are read-only.
        let isReadOnly = (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
        self.init(helper: helper, isReadOnly: isReadOnly)
    }

    init(helper: String, isReadOnly: Bool) {
        self = isReadOnly || helper.contains("/AppTranslocation/") ? .temporary : .usable(helper)
    }

    public var path: String? { if case .usable(let p) = self { p } else { nil } }
}

extension AgentConnection {
    /// The logo that labels the connection where mobclean lists what was set up, by its id: an
    /// agent mobclean sets up itself, or Grok set up by hand under another id the user
    /// wrote ("grok"). Any other has none. Whoever starts the server
    /// claims the id, so a request to approve never shows it.
    public var logo: String? {
        SupportedAgent(rawValue: id)?.logo ?? (id == "grok" || id.hasPrefix("grok-") ? "GrokMark" : nil)
    }
}
