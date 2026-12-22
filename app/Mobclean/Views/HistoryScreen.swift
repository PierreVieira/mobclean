import AppKit
import MobcleanKit
import SwiftUI

/// What clean removed, grouped by clean: restore saved work and deleted branches, recreate
/// devices.
struct HistoryScreen: View {
    @Environment(AppModel.self) private var model
    @State private var expanded: Set<String> = []

    var body: some View {
        @Bindable var model = model
        let entries = model.shownHistory
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("History").font(.title.bold())
                        Text(verbatim: summary).foregroundStyle(.secondary)
                            .accessibilityIdentifier("history.summary")
                    }
                    Spacer()
                    Toggle("With backups", isOn: $model.historyOnlyBackups).toggleStyle(.checkbox)
                        .accessibilityIdentifier("history.backups")
                    Picker("Show", selection: $model.historyFilter) {
                        Text("Everything").tag(HistoryFilter.everything)
                        Text("By me").tag(HistoryFilter.mine)
                        Text("By agents").tag(HistoryFilter.agents)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .accessibilityIdentifier("history.filter")
                }
                if let restored = model.restoredBranch { RestoredBranchBanner(result: restored) }
                if entries.isEmpty {
                    Text(nothing).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(entries) { entry in
                            switch entry {
                            case .clean(let group):
                                // Open at first when something in it can be brought back.
                                let opensItself = group.canRestore || !group.devices.isEmpty
                                GroupRow(group: group, expanded: Binding(
                                    get: { expanded.contains(group.id) != opensItself },
                                    set: { on in if on != opensItself { expanded.insert(group.id) } else { expanded.remove(group.id) } }))
                            case .nothingRemoved(let record), .broughtBack(let record): AgentRecordRow(record: record)
                            }
                            if entry.id != entries.last?.id { Divider() }
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(.separator))
                }
                if model.historyFilter == .agents {
                    Text("Scans by agents are not listed here, because they change nothing.").font(.caption).foregroundStyle(.secondary)
                }
                Text("Worktrees with unsaved work are backed up under refs/mobclean before they go, and kept until you delete them. Emulators and simulators are not: they can be made again, empty, with the same settings.")
                    .font(.caption).foregroundStyle(.secondary)
                if model.branchesDeleted > 0 {
                    Text("A deleted branch stays saved in its repository, under refs/mobclean, until you delete its saved copy here.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(28)
        }
        .navigationTitle("History")
        .containerID("main.history")
        .task { await model.refreshDiskAndHistory() }
        .onDisappear { model.dismissRestoredBranch() }
        .sheet(isPresented: Binding(get: { model.historyAction != .idle }, set: { if !$0 { model.dismissHistoryAction() } })) {
            HistorySheet().frame(width: 500)
        }
    }

    private var nothing: LocalizedStringKey {
        switch model.historyFilter {
        case .everything: "Nothing removed yet."
        case .mine: "You haven’t removed anything yet."
        case .agents: "No agent has asked to remove anything yet."
        }
    }

    /// What was freed, by whom the filter shows.
    private var summary: String {
        let agents = model.agentsFreed
        if model.historyFilter == .agents {
            return appString("Agents freed \(ByteFormat.string(agents.total)): \(ByteFormat.string(agents.approved)) you approved, \(ByteFormat.string(agents.withoutAsking)) without asking")
        }
        if model.historyFilter == .mine {
            return appString("You freed \(ByteFormat.string(model.freedWithMobclean - agents.total)) since you installed mobclean")
        }
        let backups = model.historyGroups.reduce(0) { $0 + $1.openBackups.count }
        guard model.branchesDeleted > 0 else {
            return appString("\(ByteFormat.string(model.freedWithMobclean)) freed since you installed mobclean · \(backups) backups of uncommitted work")
        }
        return appString("\(ByteFormat.string(model.freedWithMobclean)) freed and \(model.branchesDeleted) branches deleted since you installed mobclean")
            + (backups > 0 ? " · " + appString("\(backups) backups of uncommitted work") : "")
    }
}

/// When it happened, in the first column of the list.
private struct RowTime: View {
    let time: Date

    var body: some View {
        Text(time, format: .dateTime.month(.abbreviated).day().hour().minute())
            .font(.caption).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
    }
}

