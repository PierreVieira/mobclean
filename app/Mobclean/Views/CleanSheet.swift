import AppKit
import MobcleanKit
import SwiftUI

/// The clean sheet: confirm, then the progress, then what happened.
struct CleanSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let confirmation = model.confirmation, confirmation.isBranches {
                ConfirmBranches(items: confirmation.items)
            } else if let confirmation = model.confirmation {
                Confirm(confirmation: confirmation)
            } else {
                switch model.cleanState {
                case .cleaning(let p): if p.isBranches { DeletingBranches(progress: p) } else { Progress(progress: p) }
                case .finished(let s):
                    if s.isBranches { BranchesDeleted(summary: s) } else if s.needsAttention || !s.skippedItems.isEmpty || s.stopped { Errors(summary: s) } else { Done(summary: s) }
                case .idle:
                    EmptyView()
                }
            }
        }
        .padding(22)
        .frame(width: 520)
    }
}

private struct Confirm: View {
    @Environment(AppModel.self) private var model
    let confirmation: CleanConfirmation

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Remove \(confirmation.items.count) items?").font(.headline)
            Group {
                if let before = confirmation.freeBefore, let after = confirmation.freeAfter {
                    Text("Frees \(ByteFormat.string(confirmation.bytes)). Free space goes from \(ByteFormat.whole(before)) to about \(ByteFormat.whole(after)).")
                } else {
                    Text("Frees \(ByteFormat.string(confirmation.bytes)).")
                }
            }
            .foregroundStyle(.secondary)
        }
        .containerID("sheet.confirm")
        ScrollView {
            VStack(spacing: 0) {
                ForEach(confirmation.items) { item in
                    HStack(spacing: 10) {
                        VerdictPill(verdict: item.verdict)
                        Text(item.name).lineLimit(1)
                        Spacer()
                        Bytes(item.bytes)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    if item.id != confirmation.items.last?.id { Divider() }
                }
            }
        }
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        if !confirmation.warnings.isEmpty {
            // The ones out of sight are still told before anything goes.
            if confirmation.warnings.count > 1 {
                Text("\(confirmation.warnings.count) worktrees have unsaved work.").bold().foregroundStyle(.orange)
            }
            SheetCards(maxHeight: 180) {
                ForEach(confirmation.warnings, id: \.item.id) { w in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        warningText(w)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.15), in: .rect(cornerRadius: 16))
                }
            }
        }
        Group {
            if confirmation.branchesDeleted > 0 {
                Text("Sizes count APFS clones once. The branches of \(confirmation.branchesDeleted) worktrees are deleted with them.")
            } else {
                Text("Sizes count APFS clones once.")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        HStack {
            Spacer()
            Button("Cancel") { model.closeCleanSheet() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glass)
            Button("Remove \(confirmation.items.count) items") { model.confirmClean() }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canClean)
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("sheet.remove")
        }
        .controlSize(.large)
    }

    private func warningText(_ w: (item: Item, unpushed: Int, uncommitted: Int)) -> Text {
        let head: Text = w.unpushed > 0
            ? Text("\(w.item.name) has \(w.unpushed) unpushed commits.").bold().foregroundStyle(.orange)
            : Text("\(w.item.name) has uncommitted changes.").bold().foregroundStyle(.orange)
        return head + Text(" ") + Text("Its branch is kept, and uncommitted work is saved under refs/mobclean first. You can bring it back from History.")
    }
}

private struct Progress: View {
    @Environment(AppModel.self) private var model
    let progress: CleanProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Removing \(progress.items.count) items…").font(.headline)
            Text("\(progress.doneCount) of \(progress.items.count) done · \(ByteFormat.string(progress.freed)) of \(ByteFormat.string(progress.bytesToFree))")
                .foregroundStyle(.secondary).monospacedDigit()
        }
        .containerID("sheet.progress")
        CleanActivity(progress: progress)
        ItemOutcomeList(items: progress.items, outcomes: progress.outcomes, currentID: progress.currentID)
        if let before = progress.freeBefore, let after = progress.freeAfter {
            HStack {
                VStack(alignment: .leading) {
                    Text("Free space").font(.caption).foregroundStyle(.secondary)
                    Text("\(ByteFormat.whole(before)) → about \(ByteFormat.whole(after))").font(.title3.bold()).monospacedDigit()
                }
                Spacer()
                Text("macOS frees some space\na few seconds after").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    // Without it, a sheet short of height cuts the second line.
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        }
        Text("An item being removed is always finished, so nothing is left half deleted. You can close this; cleaning goes on in the menu bar.")
            .font(.caption).foregroundStyle(.secondary)
        HStack {
            Button("Close") { model.closeCleanSheet() }.buttonStyle(.glass)
            Spacer()
            Button("Stop After This Item") { model.stopCleanAfterCurrentItem() }
                .buttonStyle(.glass)
                .disabled(progress.stopRequested)
                .accessibilityIdentifier("sheet.stop")
        }
        .controlSize(.large)
    }
}

/// The bar of a running clean and what is being run. The bar moves on its own while
/// mobclean reads everything again, fills as it measures, and starts over to remove.
struct CleanActivity: View {
    let progress: CleanProgress
    /// Off where the screen itself says what is being removed.
    var namesRemovals = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let fraction = progress.activityFraction { ProgressView(value: fraction) } else { ProgressView() }
            }
            .progressViewStyle(.linear)
            .accessibilityLabel(Text("Cleaning progress"))
            if namesRemovals || !progress.isRemoving {
                Text(verbatim: progress.activity.onOneLine)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("sheet.activity")
            }
        }
    }
}

