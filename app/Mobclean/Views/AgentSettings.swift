import AppKit
import MobcleanKit
import SwiftUI

/// Settings > Agents: who can ask mobclean, and how each one is connected.
struct AgentsPane: View {
    @Environment(AppEnvironment.self) private var app

    var body: some View {
        if let agents = app.agents {
            AgentsForm(agents: agents) { app.showHistory(.agents) }
        } else {
            Form { Text("This build has no mobclean inside it.").foregroundStyle(.secondary) }.formStyle(.grouped)
        }
    }
}

struct AgentsForm: View {
    let agents: AgentService
    /// Opens History on what agents did.
    var showHistory: () -> Void = {}
    @State private var notifications: NotificationStatus?

    var body: some View {
        let connector = agents.connector
        Form {
            Text("Let your AI agents ask mobclean what can go and clean up after their own tasks. It runs on this Mac and opens no network port.")
                .foregroundStyle(.secondary)
            AgentTroubles(agents: agents)
            Section {
                if connector.rows.isEmpty {
                    Text("mobclean found no agent it knows. You can still set one up by hand.").foregroundStyle(.secondary)
                }
                ForEach(connector.rows) { AgentRow(connector: connector, row: $0) }
            } header: {
                Text(connector.rows.contains(where: \.isConnected) ? "Agents" : "Found on this Mac")
            }
            Section {
                LabeledContent {
                    Button("Set Up…") { connector.askToSetUp() }
                        .disabled(connector.helper.path == nil)
                        .accessibilityLabel(Text("Set up another agent"))
                        .accessibilityIdentifier("agents.setUp")
                } label: {
                    Text("Another agent")
                    Text("Any app that can run a local MCP server.")
                }
            }
            Section("What an agent can do") {
                AgentAbility(symbol: "checkmark", tint: .green, title: "Scan, explain and read the history",
                             text: "It only reads, so mobclean doesn’t ask.")
                AgentAbility(symbol: "lock", tint: .secondary, title: "Remove or restore",
                             text: "You decide in mobclean, even if the agent asks you too.")
            }
            WhenAgentsAsk()
            Section {
                NotifyAgentsToggle()
                if notifications == .denied || notifications == .notDetermined { NotificationPermission(status: $notifications) }
            }
            HStack {
                Spacer()
                Button("Show What Agents Did", action: showHistory).accessibilityIdentifier("agents.history")
            }
            .listRowBackground(Color.clear)
        }
        .formStyle(.grouped)
        .tracksNotifications($notifications)
        .onAppear { connector.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The agents' settings may have been edited meanwhile.
            connector.refresh()
        }
        .sheet(isPresented: Binding(get: { connector.step != nil }, set: { if !$0 { connector.close() } })) {
            AgentSettingsSheet(connector: connector)
        }
    }
}

/// "When an agent asks to remove": what the user lets go without asking, and what always asks.
private struct WhenAgentsAsk: View {
    @Environment(Preferences.self) private var prefs
    @State private var confirms = false

    var body: some View {
        Section("When an agent asks to remove") {
            // Asking again needs no question; not being asked does.
            Picker(selection: Binding(get: { prefs.agentsRemoveWithoutAsking },
                                      set: { if $0 { confirms = !prefs.agentsRemoveWithoutAsking } else { prefs.agentsRemoveWithoutAsking = false } })) {
                Text("Ask me every time").tag(false)
                Text("Remove without asking").tag(true)
            } label: {
                Text("Items that are safe to remove")
                Text("Merged, pushed or rebuilt when needed.")
            }
            .accessibilityIdentifier("agents.withoutAsking")
            .sheet(isPresented: $confirms) {
                ConfirmWithoutAsking { on in
                    if on { prefs.agentsRemoveWithoutAsking = true }
                    confirms = false
                }
            }
            AlwaysAsks(title: "Items for review", text: "They may hold work you want, so this can’t be changed.")
            AlwaysAsks(title: "Restoring and recreating", text: "Brings something back and uses disk space.")
        }
    }
}