/// Something an agent asked for that removed nothing: denied, expired, or brought back.
private struct AgentRecordRow: View {
    @Environment(AppEnvironment.self) private var app: AppEnvironment?
    let record: HistoryRecord

    var body: some View {
        let agent = AgentHistoryText.name(record.agent ?? "", app?.agents?.store)
        let isBack = record.event == .restored || record.event == .recreated
        HStack(spacing: 12) {
            // Under the arrows of the lines that open.
            Image(systemName: "chevron.right").hidden().accessibilityHidden(true)
            RowTime(time: record.time)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: isBack ? appString("\(record.name.onOneLine) is back") : record.action != nil ? appString("Nothing brought back") : appString("Nothing removed")).fontWeight(.semibold)
                Text(verbatim: isBack ? broughtBack(agent) : AgentHistoryText.refused(record, agent: agent)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if isBack || record.action != nil { Text(verbatim: "—").foregroundStyle(.secondary).accessibilityHidden(true) } else { Bytes(0).fontWeight(.bold).foregroundStyle(Color.accentColor) }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("history.\(record.event.rawValue).\(record.itemID)")
    }

    private func broughtBack(_ agent: String) -> String {
        record.event == .restored ? appString("\(agent) asked to restore it · you approved") : appString("\(agent) asked to recreate it · you approved")
    }
}

private struct GroupRow: View {
    @Environment(AppModel.self) private var model
    @Environment(AppEnvironment.self) private var app: AppEnvironment?
    let group: HistoryGroup
    @Binding var expanded: Bool
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { expanded.toggle() } label: {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(expanded ? "Hide items" : "Show items"))
                RowTime(time: group.time)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(group.backups.isEmpty && group.devices.isEmpty && !group.isBranches && group.agent == nil ? .regular : .semibold)
                    if let agent = group.agent {
                        HStack(spacing: 4) {
                            if let logo = AgentConnection(id: agent, name: "").logo { BrandMark(name: logo, size: 11) }
                            Text(verbatim: AgentHistoryText.approval(group.request, count: group.removed.count, agent: AgentHistoryText.name(agent, app?.agents?.store)))
                                .accessibilityIdentifier("history.agent.\(agent)")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !group.openBackups.isEmpty {
                    Text(group.openBackups.count == 1 ? "1 BACKUP" : "\(group.openBackups.count) BACKUPS").font(.caption2.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.orange.opacity(0.15), in: .rect(cornerRadius: 8)).foregroundStyle(.orange)
                }
                if group.isBranches {
                    if !group.savedCopies.isEmpty {
                        Button("Delete Saved Copies…") { model.askToDeleteCopies(of: group) }.buttonStyle(.link)
                            .accessibilityIdentifier("history.deleteCopies")
                    }
                    if !group.savedCopies.isEmpty {
                        Text("CAN BE RESTORED").font(.caption2.weight(.bold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.green.opacity(0.15), in: .rect(cornerRadius: 8)).foregroundStyle(.green)
                    }
                } else {
                    Bytes(group.bytes).fontWeight(.bold).foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .contentShape(.rect)
            .onTapGesture { expanded.toggle() }
            if expanded, group.isBranches {
                VStack(spacing: 0) {
                    ForEach(group.removed) { r in
                        BranchRecordRow(group: group, record: r)
                        if r.id != group.removed.last?.id { Divider() }
                    }
                }
                .modifier(RecordCard())
            } else if expanded {
                let special = group.backups + group.devices.filter { d in !group.backups.contains(d) }
                let rest = group.removed.filter { r in !special.contains(r) }
                VStack(spacing: 0) {
                    ForEach(special + (showAll ? rest : [])) { r in RecordRow(group: group, record: r) }
                    if !rest.isEmpty && !showAll {
                        HStack(spacing: 4) {
                            Text("and \(rest.count) more items, all merged or rebuildable ·")
                            Button("Show all") { showAll = true }.buttonStyle(.link)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                    }
                }
                .modifier(RecordCard())
            }
        }
        .background(expanded ? Color.secondary.opacity(0.06) : .clear)
    }

    private var title: String {
        let names = group.counts.map { c in "\(c.count) \(Self.noun(c.section, c.count))" }
        return names.formatted(.list(type: .and).locale(AppLocale.current))
    }

    /// The kind of item, by the sidebar section it is listed in.
    static func noun(_ section: SidebarSection, _ count: Int) -> String {
        let one = count == 1
        switch section {
        case .worktrees: return one ? appString("worktree") : appString("worktrees")
        case .branches: return one ? appString("branch") : appString("branches")
        case .android: return one ? appString("Android item") : appString("Android items")
        case .ios: return one ? appString("simulator") : appString("simulators")
        case .xcode: return one ? appString("Xcode item") : appString("Xcode items")
        case .gradle: return one ? appString("toolchain version") : appString("toolchain versions")
        case .caches: return one ? appString("build cache") : appString("build caches")
        default: return one ? appString("item") : appString("items")
        }
    }
}

/// The card a clean's records are on.
private struct RecordCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.background, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
            .padding(.leading, 138).padding(.trailing, 16).padding(.bottom, 14)
    }
}

private struct RecordRow: View {
    @Environment(AppModel.self) private var model
    let group: HistoryGroup
    let record: HistoryRecord

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(record.name).fontWeight(.semibold)
                detail.font(.caption).foregroundStyle(.secondary)
                if let ref = record.backupRef {
                    Text(ref).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer()
            if group.wasBroughtBack(record) {
                Text(record.device == nil ? "RESTORED" : "RECREATED").font(.caption2.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.green.opacity(0.15), in: .rect(cornerRadius: 8)).foregroundStyle(.green)
            } else if record.backupRef != nil {
                Button("Restore…") { model.askToRestore(record) }.buttonStyle(.glassProminent)
                    .accessibilityIdentifier("history.restore.\(record.name)")
            } else if record.device != nil {
                Button("Recreate…") { model.askToRecreate(record) }.buttonStyle(.glass)
                    .accessibilityIdentifier("history.recreate.\(record.name)")
            } else {
                Bytes(record.bytes).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var detail: Text {
        if group.wasBroughtBack(record), record.device == nil {
            return Text("Restored")
        }
        if let device = record.device {
            return Text(device.isAndroid ? "Android emulator · not backed up" : "iOS simulator · not backed up")
        }
        if record.backupRef != nil {
            return Text("Worktree · uncommitted work backed up") + Text(record.branch.map { " · \($0)" } ?? "")
        }
        return Text(record.category)
    }
}

/// The restore and recreate sheets, by `HistoryAction`.
private struct HistorySheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.historyAction {
            case .idle: EmptyView()
            case .confirmRestore(let r): if r.isBranch { ConfirmRestoreBranch(record: r) } else { ConfirmRestore(record: r) }
            case .restoring(let r), .recreating(let r):
                HStack { ProgressView().controlSize(.small); Text("Working on \(r.name)…") }
            case .restored(let r, let result): RestoreDone(record: r, result: result)
            case .restoreFailed(let r, let failure):
                if r.isBranch { RestoreBranchFailed(record: r, failure: failure) } else { RestoreFailed(record: r, failure: failure) }
            case .confirmRecreate(let r): ConfirmRecreate(record: r)
            case .recreated(let r, let result): Recreated(record: r, result: result)
            case .recreateFailed(let r, let message): RecreateFailed(record: r, message: message)
            case .confirmDeleteCopies(let records):
                ConfirmDeleteCopies(records: records)
            case .deletingCopies(let records):
                HStack { ProgressView().controlSize(.small); Text("Deleting \(records.count) saved copies…") }
            case .deleteCopiesFailed(let message): DeleteCopiesFailed(message: message)
            }
        }
        .padding(22)
    }
}

private struct ConfirmRestore: View {
    @Environment(AppModel.self) private var model
    let record: HistoryRecord
    @State private var folder = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Restore \(record.name)?").font(.headline)
            Text("It comes back as a new worktree, on its branch, with the work you hadn’t committed, as it was \(record.time.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLocale.current))).")
                .foregroundStyle(.secondary)
        }
        .containerID("restore.confirm")
        VStack(alignment: .leading, spacing: 6) {
            Text("Worktree folder").fontWeight(.semibold)
            HStack {
                TextField("", text: $folder).textFieldStyle(.roundedBorder)
                Button("Choose…") { choose() }
            }
        }
        Grid(alignment: .leading, verticalSpacing: 8) {
            GridRow {
                Text("Branch").foregroundStyle(.secondary)
                Text(record.branch ?? appString("Its own"))
            }
            GridRow {
                Text("Saved work").foregroundStyle(.secondary)
                Text(record.backupRef ?? "—").font(.system(.caption, design: .monospaced))
            }
        }
        .font(.caption)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
        HStack {
            Spacer()
            Button("Cancel") { model.dismissHistoryAction() }.keyboardShortcut(.cancelAction)
            Button("Restore") {
                let path = folder == record.path || folder.isEmpty ? nil : folder
                Task { await model.restore(record, path: path) }
            }
            .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
            .accessibilityIdentifier("restore.go")
        }
        .controlSize(.large)
        .onAppear { folder = record.path }
    }

    private func choose() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = record.name
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }
}

