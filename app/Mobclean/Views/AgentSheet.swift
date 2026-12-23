import MobcleanKit
import SwiftUI

/// The sheet over the main window for one request of an agent: the full list to approve,
/// then the progress and what happened. The user opens it, and it keeps to its request.
struct AgentSheet: View {
    let review: AgentReview
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let r = review.requests.request(id) {
                switch r.state {
                case .checking: Checking(review: review, request: r)
                case .waiting:
                    if let record = r.record { ConfirmBack(review: review, request: r, record: record) } else { Confirm(review: review, request: r) }
                case .restoring:
                    AgentRestoring(request: r).containerID("agent.sheet.restoring")
                    CloseButton(review: review)
                case .broughtBack(let b): Back(review: review, request: r, back: b)
                case .removing(let p): Removing(review: review, request: r, progress: p)
                case .done(let s): Done(review: review, request: r, summary: r.outcome ?? s)
                default: NotRemoved(review: review, request: r)
                }
            } else {
                // Forgotten while the sheet was open: nothing left to show, but a way out.
                CloseButton(review: review)
            }
        }
        .padding(22)
        .frame(width: 520)
    }
}

/// The sheet's title and the line under it.
private struct Heading: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("agent.sheet.title")
            Text(verbatim: text).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Checking: View {
    let review: AgentReview
    let request: AgentRequest

    var body: some View {
        Heading(title: AgentText.title(request), text: AgentText.connection(request))
            .containerID("agent.sheet.checking")
        AgentChecking(request: request)
        HStack {
            NotNow(review: review)
            Spacer()
            Deny(review: review, request: request)
        }
        .controlSize(.large)
    }
}

/// The items, as mobclean's own scan has them, each with its tick.
private struct Confirm: View {
    @Environment(AppModel.self) private var model
    let review: AgentReview
    let request: AgentRequest

    var body: some View {
        let picked = request.tickedItems
        let bytes = picked.reduce(0) { $0 + $1.bytes }
        let settled = review.isSettled(request.id, on: .sheet)
        Heading(title: AgentText.title(request), text: subtitle(bytes))
            .containerID("agent.sheet.waiting")
            .settles(request, on: .sheet, review)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                WentAlone(request: request)
                FetchNotice(request: request)
                VStack(spacing: 0) {
                    let rows = request.offered.sorted { ($0.verdict, -$0.bytes, $0.name) < ($1.verdict, -$1.bytes, $1.name) } + request.kept
                    ForEach(rows) { item in
                        Row(review: review, request: request, item: item).disabled(!settled)
                        if item.id != rows.last?.id { Divider() }
                    }
                }
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
                ForEach(request.reviewItems) { item in
                    if let warning = AgentText.warning(item) {
                        Notice(tint: .orange, symbol: "exclamationmark.triangle") {
                            Text(verbatim: warning.head).bold().foregroundStyle(.orange) + Text(verbatim: " " + warning.rest)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 440)
        .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 4) {
            let branches = model.effectiveOptions.keepBranches ? 0 : picked.count(where: \.deletesBranch)
            if branches > 0 { Text(verbatim: appString("The branches of \(branches) worktrees are deleted with them.")) }
            Text(verbatim: AgentText.whoAsks(request) + " " + appString("The names, sizes and reasons come from mobclean’s own scan."))
        }
        .font(.caption).foregroundStyle(.secondary)
        HStack {
            NotNow(review: review)
            Spacer()
            Deny(review: review, request: request)
            // No default key: a Return meant for another window must not approve.
            Button { review.approve(request, items: picked, on: .sheet) } label: {
                Text(verbatim: picked.isEmpty ? appString("Nothing selected") : appString("Remove \(picked.count) Items") + (bytes > 0 ? " · " + ByteFormat.string(bytes) : ""))
            }
            .buttonStyle(.glassProminent)
            .disabled(picked.isEmpty || !settled)
            .accessibilityIdentifier("agent.sheet.remove")
        }
        .controlSize(.large)
    }

    private func subtitle(_ bytes: Int64) -> String {
        let untick = appString("Untick what you want to keep.")
        guard bytes > 0, let free = model.disk?.free else { return untick }
        return untick + " " + appString("Free space goes from \(ByteFormat.whole(free)) to about \(ByteFormat.whole(free + bytes)).")
    }
}

/// What an agent wants back, as the history has it. It always asks, and only here.
private struct ConfirmBack: View {
    let review: AgentReview
    let request: AgentRequest
    let record: HistoryRecord