private struct AlwaysAsks: View {
    let title: LocalizedStringKey
    let text: LocalizedStringKey

    var body: some View {
        LabeledContent {
            Label("Always ask", systemImage: "lock").foregroundStyle(.secondary)
        } label: {
            Text(title)
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What removing without asking means, before it is turned on.
struct ConfirmWithoutAsking: View {
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepTitle(title: appString("Let agents remove safe items without asking?"),
                      text: appString("This applies to every connected agent, until you change it back."))
                .containerID("agents.withoutAsking.sheet")
            Card(spacing: 10) {
                AgentAbility(symbol: "checkmark", tint: .green, title: "Safe items go right away", text: "Merged, pushed or rebuilt when needed.")
                Divider()
                AgentAbility(symbol: "clock", tint: .secondary, title: "Items for review still wait for you", text: "So do restoring and recreating.")
                Divider()
                AgentAbility(symbol: "clock.arrow.circlepath", tint: .secondary, title: "History shows each one",
                             text: "Worktrees can be restored. Emulators and simulators come back empty.")
            }
            Text("mobclean checks each item again before it goes, and skips what changed. If it couldn’t update a repository, it asks you. This setting doesn’t limit an agent that can run commands in Terminal.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { answer(false) }.keyboardShortcut(.cancelAction).buttonStyle(.glass)
                    .accessibilityIdentifier("agents.withoutAsking.cancel")
                // No default key: it isn't one Return away.
                Button("Remove Without Asking") { answer(true) }.buttonStyle(.glassProminent)
                    .accessibilityIdentifier("agents.withoutAsking.confirm")
            }
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 500)
    }
}

/// What keeps agents from asking.
private struct AgentTroubles: View {
    let agents: AgentService

    var body: some View {
        if agents.store.isUnreadable {
            Trouble(id: "agents.unreadable") {
                Text("mobclean can’t read its list of agents, so none has access.").bold().foregroundStyle(.orange)
                    + Text(verbatim: " ") + Text("To start over, move agents.json to the Trash and connect them again.")
            } action: {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([agents.store.fileURL]) }
            }
        }
        switch agents.connector.helper {
        case .usable: EmptyView()
        case .temporary:
            Trouble(id: "agents.temporary") {
                Text("Move mobclean to Applications first.").bold().foregroundStyle(.orange)
                    + Text(verbatim: " ") + Text("It is running from a disk image or a temporary folder, and an agent would lose it there.")
            }
        case .missing:
            Trouble(id: "agents.missing") { Text("This build has no mobclean inside it.") }
        }
        switch agents.status {
        case .off, .listening: EmptyView()
        case .anotherCopy:
            Trouble(id: "agents.anotherCopy") {
                Text("Another copy of mobclean is open.").bold().foregroundStyle(.orange)
                    + Text(verbatim: " ") + Text("Agents ask that one. This one answers them once you quit it.")
            }
        case .failed(let reason):
            Trouble(id: "agents.failed") {
                Text("Agents can’t ask mobclean to remove anything now.").bold().foregroundStyle(.orange)
                    + Text(verbatim: " ") + Text("mobclean keeps trying.") + Text(verbatim: "\n" + reason.onOneLine).font(.caption)
            }
        }
    }
}

private struct Trouble<Message: View, Action: View>: View {
    let id: String
    @ViewBuilder let message: Message
    @ViewBuilder let action: Action

    init(id: String, @ViewBuilder message: () -> Message, @ViewBuilder action: () -> Action = { EmptyView() }) {
        self.id = id
        self.message = message()
        self.action = action()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
            message.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            action
        }
        .containerID(id)
    }
}

