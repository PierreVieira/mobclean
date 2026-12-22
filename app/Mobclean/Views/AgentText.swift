import MobcleanKit
import SwiftUI

/// What the app says about an agent's request. Names come from the disk: they only go in
/// as arguments of plain strings, shown as they are (`Text(verbatim:)`), never as markup.
@MainActor
enum AgentText {
    /// "Claude Code wants to remove 5 items".
    static func title(_ r: AgentRequest) -> String {
        let agent = r.agent.displayName
        guard r.purpose != .clean else { return appString("\(agent) wants to remove \(r.askedCount) items") }
        guard let record = r.record else {
            return r.purpose == .restore ? appString("\(agent) wants to restore something") : appString("\(agent) wants to recreate a device")
        }
        if let device = record.device {
            return device.isAndroid ? appString("\(agent) wants to recreate 1 emulator") : appString("\(agent) wants to recreate 1 simulator")
        }
        return record.isBranch ? appString("\(agent) wants to restore 1 branch") : appString("\(agent) wants to restore 1 worktree")
    }

    /// The same without the count, where there is no room for the list.
    static func shortTitle(_ r: AgentRequest) -> String {
        r.purpose == .clean ? appString("\(r.agent.displayName) wants to clean") : title(r)
    }

    /// How an item comes back, before the user approves it.
    static func howItComesBack(_ record: HistoryRecord) -> String {
        if record.device != nil { return appString("It comes back empty, with the same settings: the apps and data it had are gone.") }
        if record.isBranch { return appString("It comes back at the commit it was on. Nothing is pushed, and your current branch stays as it is.") }
        return record.backupRef != nil ? appString("It comes back where it was, with the work saved when it was removed.") : appString("It comes back where it was, on its branch.")
    }

    /// "Worktree, removed 18 Dec at 18:12".
    static func removed(_ record: HistoryRecord) -> String {
        let when = record.time.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLocale.current))
        if let device = record.device { return device.isAndroid ? appString("Emulator, removed \(when)") : appString("Simulator, removed \(when)") }
        return record.isBranch ? appString("Branch, deleted \(when)") : appString("Worktree, removed \(when)")
    }

    /// The end of a restore or a recreate, nil for the states a removal has too.
    private static func backEnding(_ r: AgentRequest) -> (title: String, text: String)? {
        let agent = r.agent.displayName, name = r.record?.name.onOneLine ?? ""
        switch r.state {
        case .broughtBack(let b):
            let text = if r.purpose == .recreate {
                appString("It is empty, with the same settings. mobclean keeps it until you remove it.")
            } else if r.record?.isBranch == true {
                appString("The branch is on this Mac again, not checked out.")
            } else if b.uncommitted == 0 {
                appString("It is where it was, on \(b.branch?.onOneLine ?? "").")
            } else {
                appString("On \(b.branch?.onOneLine ?? ""), with \(b.uncommitted) files you hadn’t committed, just as they were.")
            }
            return (appString("\(b.name.onOneLine) is back"), text)
        case .notBroughtBack(let why):
            return (r.purpose == .recreate ? appString("Couldn’t recreate \(name)") : appString("Couldn’t restore \(name)"),
                    appString("Nothing was changed.") + " " + why.message.onOneLine)
        case .denied: return (appString("You didn’t allow it"), appString("Nothing was brought back, and \(agent) is told so."))
        case .expired:
            return (appString("\(agent)’s request expired"),
                    appString("You didn’t answer in 10 minutes, so nothing was brought back. Ask \(agent) to send it again."))
        case .canceled:
            return (appString("This request was canceled"),
                    appString("\(agent) was disconnected from mobclean before you answered, so nothing was brought back. To do it yourself, use History."))
        case .refused(.notRestorable):
            return (appString("mobclean refused \(agent)’s request"), appString("mobclean can’t bring this item back that way: it has no saved copy, or is of another kind. Nothing was changed."))
        case .refused(.alreadyBack):
            return (appString("mobclean refused \(agent)’s request"), appString("This item was brought back already, so nothing was changed."))
        case .refused:
            return (appString("mobclean refused \(agent)’s request"), appString("The history has no such item, so nothing was brought back."))
        case .checkFailed(let message): return (appString("mobclean couldn’t read the history"), message.onOneLine)
        default: return nil
        }
    }
    static func connection(_ r: AgentRequest) -> String {
        appString("Your \(r.agent.displayName) connection")
    }

    static func expires(_ r: AgentRequest, at now: Date) -> String {
        appString("expires in \(r.minutesLeft(at: now)) min")
    }

    /// What already went without asking, wherever the rest of the request is shown.
    static func wentAlone(_ r: AgentRequest) -> String? {
        guard let s = r.withoutAsking, !r.endedWithoutAsking else { return nil }
        guard s.removedCount == s.items.count else { return aloneText(s, agent: r.agent.displayName) }
        return appString("\(s.removedCount) safe items went without asking, as you chose in Settings.")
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
        if r.purpose != .clean { return backEnding(r) }
        guard let ending = plainEnding(r) else { return nil }
        // "Nothing was removed" is about what the user was asked.
        if case .done = r.state { return ending }
        guard let alone = wentAlone(r) else { return ending }
        return (ending.title, appString("What you were asked about stays.") + " " + alone)
    }

    private static func plainEnding(_ r: AgentRequest) -> (title: String, text: String)? {
        let agent = r.agent.displayName
        switch r.state {
        case .checking, .waiting, .removing, .restoring, .broughtBack, .notBroughtBack: return nil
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
        case .refused(.nothingToRemove), .refused(.notRestorable), .refused(.alreadyBack):
            return (appString("mobclean refused \(agent)’s request"),
                    appString("mobclean keeps every item it asked for: they are in use or still needed. Nothing was removed."))
        case .checkFailed(let message):
            return (appString("mobclean couldn’t check the items"), message.onOneLine + " " + appString("Nothing was removed."))
        case .done(let s): return done(r, s)
        }
    }

    /// `last` is what the user approved, or all there was when nobody was asked.
    private static func done(_ r: AgentRequest, _ last: CleanSummary) -> (title: String, text: String) {
        let s = r.outcome ?? last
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
        if r.endedWithoutAsking { return (title, aloneText(s, agent: r.agent.displayName)) }
        let text = doneText(last, left: last.items.count - last.removedCount)
        return (title, [text, wentAlone(r)].compactMap(\.self).joined(separator: " "))
    }

    /// What became of a request nobody was asked about.
    static func aloneText(_ s: CleanSummary, agent: String) -> String {
        let left = s.items.count - s.removedCount
        var said: [String] = []
        if s.removedCount > 0 { said.append(appString("\(agent) removed \(s.removedCount) items without asking, as you chose in Settings.")) }
        if let halfway = s.items.first(where: { $0.id == s.halfway }) {
            said.append(appString("mobclean stopped while removing \(halfway.name.onOneLine): part of it may be gone."))
        } else if let error = s.error ?? s.result.error {
            said.append(error)
        } else if left > 0 {
            said.append(appString("\(left) items were kept as they were."))
        }
        return said.joined(separator: " ")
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
        case .restoring: appString("Bringing an item back for \(agent)")
        default: ending(r)?.title ?? ""
        }
    }
}

