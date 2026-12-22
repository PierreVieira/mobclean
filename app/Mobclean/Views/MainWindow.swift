import MobcleanKit
import SwiftUI

/// The main window: categories, Overview and History in a sidebar; the clean
/// sheet over it.
struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(AgentReview.self) private var review: AgentReview?
    /// Installs the update What's New is about; nil when updates aren't on.
    var updaterInstall: (() -> Void)? = nil

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 300)
        } detail: {
            NavigationStack {
                Detail()
            }
        }
        .sheet(isPresented: Binding(get: { model.showsCleanSheet }, set: { if !$0 { model.closeCleanSheet() } })) {
            CleanSheet()
        }
        // What's New waits for the other sheets, and only Later puts it away: hiding it
        // for a clean sheet keeps the notes.
        .sheet(item: Binding(get: { model.showsCleanSheet || model.historyAction != .idle || review?.reviewing != nil ? nil : model.whatsNew.map(WhatsNewItem.init) },
                             set: { _ in })) { item in
            WhatsNewSheet(notes: item.notes, install: updaterInstall)
        }
    }
}

/// What the detail column shows, by the scan's state and the section.
private struct Detail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.isScanning {
                ScanningScreen()
            } else if case .failed(let message, let log) = model.scanState, model.report == nil {
                ScanFailedScreen(message: message, log: log)
            } else if model.report == nil {
                NotScannedYet()
            } else if !model.openProblems.isEmpty, model.section == .overview {
                // The problems come first on the overview; the sidebar's sections stay reachable.
                ScanIssuesScreen(problems: model.openProblems)
            } else {
                VStack(spacing: 0) {
                    if case .failed(let message, let log) = model.scanState {
                        RescanFailedBanner(message: message, log: log)
                    }
                    switch model.section {
                case .overview:
                    if model.report?.isClean == true { EmptyScreen() } else { OverviewScreen() }
                case .history: HistoryScreen()
                case .branches: BranchScreen()
                case .agent where model.items(in: .agent).isEmpty: NothingLeftByAgents()
                default: CategoryScreen(section: model.section)
                    }
                }
            }
        }
        .navigationDestination(for: KeptWhyRoute.self) { _ in KeptWhyScreen() }
    }
}

struct KeptWhyRoute: Hashable {}

/// No scan in this launch yet: background scans keep their pace, and the user can
/// scan now.
private struct NotScannedYet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Not scanned yet", systemImage: "magnifyingglass")
        } description: {
            Text("A scan only reads; nothing is removed until you confirm.")
        } actions: {
            Button("Scan now") { model.startScan() }.buttonStyle(.glassProminent)
                .accessibilityIdentifier("main.scanNow")
        }
    }
}

private struct WhatsNewItem: Identifiable {
    var id: String { notes.version }
    let notes: ReleaseNotes
}

// MARK: - Sidebar

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { Optional(model.section) }, set: { if let s = $0 { model.section = s } })) {
                Label { Text("Overview") } icon: { Image(systemName: SidebarSection.overview.symbol) }
                    .tag(SidebarSection.overview)
                    .accessibilityIdentifier("sidebar.overview")
                Section("Agent tasks") {
                    ForEach(SidebarSection.categories.filter { $0.group == .agentTasks && ($0 != .branches || model.findsBranches) }) { SidebarRow(section: $0) }
                }
                Section("Toolchains") {
                    ForEach(SidebarSection.categories.filter { $0.group == .toolchains }) { SidebarRow(section: $0) }
                }
                Section {
                    Label { Text("History") } icon: { Image(systemName: SidebarSection.history.symbol) }
                        .tag(SidebarSection.history)
                        .accessibilityIdentifier("sidebar.history")
                    // Not a tag: it opens the Settings window and leaves the selection as it is.
                    // In front, even when Settings is already open behind this window.
                    Button { NSApp.activate(); openSettings() } label: {
                        Label { Text("Settings") } icon: { Image(systemName: "gearshape") }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sidebar.settings")
                }
            }
            AgentSidebarCard().padding([.horizontal, .top], 12)
            if let disk = model.disk {
                DiskCard(disk: disk).padding(12)
            }
        }
    }
}

private struct SidebarRow: View {
    @Environment(AppModel.self) private var model
    let section: SidebarSection

