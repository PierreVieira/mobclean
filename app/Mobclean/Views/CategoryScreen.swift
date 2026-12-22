import AppKit
import MobcleanKit
import SwiftUI

/// One category: its items with a verdict filter and checkboxes, and the picked
/// item's details beside them.
struct CategoryScreen: View {
    @Environment(AppModel.self) private var model
    let section: SidebarSection
    @State private var filter: Verdict?

    var body: some View {
        let items = model.items(in: section, filter: filter)
        let picked = model.checkedItems(in: section)
        VStack(spacing: 0) {
            header(picked: picked)
            Divider()
            HStack(spacing: 0) {
                Group {
                    if items.isEmpty {
                        ContentUnavailableView {
                            Text(filter.map { "No \($0.filterName) items here." } ?? "Nothing here.")
                        }
                    } else {
                        List(items) { item in ItemRow(item: item, section: section) }
                            .listStyle(.inset)
                    }
                }
                .frame(minWidth: 380, maxWidth: .infinity)
                Divider()
                if let focused = model.focusedItem(in: section, filter: filter) {
                    ItemDetailPane(item: focused).frame(width: 340)
                }
            }
        }
        .navigationTitle(Text(section.titleResource))
        .onChange(of: section) { filter = nil }
    }

    private func header(picked: [Item]) -> some View {
        let totals = model.report?.totals(in: section) ?? (remove: 0, review: 0)
        let count = model.items(in: section).count
        let bytes = picked.reduce(0) { $0 + $1.bytes }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                section.title.font(.title3.bold())
                Text("\(count) items · \(ByteFormat.string(totals.remove)) safe, \(ByteFormat.string(totals.review)) for review")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VerdictFilter(filter: $filter)
            Button { model.startScan() } label: { Label("Scan", systemImage: "arrow.clockwise") }
                .buttonStyle(.glass)
                .disabled(model.isScanning || model.isCleaning)
            Button { model.requestCleanConfirmation(of: picked) } label: {
                Text(picked.isEmpty ? "Nothing selected" : "Clean \(picked.count) items · \(ByteFormat.string(bytes))…")
            }
            .buttonStyle(.glassProminent)
            .disabled(picked.isEmpty || !model.canClean)
            .accessibilityIdentifier("category.clean")
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }
}

struct VerdictFilter: View {
    @Binding var filter: Verdict?

    var body: some View {
        Picker("Filter by verdict", selection: $filter) {
            Text("All").tag(Verdict?.none)
            Text("Remove").tag(Verdict?.some(.remove))
            Text("Review").tag(Verdict?.some(.review))
            Text("Keep").tag(Verdict?.some(.keep))
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("category.filter")
    }
}

/// Ticks an item for cleaning; a lock on one that is kept.
struct ItemCheckbox: View {
    @Environment(AppModel.self) private var model
    let item: Item

    var body: some View {
        if item.isSelectable {
            Toggle(isOn: Binding(get: { model.isChecked(item) }, set: { model.setChecked(item, $0) })) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel(Text("Select \(item.name)"))
                .accessibilityIdentifier("check.\(item.id)")
        } else {
            Image(systemName: "lock").frame(width: 16).accessibilityLabel(Text("Kept"))
        }
    }
}

private struct ItemRow: View {
    @Environment(AppModel.self) private var model
    let item: Item
    let section: SidebarSection