/// What History says of agents. Its records hold the id of a connection.
@MainActor
enum AgentHistoryText {
    /// The connection's name now, or the one mobclean knows, or its id.
    static func name(_ id: String, _ store: AgentStore?) -> String {
        let known = store?.connection(id) ?? SupportedAgent(rawValue: id).map { AgentConnection(id: id, name: $0.name) }
        return (known ?? AgentConnection(id: id, name: id)).displayName
    }

    /// How a removal an agent asked for was allowed.
    static func approval(_ request: HistoryRecord.Request?, count: Int, agent: String) -> String {
        if request?.withoutAsking == true { return appString("\(agent) removed \(count) items without asking, as you chose in Settings") }
        guard let asked = request?.asked, let approved = request?.approved else { return appString("\(agent) asked · you approved") }
        return appString("\(agent) asked · you approved \(approved) of \(asked)")
    }

    /// A request that removed nothing.
    static func refused(_ r: HistoryRecord, agent: String) -> String {
        if r.action != nil {
            let name = (r.items.first?.name ?? r.items.first?.id ?? "").onOneLine
            let asked = r.action == "recreate" ? appString("\(agent) asked to recreate \(name)") : appString("\(agent) asked to restore \(name)")
            return asked + " · " + (r.event == .expired ? appString("the request expired") : appString("you didn’t allow it"))
        }
        // Without a scan, it isn't known what they were.
        let kinds = r.items.compactMap(\.category).count == r.items.count ? self.kinds(r.items) : appString("\(r.items.count) items")
        return r.event == .expired ? appString("\(agent) asked for \(kinds) · the request expired") : appString("\(agent) asked for \(kinds) · you didn’t allow it")
    }

    private static func kinds(_ items: [RequestedItem]) -> String {
        AgentText.kinds(items.map {
            Item(id: $0.id, category: $0.category ?? "", name: $0.name ?? "", path: $0.path ?? "", bytes: 0, verdict: .keep, reason: "")
        })
    }
}

/// The agent's mark: the initials of the connection's name.
struct AgentMark: View {
    let agent: AgentConnection

    var body: some View {
        Group {
            if let logo = Self.logo(id: agent.id) {
                Image(logo).resizable().scaledToFit().frame(width: 18, height: 18)
            } else {
                Text(verbatim: initials).font(.caption.bold())
            }
        }
        .frame(width: 30, height: 30)
        .background(.quaternary, in: .rect(cornerRadius: 9))
        .accessibilityHidden(true)
    }

    /// The maker's logo, by the connection's id: the agents mobclean sets up itself, and Grok,
    /// which the user sets up by hand with an id they write in mobclean ("grok", "grok-build").
    /// Any other set up by hand keeps its initials.
    static func logo(id: String) -> String? {
        switch SupportedAgent(rawValue: id) {
        case .claudeCode, .claudeDesktop: "ClaudeMark"
        case .codex: "OpenAIMark"
        case .antigravity: "AntigravityMark"
        case nil: id == "grok" || id.hasPrefix("grok-") ? "GrokMark" : nil
        }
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
                Text(verbatim: request.purpose == .clean ? appString("Checking \(request.ids.count) items…") : appString("Reading the history…")).fontWeight(.semibold)
                Spacer()
                if let p = request.checkProgress, let done = p.done, let total = p.total, total > 0 {
                    Text(verbatim: appString("\(done) of \(total)")).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Group {
                if let fraction = request.checkProgress?.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
            }
            .accessibilityLabel(Text("Checking items"))
            if request.purpose == .clean {
                Text("mobclean scans them again before it shows you what can go.").font(.caption).foregroundStyle(.secondary)
            }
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
