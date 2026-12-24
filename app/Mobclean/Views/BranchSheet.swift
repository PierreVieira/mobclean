import AppKit
import MobcleanKit
import SwiftUI

/// The clean sheet when what goes are branches: confirm, progress, and what happened.
/// No sizes: branches take none.
struct ConfirmBranches: View {
    @Environment(AppModel.self) private var model
    let items: [Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Delete \(items.count) branches?").font(.headline)
            Text("Only the copies on this Mac. Branches on GitHub are not touched.").foregroundStyle(.secondary)
        }
        .containerID("branches.confirm")
        SheetList(items) { item in
            HStack(spacing: 10) {
                VerdictPill(verdict: item.verdict)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).lineLimit(1)
                    Text(BranchText.short(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
        }
        if let warning {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                warning
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.15), in: .rect(cornerRadius: 16))
            .containerID("branches.warning")
        }
        HStack {
            Spacer()
            Button("Cancel") { model.closeCleanSheet() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glass)
            Button("Delete \(items.count) branches") { model.confirmClean() }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canClean)
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("branches.confirmDelete")
        }
        .controlSize(.large)
    }

    /// Commits that exist nowhere else, in one or in several of the branches.
    private var warning: Text? {
        let local = items.filter { $0.onlyLocalCommits > 0 }
        guard let first = local.first else { return nil }
        if local.count == 1 {
            return Text("\(first.name) has \(first.onlyLocalCommits) commits that exist only on this Mac.").bold().foregroundStyle(.orange)
                + Text(verbatim: " ") + Text("mobclean saves them first, and you can restore the branch from History.")
        }
        return Text("\(local.count) branches have commits that exist only on this Mac.").bold().foregroundStyle(.orange)
            + Text(verbatim: " ") + Text("mobclean saves them first, and you can restore each branch from History.")
    }
}

struct DeletingBranches: View {
    @Environment(AppModel.self) private var model
    let progress: CleanProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Deleting \(progress.items.count) branches…").font(.headline)
            Text("Each one is checked again first, so a branch that changed is kept.").foregroundStyle(.secondary)
        }
        .containerID("branches.progress")
        CleanActivity(progress: progress)
        SheetList(progress.items) { item in
            HStack(spacing: 10) {
                OutcomeIcon(outcome: progress.outcomes[item.id], isCurrent: item.id == progress.currentID)
                Text(item.name).lineLimit(1)
                Spacer()
            }
        }
        HStack {
            Spacer()
            Button("Stop After This Branch") { model.stopCleanAfterCurrentItem() }
                .buttonStyle(.glass)
                .disabled(progress.stopRequested)
        }
        .controlSize(.large)
    }
}

/// How it went: the branches deleted, and the ones kept because they changed or failed.
struct BranchesDeleted: View {
    @Environment(AppModel.self) private var model
    let summary: CleanSummary

