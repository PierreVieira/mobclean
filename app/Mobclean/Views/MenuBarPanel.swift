import MobcleanKit
import SwiftUI

/// The menu bar panel: one layout per state of `MenuBarState`.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(AgentReview.self) private var review: AgentReview?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var shownLog: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let review, review.panel != .own {
                AgentPanel(review: review)
            } else {
                ownContent
            }
            if let review, !review.notInPanel.isEmpty { OtherRequestsRow(review: review) }
        }
        .padding(16)
        .frame(width: 372)
        // "Scan complete" is shown once; the next time the panel opens it shows the results.
        .onAppear { review?.panelOpened() }
        .onDisappear {
            model.acknowledgeScan()
            review?.panelClosed()
        }
        .environment(\.openMain, OpenMainAction { section in
            if let section { model.section = section }
            model.acknowledgeScan()
            bringToFront { openWindow(id: WindowID.main) }
        })
        .environment(\.showSettings, ShowSettingsAction { bringToFront { openSettings() } })
        .sheet(item: Binding(get: { shownLog.map(LogText.init) }, set: { shownLog = $0?.text })) { log in
            LogSheet(text: log.text)
        }
    }

    /// The user's own scans and cleans.
    @ViewBuilder private var ownContent: some View {
        switch model.menuBarState {
        case .firstScan: FirstScanContent()
        case .scanning: ScanningContent()
        case .scanFailed(let message, let log, let last): ScanFailedContent(message: message, log: log, last: last, showLog: { shownLog = $0 })
        case .scanComplete: ScanCompleteContent()
        case .normal: NormalContent()
        case .nothingToClean: NothingToCleanContent()
        case .cleaning(let p): CleaningContent(progress: p)
        case .cleaned(let s): CleanedContent(summary: s)
        case .cleanNeedsAttention(let s): CleanAttentionContent(summary: s, showLog: { shownLog = $0 })
        }
    }

    /// Opens a window in front of every other app's. The panel doesn't activate mobclean,
    /// so it's done here, and first: the window is then ordered front in an active app.
    private func bringToFront(_ open: () -> Void) {
        NSApp.activate()
        open()
    }
}

// MARK: - States

private struct FirstScanContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DiskHeader()
        Text("mobclean hasn’t scanned this Mac yet. A scan only reads; nothing is removed until you confirm.")
            .font(.callout).foregroundStyle(.secondary)
        Footer(scanTitle: "Scan now")
    }
}

private struct NormalContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let summary = model.summary
        let ready = model.safeItems
        let readyBytes = ready.reduce(0) { $0 + $1.bytes }
        DiskHeader()
        if !ready.isEmpty {
            Card {
                HStack(alignment: .firstTextBaseline) {
                    Text("Ready to clean").fontWeight(.semibold)
                    Spacer()
                    Bytes(readyBytes).font(.title3.bold()).foregroundStyle(Color.accentColor)
                }
                Text("\(ready.count) items in \(sectionList(SidebarSection.categories.filter { s in ready.contains { $0.section == s } })). Nothing here holds unsaved work.")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    model.startClean(ready)
                } label: {
                    Text("Clean \(ByteFormat.string(readyBytes))").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(!model.canClean)
                .accessibilityIdentifier("menubar.clean")
            }
        }
        if let summary, summary.reviewCount > 0 { ReviewLink(summary: summary) }
        if let summary { WhereTheSpaceIs(summary: summary) }
        Footer(scanTitle: "Scan now")
    }
}

private struct ScanningContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let progress: ScanProgress? = if case .scanning(let p) = model.scanState { p } else { nil }
        HStack(spacing: 14) {
            Ring(fraction: progress?.fraction ?? 0, label: progress?.fraction.map { "\(Int($0 * 100))%" })
            VStack(alignment: .leading, spacing: 2) {
                Text("Scanning…").font(.title3.bold())
                Group {
                    if let step = progress?.step { step.title } else { Text("Getting started") }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("Cancel") { model.cancelScan() }
                .buttonStyle(.glass)
                .accessibilityIdentifier("menubar.cancelScan")
        }
        StepList(steps: model.scanSteps) { step in
            switch step.status {
            case .running where step.total > 0: Text("\(step.done) of \(step.total)")
            default: EmptyView()
            }
        }
        Button {} label: { Text("Clean when the scan finishes").frame(maxWidth: .infinity) }
            .buttonStyle(.glass).controlSize(.large).disabled(true)
        Text("Only reading. You’ll get a notification when it’s done.")
            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        Footer(scanTitle: nil)
            .containerID("menubar.scanning")
    }
}