private struct AgentAbility: View {
    let symbol: String
    let tint: Color
    let title: LocalizedStringKey
    let text: LocalizedStringKey

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AgentRow: View {
    let connector: AgentConnector
    let row: AgentConnector.Row

    var body: some View {
        let name = row.connection.displayName
        HStack(spacing: 10) {
            AgentMark(agent: row.connection, showsLogo: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).fontWeight(.semibold)
                Text(verbatim: AgentSettingsText.detail(row)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if row.isConnected {
                Pill(state: isUnknown ? .cantRead : needsUpdate ? .needsUpdate : .connected).accessibilityIdentifier("agents.status.\(row.id)")
            }
            if row.status == .byHand {
                Button("Command…") { connector.showCommand(row.connection) }
                    .disabled(connector.helper.path == nil)
                    .accessibilityLabel(Text(verbatim: appString("Command for \(name)")))
                    .accessibilityIdentifier("agents.command.\(row.id)")
            }
            if let agent = row.agent, !row.isConnected || needsUpdate || isUnknown {
                // The sheet says what is wrong with settings that can't be read.
                Button(isUnknown ? "Show…" : isMoved ? "Update…" : "Connect…") { connector.askToConnect(agent) }
                    .disabled(connector.helper.path == nil)
                    .accessibilityLabel(Text(verbatim: isUnknown ? AgentSettingsText.cantRead(name) : isMoved ? appString("Update \(name)") : appString("Connect \(name)")))
                    .accessibilityIdentifier("agents.connect.\(row.id)")
            }
            if row.isConnected {
                Button("Disconnect…") { connector.askToDisconnect(row.connection) }.buttonStyle(.link)
                    .accessibilityLabel(Text(verbatim: appString("Disconnect \(name)")))
                    .accessibilityIdentifier("agents.disconnect.\(row.id)")
            }
        }
        .containerID("agents.row.\(row.id)")
    }

    private var isUnknown: Bool { if case .unknown = row.status { true } else { false } }
    private var isMoved: Bool { if case .elsewhere = row.status { true } else { false } }
    private var needsUpdate: Bool { isMoved || row.status == .linesMissing }
}

private struct Pill: View {
    enum State { case connected, needsUpdate, cantRead }
    let state: State

    var body: some View {
        let tint = state == .connected ? Color.green : .orange
        Text(state == .connected ? "CONNECTED" : state == .needsUpdate ? "NEEDS UPDATE" : "CAN’T READ").font(.caption2.weight(.bold)).fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(tint.opacity(0.15), in: .rect(cornerRadius: 8))
            .foregroundStyle(tint)
    }
}

// MARK: - Texts

@MainActor
enum AgentSettingsText {
    static func detail(_ row: AgentConnector.Row) -> String {
        let name = row.connection.displayName
        return switch row.status {
        case .notConnected, .connected: row.file ?? ""
        case .elsewhere(oldIsThere: false): appString("mobclean moved, so \(name) can’t find it.")
        case .elsewhere(oldIsThere: true): appString("\(name) starts another copy of mobclean.")
        case .linesMissing: appString("Its settings don’t have mobclean’s lines.")
        case .unknown: appString("mobclean can’t read its settings.")
        case .byHand: appString("Set up by hand")
        }
    }

    /// The part of a problem that has a place in the file.
    static func place(_ p: SettingsProblem) -> (line: Int, text: String)? {
        switch p {
        case .syntax(let e): (e.line, reason(e.reason))
        case .uneditable(let line): (line, appString("mobclean is set up here in a way it doesn’t know how to edit."))
        default: nil
        }
    }

    private static func reason(_ r: SettingsSyntaxError.Reason) -> String {
        switch r {
        case .expectedComma: appString("Expected a comma after a value.")
        case .trailingComma: appString("There is a comma with nothing after it.")
        case .comment: appString("This file can’t have comments.")
        case .unfinishedText: appString("A text has no closing quote.")
        case .endsEarly: appString("The file ends too early.")
        case .notUTF8: appString("The file isn’t UTF-8 text.")
        case .tooDeep: appString("There are too many levels.")
        case .repeated(let name): appString("“\(name.onOneLine)” is there twice.")
        case .unexpected: appString("Something here isn’t valid.")
        }
    }

    /// Why the file was left alone, in a sentence or two.
    static func why(_ p: SettingsProblem, file: String) -> String {
        switch p {
        case .syntax: appString("\(file) has an error, so mobclean left it as it was. Fix the file, then try again.")
        case .uneditable: appString("mobclean left \(file) as it was. Take what is there about mobclean out of it, then try again.")
        case .unreadable(let e): appString("\(file) can’t be opened, so mobclean left it as it was.") + " " + e.onOneLine
        case .readOnly: appString("\(file) doesn’t take changes: it, or its folder, is read-only. mobclean left it as it was.")
        case .changed: appString("\(file) changed meanwhile, so mobclean left it as it was. Try again.")
        case .copyFailed(let e): appString("mobclean couldn’t save a copy of \(file), so it left the file as it was.") + " " + e.onOneLine
        case .writeFailed(let e): appString("\(file) couldn’t be written, and is as it was.") + " " + e.onOneLine
        }
    }

    static func connectTitle(_ plan: AgentConnector.Plan) -> String {
        let name = plan.agent.name
        return switch plan.kind {
        case .add, .nothing: appString("Connect \(name)?")
        case .move: appString("Update \(name)?")
        case .replace: appString("Replace mobclean in \(name)?")
        }
    }

    /// The button under that title.
    static func connectButton(_ plan: AgentConnector.Plan) -> LocalizedStringKey {
        switch plan.kind {
        case .add, .nothing: "Connect"
        case .move: "Update"
        case .replace: "Replace"
        }
    }

    static func cantRead(_ name: String) -> String { appString("\(name)’s settings can’t be read") }

    static func connectText(_ plan: AgentConnector.Plan, file: String) -> String {
        let copy = appString("The rest of the file stays as it is, and a copy is saved first.")
        return switch plan.kind {
        case .add where plan.isNew: appString("mobclean creates \(file) with these lines.")
        case .add: appString("mobclean adds these lines to \(file).") + " " + copy
        case .move: appString("mobclean corrects its own lines in \(file).") + " " + copy
        case .replace: appString("\(file) already has a “mobclean” that starts something else. mobclean puts its lines in place of it.") + " " + copy
        case .nothing: appString("mobclean’s lines are in \(file) already, so the file stays as it is.")
        }
    }

    static func restart(_ agent: SupportedAgent) -> String {
        agent == .claudeDesktop ? appString("Quit Claude Desktop and open it again, so it sees mobclean.")
            : appString("Sessions that are already open see it after a restart.")
    }
}

// MARK: - The sheet

/// Every step of connecting and disconnecting, in one sheet.
struct AgentSettingsSheet: View {
    let connector: AgentConnector

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch connector.step {
            case .connect(let plan): ConnectStep(connector: connector, plan: plan)
            case .cantConnect(let o): ObstacleStep(connector: connector, obstacle: o, isConnecting: true)
            case .connected(let agent): ConnectedStep(connector: connector, agent: agent)
            case .disconnect(let c): DisconnectStep(connector: connector, connection: c)
            case .linesLeft(let o): ObstacleStep(connector: connector, obstacle: o, isConnecting: false)
            case .setUp: SetUpStep(connector: connector)
            case .command(let c): CommandStep(connector: connector, connection: c)
            case .notSaved(let c): NotSavedStep(connector: connector, connection: c)
            case nil: EmptyView()
            }
        }
        .padding(22)
        .frame(width: 500)
    }
}

