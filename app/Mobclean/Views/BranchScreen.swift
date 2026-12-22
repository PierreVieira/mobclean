import AppKit
import MobcleanKit
import SwiftUI

/// Finished branches: the list with each one's last commit, and the picked one's details.
/// They take no space, so nothing here shows a size.
struct BranchScreen: View {
    @Environment(AppModel.self) private var model
    /// Missing where only this screen is drawn (renders).
    @Environment(OnboardingModel.self) private var onboarding: OnboardingModel?
    @State private var gitHub: GitHubStatus?
    @State private var filter: Verdict?
    @State private var showsKept = false

    var body: some View {
        Group {
            if !model.findsBranches {
                ContentUnavailableView {
                    Label("Finished branches are off", systemImage: SidebarSection.branches.symbol)
                } description: {
                    Text("mobclean looks for them once you turn on Find finished branches in Settings › Projects.")
                } actions: {
                    OpenSettingsButton(pane: .projects) { Text("Open Settings") }
                }
            } else if !model.branchesWereScanned {
                ContentUnavailableView {
                    Label("Not scanned yet", systemImage: "magnifyingglass")
                } description: {
                    Text("The last scan didn’t look for finished branches.")
                } actions: {
                    Button("Scan now") { model.startScan() }.buttonStyle(.glassProminent).disabled(model.isCleaning)
                }
            } else if let summary = model.branchSummary, summary.toTidy == 0, !showsKept || summary.kept == 0 {
                empty(summary)
            } else {
                list
            }
        }
        .navigationTitle(Text(SidebarSection.branches.titleResource))
        .task(id: model.report?.finishedAt) { gitHub = await model.scanner.gitHubStatus() }
    }

    private func empty(_ summary: BranchSummary) -> some View {
        ContentUnavailableView {
            Label("No finished branches", systemImage: SidebarSection.branches.symbol)
        } description: {
            if summary.kept > 0 {
                Text("The \(summary.kept) branches on this Mac are in use, recent or always kept. When a pull request merges, its branch shows up here after the next scan.")
            } else {
                Text("When a pull request merges, its branch shows up here after the next scan.")
            }
        } actions: {
            if summary.kept > 0 {
                Button("Show the \(summary.kept) kept branches") { showsKept = true }.buttonStyle(.glass)
                    .accessibilityIdentifier("branches.showKept")
            }
        }
        .containerID("branches.empty")
    }

    private var list: some View {
        let items = model.items(in: .branches, filter: filter)
        return VStack(spacing: 0) {
            header
            Divider()
            if let gap = model.pullRequestGap(gitHub: gitHub, hasToken: onboarding?.signIn == .signedIn) { noPullRequests(gap) }
            HStack(spacing: 0) {
                Group {
                    if items.isEmpty {
                        ContentUnavailableView {
                            Text(filter.map { "No \($0.filterName) items here." } ?? "Nothing here.")
                        }
                    } else {
                        VStack(spacing: 0) {
                            HStack {
                                Text("Branch")
                                Spacer()
                                Text("Last commit")
                            }
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 20).padding(.top, 10)
                            List(items) { BranchRow(item: $0) }.listStyle(.inset)
                        }
                    }
                }
                .frame(minWidth: 380, maxWidth: .infinity)
                Divider()
                if let focused = model.focusedItem(in: .branches, filter: filter) {
                    BranchDetailPane(item: focused).frame(width: 340)
                }
            }
        }
    }

    private var header: some View {
        let picked = model.checkedItems(in: .branches)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                SidebarSection.branches.title.font(.title3.bold())
                if let s = model.branchSummary {
                    Text(verbatim: appString("\(s.all) local branches in \(s.repositories) repositories") + " · "
                         + appString("\(s.finished) finished, \(s.review) for review"))
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("branches.summary")
                }
            }
            Spacer()
            VerdictFilter(filter: $filter)
            Button { model.startScan() } label: { Label("Scan", systemImage: "arrow.clockwise") }
                .buttonStyle(.glass)
                .disabled(model.isScanning || model.isCleaning)
            Button { model.requestCleanConfirmation(of: picked) } label: {
                Text(picked.isEmpty ? "Nothing selected" : "Delete \(picked.count) branches…")
            }
            .buttonStyle(.glassProminent)
            .disabled(picked.isEmpty || !model.canClean)
            .accessibilityIdentifier("branches.delete")
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private func noPullRequests(_ gap: PullRequestGap) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.title3).foregroundStyle(.orange)
            (gap == .notConnected ? Text("mobclean can’t see your pull requests.") : Text("mobclean couldn’t read the pull requests of some repositories.")).bold()
                + Text(verbatim: " ") + Text("A squash-merged branch looks the same as unmerged work, so those are left for you to review.")
            Spacer()
            if gap == .notConnected {
                OpenSettingsButton(pane: .gitHub) { GitHubLabel(title: "Connect GitHub…") }.buttonStyle(.glassProminent)
                    .accessibilityIdentifier("branches.connectGitHub")
            }
        }
        .padding(14)
        .background(.orange.opacity(0.15), in: .rect(cornerRadius: 16))
        .padding(.horizontal, 20).padding(.top, 14)
        .containerID("branches.noGitHub")
    }
}