    var body: some View {
        HStack(spacing: 12) {
            ItemCheckbox(item: item)
            Button {
                model.focused[section] = item.id
            } label: {
                HStack(spacing: 12) {
                    VerdictPill(verdict: item.verdict)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).fontWeight(.semibold).lineLimit(1)
                        Text(ReasonText.short(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Bytes(item.bytes).fontWeight(.semibold)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("row.\(item.id)")
        }
        .padding(.vertical, 6)
        .opacity(item.verdict == .keep ? 0.72 : 1)
        .listRowBackground(model.focused[section] == item.id ? Color.accentColor.opacity(0.13) : Color.clear)
    }
}

/// The picked item: why its verdict, what to know before removing it, its facts and
/// the items of the same task.
struct ItemDetailPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let item: Item

    var body: some View {
        let facts = item.facts
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    kicker.font(.caption.weight(.bold)).foregroundStyle(item.verdict.tint)
                    Text(item.name).font(.title3.bold()).textSelection(.enabled)
                    Text(item.path).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Text(ReasonText.why(item)).factCard()
                    .accessibilityIdentifier("detail.why")
                if let warning = ReasonText.warning(item) {
                    (Text("Before you remove it: ").bold().foregroundStyle(.orange) + Text(warning))
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.15), in: .rect(cornerRadius: 14))
                        .accessibilityIdentifier("detail.warning")
                }
                FactGrid(rows: factRows(facts))
                let linked = model.linkedItems(of: item)
                if !linked.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Goes with this task").font(.caption.weight(.semibold))
                        VStack(spacing: 0) {
                            ForEach(linked) { l in
                                HStack {
                                    Text(l.name).lineLimit(1)
                                    Spacer()
                                    Bytes(l.bytes).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                if l.id != linked.last?.id { Divider() }
                            }
                        }
                        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
                    }
                }
                HStack {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                    }
                    if let url = facts.pr?.url {
                        Button("Open PR") { openURL(url) }
                    }
                    if item.isSelectable && model.isChecked(item) {
                        Button("Keep it") { model.setChecked(item, false) }
                            .accessibilityIdentifier("detail.keep")
                    }
                }
                .buttonStyle(.glass)
            }
            .padding(20)
        }
    }

    private var kicker: Text {
        switch item.verdict {
        case .keep: Text("KEEP · \(ReasonText.short(item))")
        case .remove: Text("REMOVE · frees \(ByteFormat.string(item.bytes))")
        case .review: Text("REVIEW · frees \(ByteFormat.string(item.bytes))")
        }
    }

    private func factRows(_ f: ItemDetails) -> [(LocalizedStringKey, String)] {
        var rows: [(LocalizedStringKey, String)] = []
        let locale = AppLocale.current
        if let pr = f.pr {
            rows.append(("Pull request", prText(pr)))
        }
        if let b = f.branch { rows.append(("Branch", b)) }
        if let n = f.commitsAhead { rows.append(("Commits", appString("\(n) beyond the default branch"))) }
        if let n = f.commitsAfterMerge, n > 0 { rows.append(("After the merge", appString("\(n) commits, not pushed"))) }
        else if let n = f.unpushed, n > 0, f.pr?.state != "MERGED" { rows.append(("Unpushed", appString("\(n) commits"))) }
        if let n = f.uncommitted { rows.append(("Uncommitted", n == 0 ? appString("None") : appString("\(n) files"))) }
        if let d = f.lastActive { rows.append(("Last active", d.formatted(.relative(presentation: .named).locale(locale)))) }
        if let d = f.lastUsed { rows.append(("Last used", d.formatted(.relative(presentation: .named).locale(locale)))) }
        if let v = f.version { rows.append(("Version", v)) }
        if let p = f.project { rows.append(("Project", p)) }
        rows.append(("Size", ByteFormat.string(item.bytes)))
        return rows
    }
}

/// Facts in two columns, each under its name.
struct FactGrid: View {
    let rows: [(LocalizedStringKey, String)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                  alignment: .leading, spacing: 10) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.0).foregroundStyle(.secondary)
                    Text(row.1)
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// "#998 · merged Dec 12".
func prText(_ pr: ItemDetails.PullRequest) -> String {
    var text = "#\(pr.number)"
    switch pr.state {
    case "OPEN": text += " · " + appString("open")
    case "MERGED": text += " · " + appString("merged")
    case "CLOSED": text += " · " + appString("closed")
    default: break
    }
    if let merged = pr.mergedAt { text += " " + merged.formatted(.dateTime.month(.abbreviated).day().locale(AppLocale.current)) }
    return text
}

extension Verdict {
    var filterName: String {
        switch self {
        case .remove: appString("Remove")
        case .review: appString("Review")
        case .keep: appString("Keep")
        }
    }
}

