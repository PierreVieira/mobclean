import MobcleanKit
import SwiftUI

/// What the app says about an agent's request. Names come from the disk: they only go in
/// as arguments of plain strings, shown as they are (`Text(verbatim:)`), never as markup.
@MainActor
enum AgentText {
    /// "Claude Code wants to remove 5 items".
    static func title(_ r: AgentRequest) -> String {
        appString("\(r.agent.displayName) wants to remove \(r.ids.count) items")
    }

    static func connection(_ r: AgentRequest) -> String {
        appString("Your \(r.agent.displayName) connection")
    }

    static func expires(_ r: AgentRequest, at now: Date) -> String {
        appString("expires in \(r.minutesLeft(at: now)) min")
    }

    /// Who may be asking, said wherever something can be approved.
    static func whoAsks(_ r: AgentRequest) -> String {
        appString("Asked through your \(r.agent.displayName) connection. mobclean can’t verify which app is using it: another program on this Mac could ask in its name.")
    }

    /// "3 Git worktrees and 1 Android emulator", by section.
    static func kinds(_ items: [Item]) -> String {
        SidebarSection.categories.compactMap { section -> String? in
            let n = items.count { $0.section == section }
            guard n > 0 else { return nil }
            return switch section {
            case .worktrees: appString("\(n) worktrees")
            case .branches: appString("\(n) branches")
            case .android: appString("\(n) Android items")
            case .ios: appString("\(n) simulators")
            case .xcode: appString("\(n) Xcode items")
            case .gradle: appString("\(n) Gradle items")
            default: appString("\(n) other items")
            }
        }
        .formatted(.list(type: .and).locale(AppLocale.current))
    }

    /// What ticking an item for review may lose: a name in bold, then the rest.
    static func warning(_ item: Item) -> (head: String, rest: String)? {
        guard item.verdict == .review else { return nil }
        let name = item.name.onOneLine
        if item.onlyLocalCommits > 0 {
            return (appString("\(name) has \(item.onlyLocalCommits) commits that exist only on this Mac."),
                    appString("If you tick it, mobclean saves them first, and you can restore the branch from History."))
        }
        if let work = item.unsavedWork {
            return (work.unpushed > 0 ? appString("\(name) has \(work.unpushed) unpushed commits.") : appString("\(name) has uncommitted changes."),
                    appString("If you tick it, its branch is kept and uncommitted work is saved first."))
        }
        return ReasonText.warning(item).map { (name + ":", $0) }
    }

    /// The decision of an item that changed after it was approved, as the clean found it.
    static func now(_ skip: CleanResult.Skipped) -> String? {
        guard let reason = skip.itemReason, !reason.isEmpty else { return nil }
        return appString("Now: \(reason.onOneLine).")
    }

    /// A request that is over: its title, and what it means.
    static func ending(_ r: AgentRequest) -> (title: String, text: String)? {
        let agent = r.agent.displayName
        switch r.state {
        case .checking, .waiting, .removing: return nil
        case .denied:
            return (appString("You didn’t allow it"), appString("Nothing was removed, and \(agent) is told so."))
        case .expired:
            return (appString("\(agent)’s request expired"),
                    appString("You didn’t answer in 10 minutes, so nothing was removed. Ask \(agent) to send it again."))
        case .canceled:
            return (appString("This request was canceled"),
                    appString("\(agent) was disconnected from mobclean before you answered, so nothing was removed. To clean the items yourself, use Overview."))
        case .refused(.unknownIDs):
            return (appString("mobclean refused \(agent)’s request"),
                    appString("mobclean doesn’t find \(r.unknownIDs.count) of the items it asked for, so nothing was removed. \(agent) has to scan again."))
        case .refused(.nothingToRemove):
            return (appString("mobclean refused \(agent)’s request"),
                    appString("mobclean keeps every item it asked for: they are in use or still needed. Nothing was removed."))
        case .checkFailed(let message):
            return (appString("mobclean couldn’t check the items"), message.onOneLine + " " + appString("Nothing was removed."))
        case .done(let s): return done(s)
        }
    }