/// Opens Settings on one of its panes.
struct OpenSettingsButton<Label: View>: View {
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsPane.key) private var shown = SettingsPane.general
    let pane: SettingsPane
    @ViewBuilder let label: Label

    var body: some View {
        Button { shown = pane; openSettings() } label: { label }
    }
}

private struct BranchRow: View {
    @Environment(AppModel.self) private var model
    let item: Item

    var body: some View {
        HStack(spacing: 12) {
            ItemCheckbox(item: item)
            Button { model.focused[.branches] = item.id } label: {
                HStack(spacing: 12) {
                    VerdictPill(verdict: item.verdict)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).fontWeight(.semibold).lineLimit(1)
                        Text(verbatim: BranchText.short(item, keeps: model.alwaysKeepPattern(for: item)) + " · " + item.repositoryName)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let date = item.facts.headDate { Text(BranchAge.string(date)).fontWeight(.semibold) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("row.\(item.id)")
        }
        .padding(.vertical, 6)
        .opacity(item.verdict == .keep ? 0.72 : 1)
        .listRowBackground(model.focused[.branches] == item.id ? Color.accentColor.opacity(0.13) : Color.clear)
    }
}

/// The picked branch: why its verdict, what to know before deleting it, and its facts.
private struct BranchDetailPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let item: Item

    var body: some View {
        let keeps = model.alwaysKeepPattern(for: item)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    kicker(keeps).font(.caption.weight(.bold)).foregroundStyle(item.verdict.tint)
                    Text(item.name).font(.title3.bold()).textSelection(.enabled)
                    Text(item.facts.repo ?? item.path).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Text(BranchText.why(item, keeps: keeps)).factCard()
                    .accessibilityIdentifier("detail.why")
                if let warning = BranchText.warning(item) {
                    (Text("Before you delete it: ").bold().foregroundStyle(.orange) + Text(warning))
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.15), in: .rect(cornerRadius: 14))
                        .accessibilityIdentifier("detail.warning")
                }
                FactGrid(rows: facts)
                HStack {
                    if let url = item.facts.pr?.url { Button("Open PR") { openURL(url) } }
                    if item.onlyLocalCommits > 0 {
                        Button("Copy git log Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(BranchCommand.onlyLocalCommits(repo: item.facts.repo ?? item.path, branch: item.name, count: item.onlyLocalCommits), forType: .string)
                        }
                        .help(Text("Lists, in Terminal, the commits that exist only on this Mac."))
                    }
                    if item.verdict != .keep, model.preferences != nil {
                        Button("Always Keep") { model.alwaysKeep(item) }
                            .disabled(model.isCleaning)
                            .help(Text("Branches with this name are never suggested again. Settings › Projects lists them."))
                            .accessibilityIdentifier("detail.alwaysKeep")
                    }
                }
                .buttonStyle(.glass)
            }
            .padding(20)
        }
    }

    private func kicker(_ keeps: String?) -> Text {
        let age = item.facts.headDate.map { $0.formatted(.relative(presentation: .numeric).locale(AppLocale.current)) } ?? "—"
        return switch item.verdict {
        case .keep: Text("KEEP · \(BranchText.short(item, keeps: keeps))")
        case .remove: Text("REMOVE · last commit \(age)")
        case .review: Text("REVIEW · last commit \(age)")
        }
    }

    private var facts: [(LocalizedStringKey, String)] {
        let f = item.facts
        var rows: [(LocalizedStringKey, String)] = [("Pull request", f.pr.map(prText) ?? (item.reasonCode == "merge_unknown" ? appString("Not known") : appString("None")))]
        if let head = f.head {
            let day = f.headDate.map { " · " + $0.formatted(.dateTime.month(.abbreviated).day().locale(AppLocale.current)) } ?? ""
            rows.append(("Last commit", shortCommit(head) + day))
        }
        if let n = f.commitsAhead {
            let text = n == 0 ? appString("None of its own") : item.reasonCode == "pr_merged" ? appString("\(n), all merged") : appString("\(n) beyond the default branch")
            rows.append(("Commits", text))
        }
        if let on = f.onRemote {
            rows.append(("On GitHub", on ? appString("Still there, and stays") : f.pr != nil ? appString("Already deleted") : appString("Not there")))
        }
        rows.append(("Worktree", f.worktree.map { ($0 as NSString).lastPathComponent } ?? appString("None")))
        if item.verdict != .keep { rows.append(("To undo", appString("Restore it from History"))) }
        return rows
    }
}