private struct RestoreDone: View {
    @Environment(AppModel.self) private var model
    let record: HistoryRecord
    let result: RestoreResult

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark").font(.title2.bold()).foregroundStyle(.green)
                .frame(width: 52, height: 52).background(.green.opacity(0.15), in: .circle)
            Text("\(result.name) is back").font(.title3.bold())
            Text("On \(result.branch), with \(result.uncommitted) files you hadn’t committed, just as they were.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .containerID("restore.done")
        VStack(alignment: .leading, spacing: 4) {
            Text("Worktree").font(.caption).foregroundStyle(.secondary)
            Text(result.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if let w = result.warning { Text(w).font(.caption).foregroundStyle(.orange) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
        HStack {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.path)]) }
            Spacer()
            Button("Done") { model.dismissHistoryAction() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                .accessibilityIdentifier("history.done")
        }
        .controlSize(.large)
    }
}

private struct RestoreFailed: View {
    @Environment(AppModel.self) private var model
    let record: HistoryRecord
    let failure: RestoreFailure
    @State private var branch = ""
    @State private var showsLog = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
                .frame(width: 40, height: 40).background(.red.opacity(0.12), in: .circle)
            VStack(alignment: .leading, spacing: 4) {
                Text("Couldn’t restore \(record.name)").font(.headline)
                Text("Nothing was changed, and the backup is safe.").foregroundStyle(.secondary)
            }
        }
        .containerID("restore.failed")
        Text(failure.message).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
        if failure.suggestsNewBranch {
            VStack(alignment: .leading, spacing: 6) {
                Text("Restore on a new branch").fontWeight(.semibold)
                Text("Starts from the same commits, with the saved files.").font(.caption).foregroundStyle(.secondary)
                TextField("New branch name", text: $branch).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("restore.branch")
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.1), in: .rect(cornerRadius: 14))
        }
        HStack {
            if !failure.log.isEmpty { Button("Show Log…") { showsLog = true }.buttonStyle(.link) }
            Spacer()
            Button("Cancel") { model.dismissHistoryAction() }.keyboardShortcut(.cancelAction)
            if failure.suggestsNewBranch {
                Button("Restore on New Branch") {
                    // The folder the user picked stays.
                    Task { await model.restore(record, path: failure.path, branch: branch.trimmingCharacters(in: .whitespacesAndNewlines)) }
                }
                .buttonStyle(.glassProminent).disabled(branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("restore.newBranch")
            } else {
                Button("Try Again") { model.askToRestore(record) }.buttonStyle(.glassProminent)
            }
        }
        .controlSize(.large)
        .onAppear { branch = (record.branch ?? record.name) + "-restored" }
        .sheet(isPresented: $showsLog) { LogSheet(text: failure.log) }
    }
}