    var body: some View {
        Heading(title: AgentText.title(request), text: AgentText.howItComesBack(record))
            .containerID("agent.sheet.waiting")
            .settles(request, on: .sheet, review)
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                Fact(title: record.name.onOneLine, text: AgentText.removed(record))
                if !record.isBranch, record.bytes > 0 { Bytes(record.bytes).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            ForEach(facts, id: \.title) { fact in
                Divider()
                Fact(title: fact.title, text: fact.text).padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        VStack(alignment: .leading, spacing: 8) {
            Text(record.device == nil ? "Restoring always asks, whatever you chose for safe items." : "Recreating always asks, whatever you chose for safe items.")
            Text(verbatim: AgentText.whoAsks(request))
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            NotNow(review: review)
            Spacer()
            Deny(review: review, request: request)
            // No default key, as for a removal.
            Button(record.device == nil ? "Restore" : "Recreate") { review.approveBringingBack(request) }
                .buttonStyle(.glassProminent)
                .disabled(!review.isSettled(request.id, on: .sheet))
                .accessibilityIdentifier("agent.sheet.restore")
        }
        .controlSize(.large)
    }

    private var facts: [(title: String, text: String)] {
        let none = appString("None")
        if record.device != nil { return [(appString("Folder"), record.path.onOneLine)] }
        guard record.isBranch else {
            return [(appString("Folder"), record.path.onOneLine), (appString("Branch"), record.branch?.onOneLine ?? none),
                    (appString("Saved work"), record.backupRef == nil ? none : appString("Changes that weren’t committed"))]
        }
        return [(appString("Repository"), (record.repo ?? record.path).onOneLine), (appString("Commit"), shortCommit(record.head ?? "—"))]
    }
}

private struct Fact: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
            Text(verbatim: text).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// The item is being restored or recreated.
struct AgentRestoring: View {
    let request: AgentRequest

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(verbatim: appString("Bringing back \(request.record?.name.onOneLine ?? "")…")).fontWeight(.semibold)
        }
    }
}

/// It is back: where, and with what.
private struct Back: View {
    let review: AgentReview
    let request: AgentRequest
    let back: BroughtBack

    var body: some View {
        if let ending = AgentText.ending(request) {
            Heading(title: ending.title, text: ending.text).containerID("agent.sheet.done")
        }
        Card(spacing: 4) {
            Fact(title: request.record?.isBranch == true ? appString("Repository") : appString("Folder"), text: back.path.onOneLine)
            if let warning = back.warning { Text(verbatim: warning.onOneLine).font(.caption).foregroundStyle(.orange) }
        }
        HStack {
            ShowHistory(review: review)
            Spacer()
            Button("Done") { review.closeReview() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("agent.sheet.close")
        }
        .controlSize(.large)
    }
}

private struct Row: View {
    let review: AgentReview
    let request: AgentRequest
    let item: Item

    var body: some View {
        let offered = request.offered.contains { $0.id == item.id }
        let name = item.name.onOneLine
        HStack(spacing: 10) {
            if offered {
                Toggle(isOn: Binding(get: { request.ticked.contains(item.id) },
                                     set: { review.requests.setTicked($0, item: item.id, in: request.id) })) { EmptyView() }
                    .toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel(Text(verbatim: appString("Select \(name)")))
                    .accessibilityIdentifier("agent.check.\(item.id)")
            } else {
                Image(systemName: "lock").frame(width: 16).accessibilityLabel(Text("Kept"))
            }
            VerdictPill(verdict: offered ? item.verdict : .keep)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: appString(resource: item.section.titleResource) + " · " + ReasonText.short(item).onOneLine)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if request.mayBeOutdated(item) {
                    Label("May be out of date", systemImage: "wifi.exclamationmark").font(.caption).foregroundStyle(.orange)
                        .accessibilityIdentifier("agent.outdated.\(item.id)")
                }
            }
            Spacer()
            if !item.isBranch { Bytes(item.bytes) }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .opacity(offered ? 1 : 0.72)
        .help(item.path)
    }
}

private struct Removing: View {
    let review: AgentReview
    let request: AgentRequest
    let progress: CleanProgress