    var body: some View {
        HStack {
            Label { section.title } icon: { icon }
            Spacer()
            if let badge = problemBadge {
                Text(badge.text).font(.caption2.weight(.bold)).foregroundStyle(badge.color)
                    .accessibilityIdentifier("badge.\(section.rawValue)")
            }
            if model.isScanning {
                if status == .running { Text("…").foregroundStyle(.secondary) }
            } else {
                Text("\(model.items(in: section).count)").foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .foregroundStyle(model.isScanning && status == .waiting ? .secondary : .primary)
        .tag(section)
        .containerID("sidebar.\(section.rawValue)")
    }

    private var status: StepStatus {
        if model.scanSectionsReached.last == section { return .running }
        return model.scanSectionsReached.contains(section) ? .done : .waiting
    }

    @ViewBuilder private var icon: some View {
        if model.isScanning {
            switch status {
            case .running: ProgressView().controlSize(.small)
            case .done: Image(systemName: "checkmark.circle").foregroundStyle(.green)
            default: Image(systemName: "circle.dashed")
            }
        } else {
            SectionIcon(section: section)
        }
    }

    private var problemBadge: (text: LocalizedStringKey, color: Color)? {
        let problems = model.problems(in: section)
        if problems.contains(where: { $0.impact == .notChecked }) { return ("NOT CHECKED", .red) }
        return problems.isEmpty ? nil : ("PARTLY", .orange)
    }
}

/// The last scan failed but older results are shown: say so, and how to go on.
struct RescanFailedBanner: View {
    @Environment(AppModel.self) private var model
    let message: String
    let log: String
    @State private var showsLog = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("The last scan couldn’t finish: \(message)").fontWeight(.semibold)
                Text("These are the results before it. Cleaning waits for a fresh scan.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !log.isEmpty { Button("Show Log…") { showsLog = true } }
            if !model.scanFailedForMissingCLI { Button("Scan Without Updating") { model.startScan(noFetch: true) } }
            Button("Try Again") { model.startScan() }.buttonStyle(.glassProminent)
        }
        .buttonStyle(.glass)
        .padding(12)
        .background(.orange.opacity(0.12))
        .containerID("main.rescanFailed")
        .sheet(isPresented: $showsLog) { LogSheet(text: log) }
    }
}

struct DiskCard: View {
    let disk: DiskSpace

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(disk.name).fontWeight(.semibold)
                Spacer()
                Text("\(ByteFormat.whole(disk.free)) free").foregroundStyle(.secondary)
            }
            .font(.caption)
            ProgressView(value: disk.usedFraction).tint(.secondary)
                .accessibilityLabel(Text("Disk \(Int((disk.usedFraction * 100).rounded()))% used"))
        }
        .padding(12)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12))
    }
}

// MARK: - Shared pieces

struct VerdictPill: View {
    let verdict: Verdict

    var body: some View {
        Text(verdict.label)
            .font(.caption2.weight(.bold))
            .frame(width: 66)
            .padding(.vertical, 3)
            .background(verdict.tint.opacity(0.16), in: .rect(cornerRadius: 8))
            .foregroundStyle(verdict.tint)
    }
}

extension Verdict {
    var label: LocalizedStringKey {
        switch self {
        case .remove: "REMOVE"
        case .review: "REVIEW"
        case .keep: "KEEP"
        }
    }

    var tint: Color {
        switch self {
        case .remove: .accentColor
        case .review: .orange
        case .keep: .gray
        }
    }
}

extension SidebarSection {
    var title: Text { Text(titleResource) }

    var titleResource: LocalizedStringResource {
        switch self {
        case .overview: "Overview"
        case .worktrees: "Git worktrees"
        case .branches: "Git branches"
        case .android: "Android emulators"
        case .ios: "iOS simulators"
        case .xcode: "Xcode"
        case .gradle: "Gradle & Android Studio"
        case .caches: "Build caches"
        case .agent: "Agent data"
        case .history: "History"
        }
    }
}

extension View {
    /// Names a group of views for UI tests without renaming the controls inside it:
    /// an identifier set on a plain container is copied to each of its children.
    func containerID(_ id: String) -> some View {
        accessibilityElement(children: .contain).accessibilityIdentifier(id)
    }
}

/// A string of the app, in the language picked in Settings, which can change while
/// the app runs.
func appString(_ value: String.LocalizationValue) -> String {
    localizedString(value, in: .main)
}

/// A plain string resource (a key, no interpolation, the main table) in the language
/// picked in Settings: what SidebarSection's titles are.
func appString(resource: LocalizedStringResource) -> String {
    localizedString(String.LocalizationValue(resource.key), in: .main)
}