    var body: some View {
        let deleted = summary.items.filter { if case .removed = summary.outcomes[$0.id] { true } else { false } }
        let complete = deleted.count == summary.items.count
        VStack(spacing: 8) {
            Image(systemName: complete ? "checkmark" : "exclamationmark.triangle").font(.title.bold())
                .foregroundStyle(complete ? .green : .orange)
                .frame(width: 56, height: 56).background((complete ? Color.green : .orange).opacity(0.15), in: .circle)
            Group {
                if complete { Text("\(deleted.count) branches deleted") } else { Text("\(deleted.count) of \(summary.items.count) branches deleted") }
            }
            .font(.title2.bold())
            subtitle(complete: complete).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .containerID(complete ? "branches.done" : "branches.partial")
        let kept = summary.skippedBranches
        VStack(alignment: .leading, spacing: 14) {
            if let error = summary.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if !kept.isEmpty {
                SheetList(kept.map(Kept.init), maxHeight: nil) { k in
                    HStack(spacing: 10) {
                        Image(systemName: "lock").accessibilityLabel(Text("Kept"))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(k.item.name).lineLimit(1)
                            Text(Self.reason(k.skip)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let worktree = k.skip.worktree {
                            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree)]) }.buttonStyle(.glass)
                        } else if k.skip.reasonCode == "new_commit" {
                            Button("Scan Again") { model.closeCleanSheet(); model.startScan() }.buttonStyle(.glass)
                        }
                    }
                }
                .containerID("branches.kept")
            }
            if !summary.failedItems.isEmpty {
                SheetList(summary.failedItems.map { Failed(item: $0.item, error: $0.error) }, maxHeight: nil) { f in
                    HStack(spacing: 10) {
                        Image(systemName: "xmark.circle").foregroundStyle(.red).accessibilityLabel(Text("Failed"))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.item.name).lineLimit(1)
                            Text(f.error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                    }
                }
            }
            if !deleted.isEmpty {
                SheetList(deleted, maxHeight: nil) { item in
                    HStack {
                        Text(item.name).lineLimit(1)
                        Spacer()
                        Text(shortCommit(item.facts.head ?? "")).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .sheetScroll(maxHeight: 360)
        Group {
            if summary.stopped {
                Text("Stopped. \(summary.notTried.count) branches were not tried; they’re still selected.")
            } else if complete, let left = model.branchSummary, left.all > 0 {
                Text(verbatim: appString("\(left.all) branches are left:") + " " + (left.finished > 0
                    ? appString("\(left.finished) finished, \(left.review) for your review and \(left.kept) kept.")
                    : appString("\(left.review) for your review and \(left.kept) kept.")))
            } else if !complete, !deleted.isEmpty {
                Text("The \(deleted.count) deleted branches are in History.")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        HStack {
            if !deleted.isEmpty {
                Button("Open History") { model.closeCleanSheet(); model.section = .history }.buttonStyle(.link)
                    .accessibilityIdentifier("branches.openHistory")
            }
            Spacer()
            Button("Done") { model.closeCleanSheet() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent).controlSize(.large)
                .accessibilityIdentifier("sheet.doneButton")
        }
    }

    private func subtitle(complete: Bool) -> Text {
        if complete { return Text("Each one is saved in History, at the commit it was on.") }
        // "Changed" is only said of branches the CLI found changed.
        let changed = summary.skippedBranches.filter { ["new_commit", "checked_out"].contains($0.skip.reasonCode) }.count
        if changed > 0, changed == summary.items.count - summary.removedCount {
            return Text("\(changed) changed after the scan, so mobclean kept them.")
        }
        return Text("The others were kept as they were.")
    }

    static func reason(_ skip: CleanResult.Skipped) -> String {
        switch skip.reasonCode {
        case "new_commit":
            guard let at = skip.committedAt else { return appString("It has a new commit.") }
            return appString("It has a new commit, made \(at.formatted(.relative(presentation: .named).locale(AppLocale.current))).")
        case "checked_out":
            return skip.worktree.map { appString("It is checked out now, in the worktree \(($0 as NSString).lastPathComponent).") }
                ?? appString("It is checked out now.")
        case "not_found": return appString("It is already gone.")
        case "kept": return appString("It is in use or always kept now.")
        default: return skip.reason
        }
    }

    private struct Kept: Identifiable {
        var id: String { item.id }
        let item: Item
        let skip: CleanResult.Skipped
        init(_ pair: (item: Item, skip: CleanResult.Skipped)) { (item, skip) = pair }
    }

    private struct Failed: Identifiable {
        var id: String { item.id }
        let item: Item
        let error: String
    }
}

/// Rows on a card, scrolling past `maxHeight`; with none, they are part of a longer scroll.
struct SheetList<Element: Identifiable, Row: View>: View {
    let elements: [Element]
    let maxHeight: CGFloat?
    @ViewBuilder let row: (Element) -> Row

    init(_ elements: [Element], maxHeight: CGFloat? = 330, @ViewBuilder row: @escaping (Element) -> Row) {
        self.elements = elements
        self.maxHeight = maxHeight
        self.row = row
    }

    var body: some View {
        Group {
            if let maxHeight { rows.sheetScroll(maxHeight: maxHeight) } else { rows }
        }
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(elements) { e in
                row(e).padding(.horizontal, 14).padding(.vertical, 10)
                if e.id != elements.last?.id { Divider() }
            }
        }
    }
}

extension View {
    /// Scrolls what is taller than `maxHeight`. A sheet can't be moved, so one taller than
    /// the screen has its buttons out of reach: what can grow without limit goes in here,
    /// and what a sheet shows adds up to less than the 800 points of the smallest screens.
    func sheetScroll(maxHeight: CGFloat) -> some View {
        ScrollView { self }
            .scrollIndicatorsFlash(onAppear: true)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
    }
}