/// What the app says about a branch, by its stable reason code; the CLI's English text
/// when the code is new to this app.
enum BranchText {
    /// The one-line reason. `keeps` is the always-keep entry the branch matches.
    static func short(_ item: Item, keeps: String? = nil) -> String {
        let f = item.facts
        let pr = f.pr.map { "#\($0.number)" } ?? ""
        switch item.reasonCode {
        case "no_commits_idle": return appString("No commits beyond the default branch")
        case "no_pr_idle" where item.onlyLocalCommits > 0: return appString("No PR, \(item.onlyLocalCommits) commits only on this Mac")
        case "no_pr_idle": return appString("No PR, untouched for a long time")
        case "no_pr_recent": return appString("No PR yet")
        case "merge_unknown" where item.onlyLocalCommits > 0: return appString("\(item.onlyLocalCommits) commits only on this Mac")
        case "merge_unknown": return appString("\(f.commitsAhead ?? 0) commits not found in the default branch")
        case "merge_unverified" where f.pr != nil: return appString("PR \(pr) merged, but its last commit isn’t on this Mac")
        case "git_unreadable": return appString("git couldn’t read its commits")
        case "default_branch": return appString("The default branch")
        case "always_keep":
            guard let keeps, keeps != item.name else { return appString("Always kept") }
            return appString("Matches \(keeps), always kept")
        case "checked_out":
            return f.worktree.map { appString("Checked out in \(($0 as NSString).lastPathComponent)") } ?? appString("Checked out")
        case "branch_active": return appString("Worked on lately")
        default: return ReasonText.short(item)
        }
    }

    static func why(_ item: Item, keeps: String? = nil) -> String {
        switch item.reasonCode {
        case "pr_merged":
            return appString("Its pull request merged, and nothing was committed after it. Only the branch on this Mac is deleted.")
        case "no_commits_idle":
            return appString("It has no commits beyond the default branch, and nobody worked on it lately. Only the branch on this Mac is deleted.")
        case "commits_after_merge":
            return appString("Its pull request merged, but commits were made after it.")
        case "pr_closed":
            return appString("Its pull request was closed without merging.")
        case "no_pr_idle":
            return appString("Nobody has touched it for a long time, and it has no pull request.")
        case "merge_unknown":
            return appString("mobclean can’t see its pull request, so it can’t tell whether its commits were squash-merged.")
        case "merge_unverified":
            return appString("Its pull request merged, but the pull request’s last commit isn’t in this repository, so commits made after it can’t be ruled out.")
        case "git_unreadable":
            return appString("git couldn’t read its commits or whether it is checked out, so mobclean can’t tell what it holds.")
        case "pr_open":
            return appString("Its pull request is still open.")
        case "restored":
            return appString("You restored it, so mobclean keeps it until it gets new commits.")
        default:
            // A KEEP branch, or a code this app doesn't know.
            let reason = short(item, keeps: keeps)
            // Only these two hold whatever happens to the branch.
            let forGood = ["default_branch", "always_keep"].contains(item.reasonCode)
            return item.verdict == .keep ? reason + ". " + (forGood ? appString("mobclean never deletes it.") : appString("mobclean keeps it for now."))
                : reason + ". " + appString("It may hold something you want, so it is only removed if you tick it.")
        }
    }

    /// What deleting the branch may lose track of, when the app knows.
    static func warning(_ item: Item) -> String? {
        guard item.verdict != .keep else { return nil }
        if item.onlyLocalCommits > 0 {
            return appString("\(item.onlyLocalCommits) of its commits exist only on this Mac. mobclean saves them first, so you can restore the branch from History.")
        }
        let f = item.facts
        switch item.reasonCode {
        case "commits_after_merge": return appString("\(f.commitsAfterMerge ?? 0) commits made after the merge are not in the default branch.")
        case "pr_closed", "no_pr_idle": return appString("\(f.commitsAhead ?? 0) of its commits are not in the default branch.")
        default: return nil
        }
    }
}