private struct ConfirmRecreate: View {
    @Environment(AppModel.self) private var model
    let record: HistoryRecord

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: record.device?.isAndroid == true ? "candybarphone" : SidebarSection.ios.symbol).foregroundStyle(.orange)
                .frame(width: 40, height: 40).background(.orange.opacity(0.15), in: .circle)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(record.name) can’t be brought back").font(.headline)
                Text(record.device?.isAndroid == true
                     ? "Emulators aren’t backed up: their disks are large and rebuilt from a system image. The apps and data that were inside it are gone."
                     : "Simulators aren’t backed up: the apps and data that were inside it are gone.")
                    .foregroundStyle(.secondary)
            }
        }
        .containerID("recreate.confirm")
        VStack(alignment: .leading, spacing: 8) {
            Text("Make a fresh one with the same settings").fontWeight(.semibold)
            Grid(alignment: .leading, verticalSpacing: 6) {
                GridRow { Text("Name").foregroundStyle(.secondary); Text(record.name) }
                if let t = record.device?.deviceType { GridRow { Text("Device").foregroundStyle(.secondary); Text(t) } }
                if let r = record.device?.runtime { GridRow { Text("Runtime").foregroundStyle(.secondary); Text(r) } }
            }
            .font(.caption)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
        if let note = record.device?.note {
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            Spacer()
            Button("Cancel") { model.dismissHistoryAction() }.keyboardShortcut(.cancelAction)
            Button("Recreate") { Task { await model.recreate(record) } }
                .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                .accessibilityIdentifier("recreate.go")
        }
        .controlSize(.large)
    }
}

