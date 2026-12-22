import Foundation

/// Something that happened in the app, as Google Analytics counts it. Every event is made
/// here and has its row in docs/analytics.md: kinds, counts and ranges, never a name, a path,
/// a branch, a repository or a message.
public struct UsageEvent: Hashable, Sendable, Encodable {
    /// What a parameter can be.
    public enum Value: Hashable, Sendable, Encodable {
        case text(String)
        case number(Int)

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .text(let s): try c.encode(s)
            case .number(let n): try c.encode(n)
            }
        }
    }

    public let name: String
    public let params: [String: Value]

    /// Private to this file, so no event is made out of the catalog.
    private init(_ name: String, _ params: [String: Value]) {
        self.name = name
        self.params = params
    }

    static func appLaunched(openedForAgent: Bool, scans: ScanFrequency) -> Self {
        .init("app_launched", ["opened_for_agent": yesNo(openedForAgent), "scans": .text(scans.rawValue)])
    }

    static func onboardingFinished(gitHub: GitHubMode, folders: Int) -> Self {
        .init("onboarding_finished", ["github": .text(gitHub.rawValue), "folders": .number(folders)])
    }

    static func scanFinished(_ summary: ReportSummary, problems: Int, seconds: Int) -> Self {
        .init("scan_finished", ["safe_items": .number(summary.removeCount), "safe_size": size(summary.removeBytes),
                                "problems": .number(problems), "seconds": .number(seconds)])
    }

    static func scanFailed(missingCommand: Bool) -> Self {
        .init("scan_failed", ["reason": .text(missingCommand ? "command_missing" : "other")])
    }

    /// A clean the user or an agent started, once it ended.
    static func cleanFinished(_ s: CleanSummary, by who: Who) -> Self {
        .init("clean_finished", ["by": .text(who.rawValue), "kind": .text(s.isBranches ? "branches" : "items"),
                                 "removed": .number(s.result.removed.count), "failed": .number(s.result.failed.count),
                                 "skipped": .number(s.result.skipped.count), "freed_size": size(s.result.freedBytes),
                                 "stopped": yesNo(s.stopped)])
    }

    static func broughtBack(_ how: How, by who: Who, worked: Bool) -> Self {
        .init("item_brought_back", ["how": .text(how.rawValue), "by": .text(who.rawValue), "worked": yesNo(worked)])
    }

    static func agentConnected(_ id: String) -> Self { .init("agent_connected", ["agent": agent(id)]) }
    static func agentDisconnected(_ id: String) -> Self { .init("agent_disconnected", ["agent": agent(id)]) }

    static func agentRequestDeclined(_ purpose: AgentRequest.Purpose, expired: Bool) -> Self {
        .init("agent_request_declined", ["what": .text(purpose.rawValue), "how": .text(expired ? "expired" : "denied")])
    }

    enum Who: String { case user, agent }
    enum How: String { case restore, recreate }

    private static func yesNo(_ b: Bool) -> Value { .text(b ? "yes" : "no") }

    /// One of the agents mobclean knows. Of one set up by hand, whose name the user typed,
    /// only that it is another.
    private static func agent(_ id: String) -> Value { .text(SupportedAgent(rawValue: id)?.rawValue ?? "other") }

    /// A range: the exact size would be one of a kind.
    static func size(_ bytes: Int64) -> Value {
        let gb: Int64 = 1_000_000_000
        let range = switch bytes {
        case ...0: "none"
        case ..<gb: "under_1_gb"
        case ..<(5 * gb): "1_to_5_gb"
        case ..<(20 * gb): "5_to_20_gb"
        case ..<(100 * gb): "20_to_100_gb"
        default: "over_100_gb"
        }
        return .text(range)
    }
}