    private static func done(_ s: CleanSummary) -> (title: String, text: String) {
        let left = s.items.count - s.removedCount
        let freed = ByteFormat.string(s.result.freedBytes)
        let title = if s.error ?? s.result.error != nil {
            appString("The removal didn’t finish")
        } else if s.removedCount == 0 {
            appString("Nothing was removed")
        } else if s.result.freedBytes == 0 {
            left == 0 ? appString("Removed \(s.removedCount) items") : appString("Removed \(s.removedCount) of \(s.items.count) items")
        } else {
            left == 0 ? appString("Freed \(freed)") : appString("Freed \(freed), \(left) items kept")
        }
        return (title, doneText(s, left: left))
    }

    private static func doneText(_ s: CleanSummary, left: Int) -> String {
        if let halfway = s.items.first(where: { $0.id == s.halfway }) {
            return appString("mobclean stopped while removing \(halfway.name.onOneLine): part of it may be gone.")
        }
        if let error = s.error ?? s.result.error { return error }
        if left == 0 { return appString("All \(s.items.count) items you approved were removed.") }
        let changed = changed(s).count
        if changed == left { return appString("\(changed) items changed after you approved them, so mobclean left them alone.") }
        if s.stopped, s.notTried.count == left { return appString("Stopped. \(left) items were not tried.") }
        return appString("\(left) items you approved were kept as they were.")
    }

    /// The approved items that were something else by the time the clean got to them.
    static func changed(_ s: CleanSummary) -> [CleanResult.Skipped] { s.result.skipped.filter { $0.reasonCode == "changed" } }

    /// What the agent gets to know, under a result.
    static func told(_ r: AgentRequest, _ s: CleanSummary) -> String {
        let agent = r.agent.displayName
        return changed(s).isEmpty
            ? appString("\(agent) can see what was removed and what was kept.")
            : appString("\(agent) can see why it was kept. To remove it, it has to ask you again.")
    }

    /// The menu bar and the main window, in a line.
    static func waiting(_ requests: [AgentRequest]) -> String {
        guard requests.count == 1, let r = requests.first else { return appString("\(requests.count) requests of agents") }
        let agent = r.agent.displayName
        return switch r.state {
        case .checking, .waiting: appString("\(agent) is waiting for you")
        case .removing: appString("Removing items for \(agent)")
        default: ending(r)?.title ?? ""
        }
    }
}

/// The agent's mark: the initials of the connection's name.
struct AgentMark: View {
    let agent: AgentConnection

    var body: some View {
        Text(verbatim: initials).font(.caption.bold())
            .frame(width: 30, height: 30)
            .background(.quaternary, in: .rect(cornerRadius: 9))
            .accessibilityHidden(true)
    }

    private var initials: String {
        let words = agent.displayName.split(separator: " ")
        if words.count > 1 { return words.prefix(2).compactMap(\.first).map(String.init).joined().uppercased() }
        return String(agent.displayName.prefix(2)).capitalized
    }
}

/// The scan of a request's items, before the user sees them.
struct AgentChecking: View {
    let request: AgentRequest

    var body: some View {
        Card(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: appString("Checking \(request.ids.count) items…")).fontWeight(.semibold)
                Spacer()
                if let p = request.checkProgress, let done = p.done, let total = p.total, total > 0 {
                    Text(verbatim: appString("\(done) of \(total)")).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Group {
                if let fraction = request.checkProgress?.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
            }
            .accessibilityLabel(Text("Checking items"))
            Text("mobclean scans them again before it shows you what can go.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Repositories whose fetch failed: what is marked below may be older than it looks.
struct FetchNotice: View {
    let request: AgentRequest

    var body: some View {
        if !request.fetchProblems.isEmpty {
            Notice(tint: .orange, symbol: "wifi.exclamationmark") {
                Text(verbatim: appString("mobclean couldn’t update \(request.fetchProblems.count) repositories.")).bold().foregroundStyle(.orange)
                    + Text(verbatim: " " + names)
                    + Text("What depends on them comes from the last update: a branch can have commits this Mac doesn’t know about.")
            }
            .containerID("agent.fetchProblem")
        }
    }

    private var names: String {
        let repos = request.fetchProblems.compactMap { $0.path.map { ($0 as NSString).lastPathComponent.onOneLine } }
        return repos.isEmpty ? "" : repos.prefix(3).joined(separator: ", ") + (repos.count > 3 ? "… " : ". ")
    }
}

extension View {
    /// Lets what a surface shows be approved only after it was on screen for a moment.
    func settles(_ request: AgentRequest, on surface: AgentReview.Surface, _ review: AgentReview) -> some View {
        task(id: request.id) { await review.settle(request.id, on: surface) }
            .onDisappear { review.left(surface) }
    }
}