private struct ItemOutcomeList: View {
    let items: [Item]
    let outcomes: [String: ItemOutcome]
    let currentID: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: 10) {
                        OutcomeIcon(outcome: outcomes[item.id], isCurrent: item.id == currentID)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).lineLimit(1)
                            if item.id == currentID, item.unsavedWork?.uncommitted ?? 0 > 0 {
                                Text("Saving uncommitted work under refs/mobclean…").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Bytes(item.bytes).foregroundStyle(.secondary)
                    }
                    .fontWeight(item.id == currentID ? .semibold : .regular)
                    .foregroundStyle(outcomes[item.id] == nil && item.id != currentID ? .secondary : .primary)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    if item.id != items.last?.id { Divider() }
                }
            }
        }
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
    }
}

/// What happened to an item of a clean, or that it is its turn.
struct OutcomeIcon: View {
    let outcome: ItemOutcome?
    let isCurrent: Bool

    var body: some View {
        switch outcome {
        case .removed: Image(systemName: "checkmark.circle").foregroundStyle(.green).accessibilityLabel("Removed")
        case .failed: Image(systemName: "xmark.circle").foregroundStyle(.red).accessibilityLabel("Failed")
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.orange).accessibilityLabel("Kept")
        case nil:
            if isCurrent {
                ProgressView().controlSize(.small).accessibilityLabel("In progress")
            } else {
                Image(systemName: "circle.dashed").accessibilityLabel("Waiting")
            }
        }
    }
}

private struct Done: View {
    @Environment(AppModel.self) private var model
    let summary: CleanSummary

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark").font(.title.bold()).foregroundStyle(.green)
                .frame(width: 56, height: 56).background(.green.opacity(0.15), in: .circle)
            Text("Freed \(ByteFormat.string(summary.result.freedBytes))").font(.title2.bold())
            Text("All \(summary.items.count) items removed.").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .containerID("sheet.done")
        if summary.result.freeBefore > 0, summary.result.freeAfter > 0 {
            HStack {
                Text("Free space").foregroundStyle(.secondary)
                Spacer()
                Text("\(ByteFormat.whole(summary.result.freeBefore)) → ") + Text(ByteFormat.whole(summary.result.freeAfter)).bold()
            }
            .font(.caption).monospacedDigit()
            .padding(14)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        }
        RemovedList(summary: summary)
        HStack {
            Spacer()
            Button("Done") { model.closeCleanSheet() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent).controlSize(.large)
                .accessibilityIdentifier("sheet.doneButton")
        }
    }
}

private struct RemovedList: View {
    let summary: CleanSummary

    var body: some View {
        let removed = summary.result.removed
        if !removed.isEmpty {
            SheetList(removed, maxHeight: 220) { r in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name)
                        if let ref = r.backupRef {
                            (Text("Uncommitted work saved to ") + Text(ref).font(.system(.caption, design: .monospaced)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Bytes(r.bytes).foregroundStyle(.secondary)
                }
            }
            .containerID("sheet.removed")
        }
    }
}

private struct Errors: View {
    @Environment(AppModel.self) private var model
    let summary: CleanSummary

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.orange)
                .frame(width: 44, height: 44).background(.orange.opacity(0.15), in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                Text("Removed \(summary.removedCount) of \(summary.items.count) items · freed \(ByteFormat.string(summary.result.freedBytes))")
                    .font(.headline)
                Group {
                    if let halfway = summary.items.first(where: { $0.id == summary.halfway }) {
                        Text("mobclean stopped while removing \(halfway.name): part of it may be gone. The lists were read again.")
                    } else {
                        Text("\(summary.items.count - summary.removedCount) were kept as they were. Nothing is half deleted.")
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
        .containerID("sheet.errors")
        if let error = summary.error {
            Text(error).foregroundStyle(.red)
        }
        if !summary.failedItems.isEmpty || !summary.skippedItems.isEmpty {
            SheetCards(maxHeight: 260) {
                ForEach(summary.failedItems, id: \.item.id) { f in
                    OutcomeCard(item: f.item, symbol: "xmark.circle", tint: .red, text: f.error) {
                        Button("Try Again") { model.retryClean(f.item) }.disabled(!model.canRetry(f.item))
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.item.path)]) }
                    }
                }
                ForEach(summary.skippedItems, id: \.item.id) { s in
                    OutcomeCard(item: s.item, symbol: "minus.circle", tint: .orange,
                                text: appString("\(s.reason). It’ll be offered again in the next scan.")) { EmptyView() }
                }
            }
        }
        if summary.stopped {
            Text("Stopped. \(summary.notTried.count) items were not tried; they’re still selected.")
                .foregroundStyle(.secondary)
        }
        RemovedList(summary: summary)
        HStack {
            Spacer()
            Button("Done") { model.closeCleanSheet() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent).controlSize(.large)
                .accessibilityIdentifier("sheet.doneButton")
        }
    }

    private struct OutcomeCard<Actions: View>: View {
        let item: Item
        let symbol: String
        let tint: Color
        let text: String
        @ViewBuilder let actions: Actions

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: symbol).foregroundStyle(tint)
                    Text(item.name).font(.headline)
                    Spacer()
                    Bytes(item.bytes).foregroundStyle(.secondary)
                }
                Text(text).foregroundStyle(.secondary)
                HStack { actions }.buttonStyle(.glass)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        }
    }
}