private struct StepTitle: View {
    let title: String
    var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
            if !text.isEmpty {
                Text(verbatim: text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ConnectStep: View {
    let connector: AgentConnector
    let plan: AgentConnector.Plan

    var body: some View {
        StepTitle(title: AgentSettingsText.connectTitle(plan), text: AgentSettingsText.connectText(plan, file: connector.path(plan.agent)))
            .containerID("agents.sheet.connect")
        if connector.hasNewLines {
            Notice(tint: .orange, symbol: "arrow.triangle.2.circlepath") {
                Text("The file changed while this was open, and nothing was written. Look at the lines again.")
            }
            .containerID("agents.sheet.newLines")
        }
        SettingsLines(lines: plan.lines)
        if plan.kind != .move {
            Card(spacing: 10) {
                AgentAbility(symbol: "checkmark", tint: .green, title: "It can scan and explain",
                             text: "Names, sizes, branches and pull requests.")
                Divider()
                AgentAbility(symbol: "lock", tint: .secondary, title: "It asks before it removes anything",
                             text: "You approve in mobclean. For safe items, you can turn this off later.")
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("What the agent reads can go to the company that runs its model.")
            if other.map({ connector.store.connection($0.id) != nil }) ?? false {
                Text("The Code tab of Claude Desktop reads the settings of both, so it can show mobclean twice.")
            }
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            CancelButton(connector: connector)
            // Taking something out of the user's file isn't one Return away.
            Button(AgentSettingsText.connectButton(plan)) { connector.connect(plan) }
                .keyboardShortcut(plan.kind == .replace ? nil : .defaultAction)
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("agents.sheet.confirm")
        }
        .controlSize(.large)
        // Some agents write their settings all the time: what is shown is what is there.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                connector.lookAgain()
            }
        }
    }

    private var other: SupportedAgent? {
        switch plan.agent {
        case .claudeCode: .claudeDesktop
        case .claudeDesktop: .claudeCode
        default: nil
        }
    }
}

/// Lines of a settings file, with what goes in and out.
private struct SettingsLines: View {
    let lines: [SettingsLine]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: mark(line) + shown(line.text)).foregroundStyle(tint(line))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text(verbatim: spoken(line)))
                }
            }
            .font(.system(size: 11.5, design: .monospaced))
            .textSelection(.enabled)
            .padding(.horizontal, 14).padding(.vertical, 12)
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(red: 0.11, green: 0.114, blue: 0.133), in: .rect(cornerRadius: 14))
        .containerID("agents.sheet.lines")
    }

    private func mark(_ l: SettingsLine) -> String {
        switch l.kind {
        case .same: "  "
        case .added: "+ "
        case .removed: "- "
        }
    }

    private func tint(_ l: SettingsLine) -> Color {
        switch l.kind {
        case .same: Color(white: 0.68)
        case .added: Color(red: 0.55, green: 0.89, blue: 0.61)
        case .removed: Color(red: 1, green: 0.62, blue: 0.6)
        }
    }

    private func spoken(_ l: SettingsLine) -> String {
        let text = l.text.onOneLine
        return switch l.kind {
        case .same: text
        case .added: appString("Added: \(text)")
        case .removed: appString("Removed: \(text)")
        }
    }

    /// With its indentation, and nothing invisible that makes it look like something else.
    private func shown(_ text: String) -> String { String(text.prefix { $0 == " " || $0 == "\t" }) + text.onOneLine }
}