private struct ScanCompleteContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openMain) private var openMain

    var body: some View {
        let summary = model.summary
        let ready = model.safeItems
        let readyBytes = ready.reduce(0) { $0 + $1.bytes }
        HStack(spacing: 14) {
            Badge(symbol: "checkmark", tint: .green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Scan complete").font(.title3.bold())
                Text(completeSubtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
        .containerID("menubar.scanComplete")
        if let summary {
            Card {
                HStack(alignment: .firstTextBaseline) {
                    Text("Safe to clean").fontWeight(.semibold)
                    Spacer()
                    Bytes(readyBytes).font(.title2.bold()).foregroundStyle(Color.accentColor)
                }
                Text(foundText(summary)).font(.caption).foregroundStyle(.secondary)
                if !ready.isEmpty {
                    Button {
                        model.requestCleanConfirmation(of: ready)
                        openMain(nil)
                    } label: {
                        Text("Clean \(ByteFormat.string(readyBytes))…").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent).controlSize(.large)
                    .accessibilityIdentifier("menubar.cleanConfirm")
                    if let disk = model.disk {
                        Text("Free space after: about \(ByteFormat.whole(disk.free + readyBytes))")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
            }
            if summary.reviewCount > 0 { ReviewLink(summary: summary) }
            FoundTable(summary: summary)
        }
        Footer(scanTitle: "Scan again")
    }

    private var completeSubtitle: String {
        var parts: [String] = []
        if let d = model.lastScanDuration { parts.append(appString("Took \(Int(d.components.seconds)) s")) }
        if let disk = model.disk { parts.append(appString("\(ByteFormat.whole(disk.free)) free now")) }
        return parts.joined(separator: " · ")
    }

    private func foundText(_ s: ReportSummary) -> String {
        var text = appString("\(s.removeCount) items: \(sectionList(s.removeSections)).")
        if let change = model.removeChangeSinceLastScan, change != 0 {
            text += " " + (change > 0
                ? appString("\(ByteFormat.string(change)) more than the last scan.")
                : appString("\(ByteFormat.string(-change)) less than the last scan."))
        }
        return text
    }
}

private struct NothingToCleanContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DiskHeader()
        Card(alignment: .center) {
            Badge(symbol: "checkmark", tint: .green, size: 40)
            Text("Nothing to clean").font(.headline)
            Text("Finished tasks and old toolchains are all gone. \(model.summary?.keepCount ?? 0) items in use are kept.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .containerID("menubar.nothingToClean")
        if model.freedWithMobclean > 0 {
            HStack {
                Text("Freed with mobclean")
                Spacer()
                Bytes(model.freedWithMobclean).fontWeight(.bold).foregroundStyle(Color.accentColor)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        Footer(scanTitle: "Scan now")
    }
}

private struct ScanFailedContent: View {
    @Environment(AppModel.self) private var model
    let message: String
    let log: String
    let last: ScanReport?
    let showLog: (String) -> Void

    var body: some View {
        HStack(spacing: 14) {
            Badge(symbol: "exclamationmark.triangle", tint: .red)
            VStack(alignment: .leading, spacing: 2) {
                Text("The scan couldn’t finish").font(.title3.bold())
                Text("Nothing was changed on your Mac.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .containerID("menubar.scanFailed")
        Card {
            Text(message).fontWeight(.semibold)
            HStack {
                if !model.scanFailedForMissingCLI {
                    Button { model.startScan(noFetch: true) } label: { Text("Scan Without Updating").frame(maxWidth: .infinity) }
                        .buttonStyle(.glassProminent)
                }
                Button("Try Again") { model.startScan() }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("menubar.tryAgain")
            }
            if !model.scanFailedForMissingCLI {
                Text("Without updating, merged branches may look unmerged and wait for your review.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if let last {
            Card(spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Last results").fontWeight(.semibold)
                    Spacer()
                    Text(last.finishedAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Safe to clean").foregroundStyle(.secondary)
                    Spacer()
                    Bytes(ReportSummary(last).removeBytes).fontWeight(.bold).foregroundStyle(Color.accentColor)
                }
                Text("Shown for reference. Cleaning waits for a fresh scan, so nothing is removed on old information.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if !log.isEmpty {
            Button("Show Scan Log…") { showLog(log) }
                .buttonStyle(.link).frame(maxWidth: .infinity)
        }
        Footer(scanTitle: nil)
    }
}

private struct CleaningContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openMain) private var openMain
    let progress: CleanProgress

    var body: some View {
        HStack(spacing: 14) {
            Ring(fraction: Double(progress.doneCount) / Double(max(1, progress.items.count)),
                 label: "\(progress.doneCount)/\(progress.items.count)")
            VStack(alignment: .leading, spacing: 2) {
                Text(progress.stopRequested ? "Stopping…" : "Cleaning…").font(.title3.bold())
                if let current = progress.current {
                    Text("Removing \(current.name) · \(ByteFormat.string(current.bytes))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .containerID("menubar.cleaning")
        Card(spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Freed so far").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Bytes(progress.freed).font(.title2.bold()).foregroundStyle(Color.accentColor)
            }
            ProgressView(value: progress.fraction)
            HStack {
                Text("of \(ByteFormat.string(progress.bytesToFree))")
                Spacer()
                if let before = progress.freeBefore, let after = progress.freeAfter {
                    Text("Free space \(ByteFormat.whole(before)) → about \(ByteFormat.whole(after))")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        StepList(steps: progress.steps) { step in
            if step.status == .running {
                Text("\(step.done + 1) of \(step.total)")
            } else {
                Bytes(step.bytes)
            }
        }
        Text("Only the items you confirmed. Uncommitted work is backed up first.")
            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        Divider()
        HStack {
            Button { model.showsCleanSheet = true; openMain(nil) } label: { Text("Show Details").frame(maxWidth: .infinity) }
                .buttonStyle(.glass)
            Button("Stop After This Item") { model.stopCleanAfterCurrentItem() }
                .buttonStyle(.glass)
                .disabled(progress.stopRequested)
                .accessibilityIdentifier("menubar.stopClean")
        }
    }
}

private struct CleanedContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openMain) private var openMain
    let summary: CleanSummary

    var body: some View {
        FreedHeader(summary: summary)
            .containerID("menubar.cleaned")
        ForEach(summary.skippedItems, id: \.item.id) { skipped in
            Notice(tint: .orange, symbol: "exclamationmark.circle") {
                Text("\(skipped.item.name) (\(ByteFormat.string(skipped.item.bytes))) was left alone: \(skipped.reason). It’ll be offered again in the next scan.")
            }
        }
        if summary.stopped {
            Notice(tint: .orange, symbol: "pause.circle") {
                Text("Stopped. \(summary.notTried.count) items were not tried; they’re still selected.")
            }
        }
        StepList(steps: summary.steps) { step in
            if step.status == .kept { Text("kept") } else { Bytes(step.freed) }
        }
        if let s = model.summary, s.reviewCount > 0 {
            Button { openMain(nil) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(s.reviewCount) items still need your review · \(ByteFormat.string(s.reviewBytes))").fontWeight(.semibold)
                        Text("They are never removed unless you tick them.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .padding(12)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
            }
            .buttonStyle(.plain)
        }
        Divider()
        HStack {
            Button { openMain(.history); model.dismissClean() } label: { Text("See History").frame(maxWidth: .infinity) }
                .buttonStyle(.glass)
            Button { model.dismissClean() } label: { Text("Done").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("menubar.done")
        }
    }
}

private struct CleanAttentionContent: View {
    @Environment(AppModel.self) private var model
    let summary: CleanSummary
    let showLog: (String) -> Void

    var body: some View {
        FreedHeader(summary: summary)
            .containerID("menubar.cleanNeedsAttention")
        if let error = summary.error {
            Notice(tint: .red, symbol: "xmark.circle") { Text(error) }
        }
        ForEach(summary.failedItems, id: \.item.id) { failed in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "xmark.circle").foregroundStyle(.red)
                    Text("\(failed.item.name) wasn’t removed").fontWeight(.semibold)
                    Spacer()
                    Bytes(failed.item.bytes).foregroundStyle(.secondary)
                }
                Text(failed.error).font(.caption).foregroundStyle(.secondary)
                Text("It was left as it was.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(.red.opacity(0.1), in: .rect(cornerRadius: 16))
        }
        StepList(steps: summary.steps) { step in
            if step.status == .partlyFailed {
                Text("\(ByteFormat.string(step.freed)) of \(ByteFormat.string(step.bytes))")
            } else if step.status == .kept {
                Text("kept")
            } else {
                Bytes(step.freed)
            }
        }
        Divider()
        HStack {
            Button {
                showLog(summary.logText)
            } label: { Text("Show Log…").frame(maxWidth: .infinity) }
                .buttonStyle(.glass)
            Button { model.dismissClean() } label: { Text("Done").frame(maxWidth: .infinity) }
                .buttonStyle(.glass)
                .accessibilityIdentifier("menubar.done")
        }
    }
}

// MARK: - Pieces

private struct DiskHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            Ring(fraction: model.disk?.usedFraction ?? 0, label: nil)
            VStack(alignment: .leading, spacing: 2) {
                if let disk = model.disk {
                    Text("\(ByteFormat.whole(disk.free)) free").font(.title2.bold())
                        .accessibilityIdentifier("menubar.free")
                    HStack(spacing: 0) {
                        Text("\(disk.name) · \(Int((disk.usedFraction * 100).rounded()))% used")
                        if let at = model.report?.finishedAt {
                            Text(" · scanned ") + Text(at, format: .relative(presentation: .named))
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("mobclean").font(.title2.bold())
                }
            }
        }
    }
}

private struct FreedHeader: View {
    let summary: CleanSummary

    var body: some View {
        HStack(spacing: 14) {
            Badge(symbol: "checkmark", tint: .green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Freed \(ByteFormat.string(summary.result.freedBytes))").font(.title3.bold())
                Group {
                    if summary.result.freeBefore > 0, summary.result.freeAfter > 0 {
                        Text("Free space \(ByteFormat.whole(summary.result.freeBefore)) → \(ByteFormat.whole(summary.result.freeAfter)) · \(summary.removedCount) of \(summary.items.count) removed")
                    } else {
                        Text("\(summary.removedCount) of \(summary.items.count) removed")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

private struct ReviewLink: View {
    @Environment(\.openMain) private var openMain
    let summary: ReportSummary

    var body: some View {
        Button { openMain(summary.reviewSections.first) } label: {
            HStack(spacing: 12) {
                VerdictPill(verdict: .review)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(summary.reviewCount) items need you · \(ByteFormat.string(summary.reviewBytes))").fontWeight(.semibold)
                    Text(sectionList(summary.reviewSections)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
            }
            .padding(12)
            .contentShape(.rect)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("menubar.review")
    }
}

private struct WhereTheSpaceIs: View {
    let summary: ReportSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Where the space is").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 6)
            ForEach(Array(summary.bySize.prefix(4))) { s in
                HStack {
                    s.section.title
                    Spacer()
                    Bytes(s.all).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                Divider()
            }
        }
    }
}

private struct FoundTable: View {
    let summary: ReportSummary

    var body: some View {
        Grid(alignment: .leading, verticalSpacing: 6) {
            GridRow {
                Text("What it found")
                Text("Safe").gridColumnAlignment(.trailing)
                Text("Review").gridColumnAlignment(.trailing)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(summary.sections) { s in
                Divider()
                GridRow {
                    s.section.title
                    Bytes(s.remove).fontWeight(s.remove > 0 ? .semibold : .regular)
                        .foregroundStyle(s.remove > 0 ? Color.accentColor : .secondary)
                    Bytes(s.review).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct StepList<Trailing: View>: View {
    let steps: [SectionStep]
    @ViewBuilder let trailing: (SectionStep) -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                HStack(spacing: 10) {
                    StepIcon(status: step.status)
                    step.section.title
                    Spacer()
                    trailing(step).foregroundStyle(.secondary).monospacedDigit()
                }
                .fontWeight(step.status == .running ? .semibold : .regular)
                .foregroundStyle(step.status == .waiting ? .secondary : .primary)
                .padding(.horizontal, 14).padding(.vertical, 9)
                if index < steps.count - 1 { Divider() }
            }
        }
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
    }
}

private struct StepIcon: View {
    let status: StepStatus

    var body: some View {
        switch status {
        case .done: Image(systemName: "checkmark.circle").foregroundStyle(.green).accessibilityLabel("Done")
        case .running: ProgressView().controlSize(.mini).accessibilityLabel("In progress")
        case .waiting: Image(systemName: "circle.dashed").foregroundStyle(.secondary).accessibilityLabel("Waiting")
        case .partlyFailed: Image(systemName: "exclamationmark.circle").foregroundStyle(.red).accessibilityLabel("Partly failed")
        case .kept: Image(systemName: "minus.circle").foregroundStyle(.orange).accessibilityLabel("Kept")
        }
    }
}

private struct Footer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openMain) private var openMain
    @Environment(\.showSettings) private var showSettings
    /// The scan button's title, or nil for none.
    let scanTitle: LocalizedStringKey?

    var body: some View {
        Divider()
        HStack(spacing: 8) {
            Button { openMain(nil) } label: { Text("Open mobclean").frame(maxWidth: .infinity) }
                .buttonStyle(.glass)
                .accessibilityIdentifier("menubar.open")
            if let scanTitle {
                Button(scanTitle) { model.startScan() }
                    .buttonStyle(.glass)
                    .disabled(model.isScanning || model.isCleaning)
                    .accessibilityIdentifier("menubar.scan")
            }
            // Not a SettingsLink: it can leave an open Settings behind other windows.
            Button { showSettings() } label: { Image(systemName: "gearshape") }
                .buttonStyle(.glass)
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("menubar.settings")
        }
    }
}

struct Card<Content: View>: View {
    var alignment: HorizontalAlignment = .leading
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: alignment, spacing: spacing) { content }
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
            .padding(14)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
    }
}

struct Notice<Content: View>: View {
    let tint: Color
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(tint)
            content.font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(tint.opacity(0.14), in: .rect(cornerRadius: 16))
    }
}

struct Ring: View {
    let fraction: Double
    let label: String?
    var lineWidth: CGFloat = 7
    var diameter: CGFloat = 50

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: lineWidth)
            Circle().trim(from: 0, to: fraction)
                .stroke(.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if let label { Text(label).font(.caption.bold()).monospacedDigit() }
        }
        .frame(width: diameter, height: diameter)
        .padding(lineWidth / 2 + 0.5)
        .animation(.default, value: fraction)
    }
}

struct Badge: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 58

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.15), in: .circle)
    }
}

struct Bytes: View {
    let value: Int64
    init(_ value: Int64) { self.value = value }
    var body: some View { Text(ByteFormat.string(value)).monospacedDigit() }
}

private struct LogText: Identifiable {
    var id: String { text }
    let text: String
}

struct LogSheet: View {
    @Environment(\.dismiss) private var dismiss
    let text: String

    var body: some View {
        VStack(alignment: .trailing) {
            ScrollView {
                Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding()
        .frame(width: 520, height: 320)
    }
}

/// Sections named in a sentence: "Git worktrees, Xcode and Gradle & Android Studio".
@MainActor
func sectionList(_ sections: [SidebarSection]) -> String {
    sections.map { appString(resource: $0.titleResource) }.formatted(.list(type: .and).locale(AppLocale.current))
}

/// Opens Settings in front of every other window.
struct ShowSettingsAction {
    let action: @MainActor () -> Void
    @MainActor func callAsFunction() { action() }
}

/// Opens the main window, on a section when given.
struct OpenMainAction {
    let run: @MainActor (SidebarSection?) -> Void
    init(_ run: @escaping @MainActor (SidebarSection?) -> Void) { self.run = run }
    @MainActor func callAsFunction(_ section: SidebarSection?) { run(section) }
}

extension EnvironmentValues {
    @Entry var openMain = OpenMainAction { _ in }
    @Entry var showSettings = ShowSettingsAction {}
}
