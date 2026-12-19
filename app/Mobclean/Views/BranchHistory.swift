import AppKit
import MobcleanKit
import SwiftUI

/// A deleted branch in History: what it was, and the way to bring it back.
struct BranchRecordRow: View {
    @Environment(AppModel.self) private var model
    let group: HistoryGroup
    let record: HistoryRecord

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(record.name).lineLimit(1)
                (Text(verbatim: [reason, record.item.repositoryName].filter { !$0.isEmpty }.joined(separator: " · ") + " · ")
                    + Text(shortCommit(record.head ?? "")).font(.system(.caption, design: .monospaced)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if group.wasBroughtBack(record) {
                Label("Restored", systemImage: "checkmark").fontWeight(.semibold).foregroundStyle(.green)
                    .accessibilityIdentifier("history.restored.\(record.name)")
            }
            if record.restorable == true, !(group.wasBroughtBack(record) && model.isListedNow(record)) {
                Button("Restore…") { model.askToRestore(record) }.buttonStyle(.glass)
                    .accessibilityIdentifier("history.restore.\(record.name)")
            } else if record.restorable != true, !group.wasBroughtBack(record) {
                Text("Can’t be restored").font(.caption).foregroundStyle(.secondary)
                    .help(Text("Its saved copy was deleted, or its repository can’t be read."))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var reason: String { record.reasonCode == nil ? "" : BranchText.short(record.item) }
}

/// "spike/web-wasm is back", with the command to switch to it.
struct RestoredBranchBanner: View {
    @Environment(AppModel.self) private var model
    let result: RestoreResult

    var body: some View {
        let command = BranchCommand.switchTo(result.branch)
        HStack(spacing: 14) {
            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(result.branch) is back.").bold() + Text(verbatim: " ") + Text("Switch to it with ")
                    + Text(command).font(.system(.body, design: .monospaced))
                if let w = result.warning { Text(w).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            Button("Copy Command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .buttonStyle(.glass)
        }
        .padding(14)
        .background(.green.opacity(0.15), in: .rect(cornerRadius: 16))
        .containerID("history.branchRestored")
    }
}

struct ConfirmRestoreBranch: View {
    @Environment(AppModel.self) private var model
    let record: HistoryRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Restore \(record.name)?").font(.headline)
            Text("The branch comes back on this Mac, at the commit it was on. Nothing is pushed, and your current branch stays as it is.")
                .foregroundStyle(.secondary)
        }
        .containerID("restoreBranch.confirm")
        FactCard {
            FactGrid(rows: facts)
        }
        HStack {
            Spacer()
            Button("Cancel") { model.dismissHistoryAction() }.keyboardShortcut(.cancelAction)
            Button("Restore") { Task { await model.restore(record) } }
                .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                .accessibilityIdentifier("restore.go")
        }
        .controlSize(.large)
    }

    private var facts: [(LocalizedStringKey, String)] {
        var rows: [(LocalizedStringKey, String)] = [("Repository", record.item.repositoryName), ("Commit", shortCommit(record.head ?? "—"))]
        if let n = record.item.facts.commitsAhead {
            rows.append(("Commits", n == 0 ? appString("None of its own") : appString("\(n) beyond the default branch")))
        }
        rows.append(("Deleted", record.time.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLocale.current))))
        return rows
    }
}

/// The restore was refused: another name when that is the way out, or why it can't be.
struct RestoreBranchFailed: View {
    @Environment(AppModel.self) private var model
    let record: HistoryRecord
    let failure: RestoreFailure
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if existing != nil { Text("That name is in use") } else { Text("Couldn’t restore \(record.name)") }
            }
            .font(.headline)
            Group {
                if let existing {
                    Text("There is another \(existing.branch). mobclean won’t replace it, so give the restored one a new name.")
                } else if failure.kind == .savedCopyGone {
                    Text("Its saved copy was deleted, so mobclean can’t bring it back.")
                } else {
                    Text(failure.message).textSelection(.enabled)
                }
            }
            .foregroundStyle(.secondary)
        }
        .containerID(existing != nil ? "restoreBranch.nameTaken" : "restoreBranch.failed")
        if asksName {
            VStack(alignment: .leading, spacing: 6) {
                Text("Branch name").fontWeight(.semibold)
                TextField("", text: $name).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(Text("Branch name"))
                    .accessibilityIdentifier("restoreBranch.name")
            }
        }
        if let existing {
            FactCard {
                FactGrid(rows: [("Commit to restore", shortCommit(record.head ?? "—")), ("Existing branch is at", shortCommit(existing.head))])
            }
        }
        HStack {
            Spacer()
            Button("Cancel") { model.dismissHistoryAction() }.keyboardShortcut(.cancelAction)
            if asksName {
                Button("Restore") { Task { await model.restore(record, branch: trimmed) } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                    .disabled(trimmed.isEmpty || trimmed == existing?.branch)
                    .accessibilityIdentifier("restoreBranch.go")
            } else if failure.kind != .savedCopyGone {
                Button("Try Again") { Task { await model.restore(record) } }.buttonStyle(.glassProminent)
            }
        }
        .controlSize(.large)
        .onAppear { name = (existing?.branch ?? record.name) + "-restored" }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var existing: ExistingBranch? { if case .branchExists(let e) = failure.kind { e } else { nil } }
    /// A name is in use, or git refused the one typed.
    private var asksName: Bool { existing != nil || failure.kind == .needsNewBranch }
}

struct ConfirmDeleteCopies: View {
    @Environment(AppModel.self) private var model
    let records: [HistoryRecord]

    var body: some View {
        // One restored since counts too: its branch may be gone again.
        let onlyHere = records.filter { $0.item.onlyLocalCommits > 0 }
        VStack(alignment: .leading, spacing: 4) {
            Text("Delete the saved copies of \(records.count) branches?").font(.headline)
            Text("They can’t be restored afterwards. Branches that exist now, on this Mac or on GitHub, are not touched.").foregroundStyle(.secondary)
        }
        .containerID("copies.confirm")
        SheetList(records) { r in
            HStack {
                Text(r.name).lineLimit(1)
                Spacer()
                Text(shortCommit(r.head ?? "")).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
        if !onlyHere.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text("\(onlyHere.count) of them have commits that were only on this Mac.").bold().foregroundStyle(.orange)
                    + Text(verbatim: " ") + Text("Unless a branch has them now, they are lost for good.")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.15), in: .rect(cornerRadius: 16))
        }
        HStack {
            Spacer()
            // No default button: what this deletes doesn't come back.
            Button("Cancel") { model.dismissHistoryAction() }.keyboardShortcut(.cancelAction)
            Button("Delete Saved Copies", role: .destructive) { Task { await model.deleteCopies(of: records) } }
                .accessibilityIdentifier("copies.delete")
        }
        .controlSize(.large)
    }
}

struct DeleteCopiesFailed: View {
    @Environment(AppModel.self) private var model
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Some saved copies couldn’t be deleted").font(.headline)
            Text(message).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .containerID("copies.failed")
        HStack {
            Spacer()
            Button("Done") { model.dismissHistoryAction() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                .accessibilityIdentifier("history.done")
        }
        .controlSize(.large)
    }
}

private struct FactCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
    }
}