/// The agent's settings can't be edited, before connecting or after disconnecting.
private struct ObstacleStep: View {
    let connector: AgentConnector
    let obstacle: AgentConnector.Obstacle
    let isConnecting: Bool

    var body: some View {
        let agent = obstacle.agent, file = connector.path(agent)
        StepTitle(title: isConnecting ? title(agent) : appString("\(agent.name) is disconnected, but its settings still have mobclean"),
                  text: (isConnecting ? "" : appString("It has no access any more.") + " ") + AgentSettingsText.why(obstacle.problem, file: file))
            .containerID(isConnecting ? "agents.sheet.cantConnect" : "agents.sheet.linesLeft")
        Card {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if let place = AgentSettingsText.place(obstacle.problem) {
                        Text(verbatim: appString("Line \(place.line)"))
                        Text(verbatim: place.text).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: file)
                    }
                }
                Spacer()
                Button("Open File") { open(connector.url(agent)) }
                    .accessibilityIdentifier("agents.sheet.openFile")
            }
        }
        if case .syntax = obstacle.problem {
            Text(verbatim: appString("\(agent.name) may not read this file either until it is fixed."))
                .font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            Spacer()
            if isConnecting { CancelButton(connector: connector) } else {
                Button("Close") { connector.close() }.keyboardShortcut(.cancelAction).buttonStyle(.glass)
                    .accessibilityIdentifier("agents.sheet.close")
            }
            Button("Try Again") { if isConnecting { connector.askToConnect(agent) } else { connector.removeLines(agent) } }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("agents.sheet.tryAgain")
        }
        .controlSize(.large)
    }

    private func title(_ agent: SupportedAgent) -> String {
        switch obstacle.problem {
        case .syntax, .unreadable: AgentSettingsText.cantRead(agent.name)
        default: appString("\(agent.name)’s settings can’t be changed")
        }
    }

    /// The file, or its folder when nothing opens it.
    private func open(_ url: URL) {
        if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

private struct ConnectedStep: View {
    let connector: AgentConnector
    let agent: SupportedAgent

    var body: some View {
        VStack(spacing: 8) {
            Badge(symbol: "checkmark", tint: .green, size: 56).accessibilityHidden(true)
            Text(verbatim: appString("\(agent.name) is connected")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim: AgentSettingsText.restart(agent)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .containerID("agents.sheet.connected")
        Card {
            Text("Try asking").fontWeight(.semibold)
            ForEach([appString("What can I clean on this Mac?"), appString("Remove what finished tasks left behind."),
                     appString("Why is this emulator being kept?")], id: \.self) { text in
                HStack {
                    Text(verbatim: appString("“\(text)”"))
                    Spacer()
                    CopyButton(text: text)
                }
            }
        }
        HStack {
            Spacer()
            Button("Done") { connector.close() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                .accessibilityIdentifier("agents.sheet.done")
        }
        .controlSize(.large)
    }
}

private struct DisconnectStep: View {
    let connector: AgentConnector
    let connection: AgentConnection

    var body: some View {
        let row = connector.rows.first { $0.id == connection.id }
        let file = row?.file
        StepTitle(title: appString("Disconnect \(connection.displayName)?"),
                  text: (row?.status == .linesMissing ? appString("Its settings don’t have mobclean’s lines.")
                      : file.map { appString("mobclean removes its lines from \($0).") } ?? appString("Its settings keep mobclean until you take it out of them."))
                      + " " + appString("Open sessions lose access the next time they use it, and requests waiting for you are canceled. History stays."))
            .containerID("agents.sheet.disconnect")
        HStack {
            Spacer()
            CancelButton(connector: connector)
            Button("Disconnect") { connector.disconnect(connection) }
                .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                .accessibilityIdentifier("agents.sheet.confirm")
        }
        .controlSize(.large)
    }
}

/// mobclean's own list of agents didn't change.
private struct NotSavedStep: View {
    let connector: AgentConnector
    let connection: AgentConnection

    var body: some View {
        let name = connection.displayName
        StepTitle(title: appString("mobclean couldn’t save its list of agents"),
                  text: connector.store.isUnreadable ? appString("The list can’t be read, so no agent has access. Nothing was changed.")
                      : connector.store.connection(connection.id) != nil ? appString("Nothing was changed, and \(name) still has access.")
                      : appString("Nothing was changed, and \(name) has no access."))
            .containerID("agents.sheet.notSaved")
        HStack {
            Spacer()
            Button("Close") { connector.close() }.keyboardShortcut(.cancelAction).buttonStyle(.glassProminent)
        }
        .controlSize(.large)
    }
}

private struct SetUpStep: View {
    let connector: AgentConnector
    @State private var name = ""
    /// Follows the name until the user writes one.
    @State private var ownID: String?

    var body: some View {
        let id = ownID ?? AgentConnector.suggestedID(name)
        let issue = connector.issue(id: id)
        StepTitle(title: appString("Set up another agent"),
                  text: appString("Name it, then add a local server that runs this command to the agent’s MCP settings."))
            .containerID("agents.sheet.setUp")
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("Name in mobclean").accessibilityHidden(true)
                TextField(text: $name, prompt: Text(verbatim: "Grok Build")) { Text("Name in mobclean") }
                    .accessibilityIdentifier("agents.setUp.name")
            }
            GridRow {
                Text("ID").accessibilityHidden(true)
                TextField(text: Binding(get: { id }, set: { if $0 != id { ownID = $0 } }), prompt: Text(verbatim: "grok-build")) { Text("ID") }
                    .accessibilityIdentifier("agents.setUp.id")
            }
        }
        .labelsHidden().textFieldStyle(.roundedBorder)
        if !id.isEmpty, let issue {
            Text(issue == .taken ? "Another agent has this ID." : "Use lowercase letters, digits and single hyphens, up to 64.")
                .font(.caption).foregroundStyle(.orange)
                .accessibilityIdentifier("agents.setUp.issue")
        }
        CommandCard(connector: connector, id: issue == nil ? id : nil)
        Text("Requests show the name you give here. The agent can’t change it.")
            .font(.caption).foregroundStyle(.secondary)
        Text("What the agent reads can go to the company that runs its model.")
            .font(.caption).foregroundStyle(.secondary)
        HStack {
            Spacer()
            CancelButton(connector: connector)
            Button("Connect") { connector.setUp(name: name, id: id) }
                .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                .disabled(issue != nil || name.onOneLine.isEmpty)
                .accessibilityIdentifier("agents.sheet.confirm")
        }
        .controlSize(.large)
    }
}

private struct CommandStep: View {
    let connector: AgentConnector
    let connection: AgentConnection

    var body: some View {
        StepTitle(title: appString("Command for \(connection.displayName)"),
                  text: appString("If mobclean moved, put this command in the agent’s MCP settings again."))
            .containerID("agents.sheet.command")
        CommandCard(connector: connector, id: connection.id)
        HStack {
            Spacer()
            Button("Done") { connector.close() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
        }
        .controlSize(.large)
    }
}

/// What an agent's settings ask for, each with its copy button.
private struct CommandCard: View {
    let connector: AgentConnector
    /// Nil until there is one that works.
    let id: String?

    var body: some View {
        Card {
            CommandLine(title: "Command", text: connector.helper.path, name: "command")
            Divider()
            CommandLine(title: "Arguments", text: id.map { AgentConnector.arguments($0).joined(separator: " ") }, name: "arguments")
            Divider()
            CommandLine(title: "All in one line", text: id.flatMap(connector.commandLine), name: "line")
            Divider()
            LabeledContent("Type") { Text("Local, also called stdio") }
            LabeledContent("Account or key") { Text("None needed") }
        }
    }

    private struct CommandLine: View {
        let title: LocalizedStringKey
        let text: String?
        let name: String

        var body: some View {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(verbatim: text ?? "…").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("agents.command.\(name)")
                }
                Spacer()
                CopyButton(text: text ?? "").disabled(text == nil)
            }
        }
    }
}

private struct CancelButton: View {
    let connector: AgentConnector

    var body: some View {
        Button("Cancel") { connector.close() }.keyboardShortcut(.cancelAction).buttonStyle(.glass)
            .accessibilityIdentifier("agents.sheet.cancel")
    }
}

private struct CopyButton: View {
    let text: String

    var body: some View {
        Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        .controlSize(.small)
        .accessibilityLabel(Text(verbatim: appString("Copy: \(text)")))
    }
}