    var body: some View {
        let done = appString("\(progress.doneCount) of \(progress.items.count) done")
        Heading(title: appString("Removing \(progress.items.count) items for \(request.agent.displayName)…"),
                text: progress.totalBytes > 0 ? done + " · " + appString("\(ByteFormat.string(progress.freed)) of \(ByteFormat.string(progress.bytesToFree))") : done)
            .containerID("agent.sheet.removing")
        ProgressView(value: progress.fraction).accessibilityLabel(Text("Cleaning progress"))
        SheetList(progress.items) { item in
            HStack(spacing: 10) {
                OutcomeIcon(outcome: progress.outcomes[item.id], isCurrent: item.id == progress.currentID)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.name.onOneLine).fontWeight(item.id == progress.currentID ? .semibold : .regular)
                    if item.id == progress.currentID {
                        Text("Checking it once more, then removing it").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !item.isBranch { Bytes(item.bytes).foregroundStyle(.secondary) }
            }
        }
        if request.isWithoutAsking {
            Text("Without asking, as you chose in Settings.").font(.caption).foregroundStyle(.secondary)
        }
        Text(verbatim: appString("You can close this. It goes on in the menu bar, and \(request.agent.displayName) gets the result."))
            .font(.caption).foregroundStyle(.secondary)
        HStack {
            Spacer()
            Button("Stop After This Item") { review.requests.stopAfterCurrentItem(request.id) }
                .buttonStyle(.glass)
                .disabled(progress.stopRequested)
                .accessibilityIdentifier("agent.sheet.stop")
            Button("Close") { review.closeReview() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glassProminent)
        }
        .controlSize(.large)
    }
}

private struct Done: View {
    @Environment(AppModel.self) private var model
    let review: AgentReview
    let request: AgentRequest
    let summary: CleanSummary