/// What the app says about a decision, by its stable reason code; the CLI's
/// English text when the code is new to this app.
enum ReasonText {
    /// The one-line reason in the list, in the user's language, by code and details;
    /// the CLI's English text for a code this app doesn't know.
    static func short(_ item: Item) -> String {
        let f = item.facts
        let pr = f.pr.map { "#\($0.number)" } ?? ""
        switch item.reasonCode {
        case "pr_merged" where f.pr != nil: return appString("PR \(pr) merged")
        case "pr_open" where f.pr != nil: return appString("PR \(pr) open")
        case "pr_closed" where f.pr != nil: return appString("PR \(pr) closed without merging")
        case "commits_after_merge" where f.pr != nil:
            return appString("PR \(pr) merged, but \(f.commitsAfterMerge ?? 0) commits were made after it")
        case "commits_after_merge": return appString("\(f.commitsAfterMerge ?? 0) commits made after the merge")
        case "unpushed_commits": return appString("\(f.unpushed ?? 0) unpushed commits, no PR")
        case "uncommitted_changes": return appString("Uncommitted changes")
        case "pushed_no_pr": return appString("Pushed, but no PR")
        case "no_commits_idle": return appString("No commits beyond the default branch, idle")
        case "no_commits_active": return appString("No commits yet, worked on lately")
        case "worktree_gone": return appString("Its folder is already gone")
        case "in_use": return appString("In use by a process")
        case "locked": return appString("Locked")
        case "task_pr_merged" where f.pr != nil: return appString("Its task’s PR \(pr) merged")
        case "task_pr_open" where f.pr != nil: return appString("Its task’s PR \(pr) is open")
        case "task_open": return appString("Its task’s worktree is still there")
        case "device_running": return appString("Running now")
        case "no_task": return appString("Not tied to a task")
        case "recreated": return appString("You recreated it")
        case "idle_simulator": return appString("Not used for a long time")
        case "used_recently": return appString("Used lately")
        case "project_gone": return appString("Its project is gone")
        case "project_exists": return appString("Its project still exists")
        case "archive_old": return appString("Older than 90 days")
        case "gradle_unused":
            return f.version.map { appString("No project on this Mac uses \($0)") } ?? appString("No project on this Mac uses it")
        case "gradle_running": return appString("A Gradle process of it is running")
        case "image_unused": return appString("No emulator uses it")
        case "older_app_copy": return appString("An older copy of an app you have")
        case "studio_old_settings": return appString("Settings of a version you upgraded from")
        case "tasks_off": return appString("Tying devices to tasks is off")
        case "task_gone": return appString("Nothing is left of its task")
        case "task_pr_closed" where f.pr != nil: return appString("Its task’s PR \(pr) was closed")
        case "task_done": return appString("Its task’s worktree goes in this clean")
        case "task_branch": return appString("Its task’s branch still exists")
        case "task_unknown": return appString("Its task has no worktree and no PR")
        case "restored": return appString("You restored it")
        case "leftover_empty": return appString("An empty folder git no longer tracks")
        case "leftover_files": return appString("A folder with files that isn’t a worktree")
        case "git_unreadable": return appString("git couldn’t count its changes")
        case "simulator_unavailable": return appString("Unavailable: its runtime isn’t installed")
        case "idle_no_record": return appString("Holds data, with no record of its last use")
        case "never_booted": return appString("Never booted")
        case "idle_check_off", "no_usage_info", "last_use_unreadable": return appString("Its last use isn’t known")
        case "runtime_unused": return appString("No simulator uses this runtime")
        case "devicesupport_old": return appString("An older system of this device model")
        case "app_running": return appString("It is running")
        case "studio_old_caches": return appString("Caches of a version you upgraded from")
        case "studio_old_logs": return appString("Logs of a version you upgraded from")
        case "gradle_recent_run": return appString("No known project uses it, but it ran lately")
        case "gradle_processes_unknown": return appString("No known project uses it; processes couldn’t be read")
        case "agent_recording": return appString("Browser recordings of an agent")
        case "agent_backup": return appString("An old backup of an agent")
        case "cache_in_use": return appString("Something is using it")
        case "cache_processes_unknown": return appString("Processes couldn’t be read")
        case "gradle_build_cache": return appString("Gradle’s build cache")
        case "gradle_version_cache": return appString("Caches of a Gradle version")
        case "gradle_dependencies": return appString("Dependencies Gradle downloaded")
        case "gradle_jdks": return appString("JDKs Gradle downloaded")
        case "konan_toolchain": return appString("A Kotlin/Native compiler")
        case "konan_dependencies": return appString("Tools Kotlin/Native downloaded")
        case "deriveddata_live": return appString("Build output of a project")
        case "deriveddata_shared": return appString("A cache all Xcode projects share")
        case "devicesupport_newest": return appString("Symbols of a device’s system")
        case "ide_cache": return appString("Indexes and caches of an IDE")
        case "go_build_cache": return appString("Go’s build cache")
        case "npm_cache": return appString("Packages npm downloaded")
        case "playwright_browser": return appString("A browser Playwright downloaded")
        case "swiftpm_cache": return appString("Swift packages downloaded")
        default: return item.reason.prefix(1).uppercased() + item.reason.dropFirst()
        }
    }