private struct Recreated: View {
    @Environment(AppModel.self) private var model
    let record: HistoryRecord
    let result: RecreateResult

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark").font(.title2.bold()).foregroundStyle(.green)
                .frame(width: 52, height: 52).background(.green.opacity(0.15), in: .circle)
            Text("\(result.name) is ready").font(.title3.bold())
            Text("A fresh, empty \(result.isAndroid ? appString("emulator") : appString("simulator")) with the same settings. mobclean keeps it until you remove it.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let w = result.warning { Text(w).font(.caption).foregroundStyle(.orange) }
        }
        .frame(maxWidth: .infinity)
        .containerID("recreate.done")
        HStack {
            Spacer()
            Button("Done") { model.dismissHistoryAction() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                .accessibilityIdentifier("history.done")
        }
        .controlSize(.large)
    }
}

private struct RecreateFailed: View {
    @Environment(AppModel.self) private var model
    let record: HistoryRecord
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
                .frame(width: 40, height: 40).background(.red.opacity(0.12), in: .circle)
            VStack(alignment: .leading, spacing: 4) {
                Text("Couldn’t recreate \(record.name)").font(.headline)
                Text("Nothing was created. Its record is safe, so you can try again.").foregroundStyle(.secondary)
            }
        }
        .containerID("recreate.failed")
        Text(message).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
        if let manual = record.device?.manual {
            HStack {
                Text(manual).font(.system(.caption, design: .monospaced)).lineLimit(2).textSelection(.enabled)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(manual, forType: .string)
                }
                .buttonStyle(.link)
            }
        }
        Text("The other way this can fail: a device with that name already exists. mobclean never overwrites one; rename or remove it, then try again.")
            .font(.caption).foregroundStyle(.secondary)
        HStack {
            Spacer()
            Button("Cancel") { model.dismissHistoryAction() }.keyboardShortcut(.cancelAction)
            Button("Try Again") { Task { await model.recreate(record) } }.buttonStyle(.glassProminent)
        }
        .controlSize(.large)
    }
}

/// What's new in an update, with the way to install it.
struct WhatsNewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let notes: ReleaseNotes
    let install: (() -> Void)?

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                AppMark(size: 64)
                Text("What’s new in mobclean \(notes.version)").font(.title2.bold())
                Group {
                    if let date = notes.date {
                        Text("You have \(notes.current) · released \(date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: AppLocale.current)))")
                    } else {
                        Text("You have \(notes.current)")
                    }
                }
                .foregroundStyle(.secondary)
            }
            .containerID("whatsNew")
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(notes.highlights.enumerated()), id: \.offset) { _, h in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(h.title).fontWeight(.semibold)
                            if !h.text.isEmpty { Text(h.text).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let footnote = notes.footnote {
                Text(footnote).font(.caption).foregroundStyle(.secondary).padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
            }
            HStack {
                if let url = notes.notesURL { Button("Full Release Notes") { openURL(url) }.buttonStyle(.link) }
                Spacer()
                Button("Later") { model.whatsNew = nil }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("whatsNew.later")
                if let install {
                    Button("Restart to Update") { model.whatsNew = nil; install() }.buttonStyle(.glassProminent)
                }
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 480)
    }
}
