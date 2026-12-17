import MobcleanKit
import SwiftUI

/// The main window: categories in a sidebar, their items in a list.
struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.section) {
                Label("Overview", systemImage: SidebarSection.overview.symbol)
                    .tag(SidebarSection.overview)
                    .accessibilityIdentifier("sidebar.overview")
                Section("Agent tasks") {
                    ForEach(SidebarSection.categories.filter { $0.group == .agentTasks }) { sidebarRow($0) }
                }
                Section("Toolchains") {
                    ForEach(SidebarSection.categories.filter { $0.group == .toolchains }) { sidebarRow($0) }
                }
                Label("History", systemImage: SidebarSection.history.symbol)
                    .tag(SidebarSection.history)
                    .accessibilityIdentifier("sidebar.history")
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 240)
        } detail: {
            detail
                .toolbar {
                    ToolbarItem {
                        Button {
                            model.startScan()
                        } label: {
                            Label("Scan", systemImage: "arrow.clockwise")
                        }
                        .disabled(model.isScanning || model.isCleaning)
                        .accessibilityIdentifier("toolbar.scan")
                    }
                }
        }
        .task {
            if case .idle = model.scanState { model.startScan() }
        }
    }

    private func sidebarRow(_ section: SidebarSection) -> some View {
        Label { section.title } icon: { Image(systemName: section.symbol) }
            .badge(model.items(in: section).count)
            .tag(section)
            .accessibilityIdentifier("sidebar.\(section.rawValue)")
    }

    @ViewBuilder private var detail: some View {
        switch model.scanState {
        case .idle, .scanning:
            ProgressView("Scanning…")
                .accessibilityIdentifier("main.scanning")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message, _):
            ContentUnavailableView("The scan failed", systemImage: "exclamationmark.triangle", description: Text(message))
                .accessibilityIdentifier("main.scanFailed")
        case .finished:
            if SidebarSection.categories.contains(model.section) {
                CategoryList(section: model.section)
            } else {
                ContentUnavailableView { Label { model.section.title } icon: { Image(systemName: model.section.symbol) } }
            }
        }
    }
}

/// The items of one category.
struct CategoryList: View {
    @Environment(AppModel.self) private var model
    let section: SidebarSection

    var body: some View {
        List(model.items(in: section)) { item in
            HStack(spacing: 12) {
                Toggle(isOn: Binding(get: { model.isChecked(item) }, set: { model.setChecked(item, $0) })) {
                    EmptyView()
                }
                .labelsHidden()
                .disabled(!item.isSelectable)
                .accessibilityLabel("Select \(item.name)")
                .accessibilityIdentifier("check.\(item.id)")
                VerdictPill(verdict: item.verdict)
                VStack(alignment: .leading) {
                    Text(item.name).fontWeight(.semibold)
                    Text(item.reason).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(ByteFormat.string(item.bytes)).monospacedDigit().fontWeight(.semibold)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("row.\(item.id)")
        }
        .navigationTitle(Text(section.titleResource))
    }
}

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
        case .android: "Android emulators"
        case .ios: "iOS simulators"
        case .xcode: "Xcode"
        case .gradle: "Gradle & Android Studio"
        case .agent: "Agent data"
        case .history: "History"
        }
    }
}