    static func why(_ item: Item) -> String {
        let f = item.facts
        switch item.reasonCode {
        case "pr_merged":
            return appString("Its pull request merged, so every commit is already in the default branch. The branch is deleted with it.")
        case "no_commits_idle":
            return appString("It has no commits beyond the default branch and nobody worked in it lately.")
        case "worktree_gone":
            return appString("Its folder is already gone; only git’s record of it is left.")
        case "commits_after_merge":
            return appString("Its pull request merged, but commits were made after it and never pushed.")
        case "unpushed_commits":
            return appString("It has commits on no remote, and no pull request.")
        case "uncommitted_changes":
            return appString("It would go, but it has uncommitted changes.")
        case "pr_open":
            return appString("Its pull request is still open.")
        case "task_pr_merged", "task_done", "task_pr_closed", "task_gone":
            return appString("It was made for a task that is done: its worktree goes too. A new task makes its own device.")
        case "no_task":
            return appString("Not tied to a task: an emulator you made yourself.")
        case "device_running":
            return appString("It is running now.")
        case "idle_simulator":
            return appString("Not tied to a task, and nobody booted it for a long time.")
        case "project_gone":
            if let p = f.project { return appString("Its project, \(p), no longer exists. Xcode rebuilds DerivedData when needed.") }
            return appString("Its project no longer exists. Xcode rebuilds DerivedData when needed.")
        case "cache_in_use": return appString("Its tool, or a program that runs from it, is still running, so it is kept. Quit it and scan again; ./gradlew --stop ends a Gradle daemon.")
        case "cache_processes_unknown": return appString("The running processes couldn’t be listed, so check nothing is using it.")
        case "gradle_build_cache": return appString("Gradle’s build cache. The next builds are slower without it.")
        case "gradle_version_cache": return appString("Caches of a Gradle version. The next build with it is slow.")
        case "gradle_dependencies": return appString("Dependencies Gradle downloaded. It downloads them again; one since deleted from its repository does not come back.")
        case "gradle_jdks": return appString("JDKs Gradle downloaded. It downloads them again when a build asks for one.")
        case "konan_toolchain": return appString("A Kotlin/Native compiler and its caches. A project of that version downloads it again.")
        case "konan_dependencies": return appString("LLVM and other tools Kotlin/Native downloaded. The next native build downloads them again.")
        case "deriveddata_live": return appString("Build output of a project that still exists. Xcode builds and indexes it again.")
        case "deriveddata_shared": return appString("A cache all Xcode projects share. The next builds are slower without it.")
        case "devicesupport_newest": return appString("Symbols of a device’s system. Xcode copies them again when the device connects.")
        case "ide_cache": return appString("Indexes and caches of an IDE. It indexes again; its local history is kept.")
        case "go_build_cache": return appString("Go’s build cache. The next builds are slower without it.")
        case "npm_cache": return appString("Packages npm and npx downloaded. They are downloaded again when needed.")
        case "playwright_browser": return appString("A browser Playwright downloaded. Run playwright install to get it back.")
        case "swiftpm_cache": return appString("Swift packages downloaded. The next build downloads them again.")
        case "archive_old":
            return appString("An archive over 90 days old. It holds that build’s dSYMs.")
        case "gradle_unused":
            return appString("No Gradle project on this Mac uses this version. If one ever does, Gradle downloads it again.")
        case "image_unused":
            return appString("No emulator uses this system image.")
        case "older_app_copy":
            return appString("An older copy of an app you have a newer one of.")
        case "studio_old_settings":
            return appString("Settings and plugins of an Android Studio version you upgraded from; they were copied into the newer one.")
        default:
            let verdictWhy: String = switch item.verdict {
            case .remove: appString("Safe to remove: everything in it is merged, pushed or rebuilt on demand.")
            case .review: appString("It may hold something you want, so it is only removed if you tick it.")
            case .keep: appString("In use or still needed, so mobclean never removes it.")
            }
            return item.reason.prefix(1).uppercased() + item.reason.dropFirst() + ". " + verdictWhy
        }
    }

    /// What may be lost by removing a REVIEW item, when the app knows.
    static func warning(_ item: Item) -> String? {
        guard item.verdict == .review else { return nil }
        switch item.reasonCode {
        case "archive_old":
            return appString("it holds the only dSYMs of that build. Without them, its crashes can’t be symbolicated.")
        case "idle_simulator", "idle_no_record", "simulator_unavailable":
            return appString("its installed apps and their data go with it.")
        case "studio_old_settings":
            return appString("this is the old copy of settings that were carried into the newer version.")
        default: break
        }
        guard let w = item.unsavedWork else { return nil }
        if w.unpushed > 0 {
            return appString("its \(w.unpushed) commits were never pushed. The branch stays, and uncommitted work is saved to refs/mobclean first.")
        }
        return appString("its uncommitted changes are saved under refs/mobclean first.")
    }
}