    var body: some View {
        if let ending = AgentText.ending(request) {
            Heading(title: ending.title, text: ending.text).containerID("agent.sheet.done")
        }
        SheetList(request.items) { item in
            HStack(spacing: 10) {
                icon(item)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.name.onOneLine)
                    Text(verbatim: detail(item)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if !item.isBranch { Bytes(item.bytes).foregroundStyle(.secondary) }
            }
            .containerID("agent.result.\(item.id)")
        }
        ForEach(AgentText.changed(summary).prefix(3)) { skip in
            Notice(tint: .orange, symbol: "exclamationmark.triangle") {
                let alone = request.wentWithoutAsking(skip.id)
                Text(verbatim: alone ? appString("\(name(skip)) changed after it was checked.") : appString("\(name(skip)) changed after you approved it."))
                    .bold().foregroundStyle(.orange)
                    + Text(verbatim: " " + (AgentText.now(skip).map { $0 + " " } ?? "")
                        + (alone ? appString("mobclean left it alone.") : appString("Your approval was for the item as it was.")))
            }
        }
        if summary.result.freeBefore > 0, summary.result.freeAfter > 0 {
            HStack(alignment: .firstTextBaseline) {
                Text("Free space").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(verbatim: ByteFormat.whole(summary.result.freeBefore) + " → " + ByteFormat.whole(summary.result.freeAfter))
                    .font(.title3.bold()).monospacedDigit()
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        }
        Text(verbatim: AgentText.told(request, summary)).font(.caption).foregroundStyle(.secondary)
        HStack {
            if summary.removedCount > 0 { ShowHistory(review: review) }
            Spacer()
            Button("Done") { review.closeReview() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("agent.sheet.close")
        }
        .controlSize(.large)
    }

    private func name(_ skip: CleanResult.Skipped) -> String {
        (request.items.first { $0.id == skip.id }?.name ?? skip.name ?? skip.id).onOneLine
    }

    @ViewBuilder private func icon(_ item: Item) -> some View {
        if let outcome = summary.outcomes[item.id] {
            OutcomeIcon(outcome: outcome, isCurrent: false)
        } else {
            Image(systemName: "circle.dashed").foregroundStyle(.secondary).accessibilityLabel(Text("Kept"))
        }
    }

    private func detail(_ item: Item) -> String {
        switch summary.outcomes[item.id] {
        case .removed(let r):
            if let ref = r.backupRef { return item.isBranch ? appString("You can restore it from History.") : appString("Uncommitted work saved to \(ref)") }
            if r.device != nil { return appString("You can make it again, empty") }
            return ReasonText.short(item).onOneLine
        case .failed(let error): return error.onOneLine
        case .skipped(let why):
            let changed = AgentText.changed(summary).contains { $0.id == item.id }
            guard changed else { return why.onOneLine }
            return request.wentWithoutAsking(item.id) ? appString("It changed after it was checked") : appString("It changed after you approved it")
        case nil:
            if summary.items.contains(where: { $0.id == item.id }) { return appString("Not tried") }
            return request.offered.contains { $0.id == item.id } ? appString("You kept it") : ReasonText.short(item).onOneLine
        }
    }
}

/// Denied, expired, canceled, refused, or a check that failed.
private struct NotRemoved: View {
    @Environment(AppModel.self) private var model
    let review: AgentReview
    let request: AgentRequest

    var body: some View {
        if let ending = AgentText.ending(request) {
            Heading(title: ending.title, text: ending.text).containerID("agent.sheet.over")
        }
        if case .refused = request.state, !request.items.isEmpty {
            SheetList(request.items) { item in
                HStack(spacing: 10) {
                    VerdictPill(verdict: request.offered.contains { $0.id == item.id } ? item.verdict : .keep)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.name.onOneLine)
                        Text(verbatim: ReasonText.short(item).onOneLine).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !item.isBranch { Bytes(item.bytes).foregroundStyle(.secondary) }
                }
            }
        }
        HStack {
            switch request.state {
            case .canceled where request.purpose == .clean:
                Button("Open Overview") { model.section = .overview; review.closeReview() }.buttonStyle(.glass)
            case .denied, .expired: ShowHistory(review: review)
            // The removal to undo is there, and it may be one the user made.
            case .canceled, .notBroughtBack: ShowHistory(review: review, filter: .everything)
            default: EmptyView()
            }
            Spacer()
            Button("Close") { review.closeReview() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("agent.sheet.close")
        }
        .controlSize(.large)
    }
}

// MARK: - Buttons

private struct CloseButton: View {
    let review: AgentReview

    var body: some View {
        HStack {
            Spacer()
            Button("Close") { review.closeReview() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glassProminent)
        }
        .controlSize(.large)
    }
}

/// Esc leaves the request waiting.
private struct NotNow: View {
    let review: AgentReview

    var body: some View {
        Button("Not Now") { review.closeReview() }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.glass)
            .accessibilityHint(Text("The request keeps waiting for you."))
            .accessibilityIdentifier("agent.sheet.notNow")
    }
}

private struct Deny: View {
    let review: AgentReview
    let request: AgentRequest

    var body: some View {
        Button("Don’t Allow") { review.deny([request.id]) }
            .buttonStyle(.glass)
            .accessibilityIdentifier("agent.sheet.deny")
    }
}

private struct ShowHistory: View {
    @Environment(AppModel.self) private var model
    let review: AgentReview
    var filter = HistoryFilter.agents

    var body: some View {
        Button("Show in History") { model.showHistory(filter); review.closeReview() }.buttonStyle(.link)
            .accessibilityIdentifier("agent.sheet.history")
    }
}
