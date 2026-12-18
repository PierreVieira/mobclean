import AppKit
import MobcleanKit
import SwiftUI

/// What clean removed, grouped by clean: restore saved work, recreate devices.
struct HistoryScreen: View {
    @Environment(AppModel.self) private var model
    @State private var onlyBackups = false
    @State private var expanded: Set<Date> = []

    var body: some View {
        let all = model.historyGroups
        let groups = onlyBackups ? all.filter { !$0.openBackups.isEmpty } : all
        let backups = all.reduce(0) { $0 + $1.openBackups.count }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("History").font(.title.bold())
                        Text("\(ByteFormat.string(model.freedWithMobclean)) freed since you installed mobclean · \(backups) backups of uncommitted work")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Show", selection: $onlyBackups) {
                        Text("All cleans").tag(false)
                        Text("With backups").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .accessibilityIdentifier("history.filter")
                }
                if groups.isEmpty {
                    Text("Nothing removed yet.").foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(groups) { group in
                            // Open at first when something in it can be brought back.
                            let opensItself = !group.openBackups.isEmpty || !group.devices.isEmpty
                            GroupRow(group: group, expanded: Binding(
                                get: { expanded.contains(group.id) != opensItself },
                                set: { on in if on != opensItself { expanded.insert(group.id) } else { expanded.remove(group.id) } }))
                            if group.id != groups.last?.id { Divider() }
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(.separator))
                }
                Text("Worktrees with unsaved work are backed up under refs/mobclean before they go, and kept until you delete them. Emulators and simulators are not: they can be made again, empty, with the same settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(28)
        }
        .navigationTitle("History")
        .containerID("main.history")
        .task { await model.refreshDiskAndHistory() }
        .sheet(isPresented: Binding(get: { model.historyAction != .idle }, set: { if !$0 { model.dismissHistoryAction() } })) {
            HistorySheet().frame(width: 500)
        }
    }
}

private struct GroupRow: View {
    @Environment(AppModel.self) private var model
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
                Text(group.time, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                Text(title).fontWeight(group.backups.isEmpty && group.devices.isEmpty ? .regular : .semibold)
                Spacer()
                if !group.openBackups.isEmpty {
                    Text(group.openBackups.count == 1 ? "1 BACKUP" : "\(group.openBackups.count) BACKUPS").font(.caption2.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.orange.opacity(0.15), in: .rect(cornerRadius: 8)).foregroundStyle(.orange)
                }
                Bytes(group.bytes).fontWeight(.bold).foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .contentShape(.rect)
            .onTapGesture { expanded.toggle() }
            if expanded {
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
                .background(.background, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
                .padding(.leading, 138).padding(.trailing, 16).padding(.bottom, 14)
            }
        }
        .background(expanded ? Color.secondary.opacity(0.06) : .clear)
    }

    private var title: String {
        let names = group.counts.map { c in "\(c.count) \(Self.noun(c.section, c.count))" }
        return names.formatted(.list(type: .and))
    }

    /// The kind of item, by the sidebar section it is listed in.
    static func noun(_ section: SidebarSection, _ count: Int) -> String {
        let one = count == 1
        switch section {
        case .worktrees: return one ? String(localized: "worktree") : String(localized: "worktrees")
        case .android: return one ? String(localized: "Android item") : String(localized: "Android items")
        case .ios: return one ? String(localized: "simulator") : String(localized: "simulators")
        case .xcode: return one ? String(localized: "Xcode item") : String(localized: "Xcode items")
        case .gradle: return one ? String(localized: "toolchain version") : String(localized: "toolchain versions")
        default: return one ? String(localized: "item") : String(localized: "items")
        }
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
            case .confirmRestore(let r): ConfirmRestore(record: r)
            case .restoring(let r), .recreating(let r):
                HStack { ProgressView().controlSize(.small); Text("Working on \(r.name)…") }
            case .restored(let r, let result): RestoreDone(record: r, result: result)
            case .restoreFailed(let r, let failure): RestoreFailed(record: r, failure: failure)
            case .confirmRecreate(let r): ConfirmRecreate(record: r)
            case .recreated(let r, let result): Recreated(record: r, result: result)
            case .recreateFailed(let r, let message): RecreateFailed(record: r, message: message)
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
            Text("It comes back as a new worktree, on its branch, with the work you hadn’t committed, as it was \(record.time.formatted(date: .abbreviated, time: .omitted)).")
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
                Text(record.branch ?? String(localized: "Its own"))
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
            Image(systemName: record.device?.isAndroid == true ? "candybarphone" : "iphone").foregroundStyle(.orange)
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
            Text("A fresh, empty \(result.isAndroid ? String(localized: "emulator") : String(localized: "simulator")) with the same settings. mobclean keeps it until you remove it.")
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
                        Text("You have \(notes.current) · released \(date.formatted(date: .long, time: .omitted))")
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
