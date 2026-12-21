import AppKit
import MobcleanKit
import SwiftUI

/// "Scanning your Mac": the steps of the scan and what it found so far.
struct ScanningScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let progress: ScanProgress? = if case .scanning(let p) = model.scanState { p } else { nil }
        let steps = model.scanStepStatuses
        let currentIndex = steps.firstIndex { $0.status == .running }
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                AppMark(size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Scanning your Mac").font(.title.bold())
                    Text("Only reading. Nothing is removed until you confirm.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { model.cancelScan() }.buttonStyle(.glass)
                    .accessibilityIdentifier("scanning.cancel")
            }
            VStack(alignment: .leading, spacing: 6) {
                if let currentIndex {
                    (Text("Step \(currentIndex + 1) of \(steps.count)") + Text(progress?.repo.map { " · \(($0 as NSString).lastPathComponent)" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ProgressView(value: Double((currentIndex ?? 0)) / Double(steps.count))
            }
            VStack(spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                    HStack(spacing: 12) {
                        switch s.status {
                        case .done: Image(systemName: "checkmark.circle").foregroundStyle(.green)
                        case .running: ProgressView().controlSize(.small)
                        default: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                        }
                        s.step.title
                        Spacer()
                        if s.status == .running, let p = progress, let done = p.done, let total = p.total {
                            Text("\(done) of \(total)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .fontWeight(s.status == .running ? .semibold : .regular)
                    .foregroundStyle(s.status == .waiting ? .secondary : .primary)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    if i < steps.count - 1 { Divider() }
                }
            }
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
            Text("You can close this window: the scan keeps going in the menu bar.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 560)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerID("main.scanning")
        .navigationTitle("Scanning")
    }
}

extension ScanStep {
    var title: Text {
        switch self {
        case .fetch: Text("Fetching repositories")
        case .pullRequests: Text("Reading pull requests on GitHub")
        case .worktrees: Text("Checking worktrees and task emulators")
        case .simulators: Text("Listing simulators and runtimes")
        case .xcode: Text("Looking at Xcode: DerivedData, DeviceSupport, archives")
        case .gradle: Text("Finding Gradle projects with Spotlight")
        case .sizes: Text("Measuring real sizes (APFS clones counted once)")
        }
    }
}

/// "The scan finished, with N problems": what it couldn't check, and the way out.
struct ScanIssuesScreen: View {
    @Environment(AppModel.self) private var model
    let problems: [ScanProblem]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("The scan finished, with \(problems.count) problems").font(.title.bold())
                        Text("What it could check is ready to use. Where it couldn’t be sure, it chose to keep things, never to remove them.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Scan Again") { model.startScan() }.buttonStyle(.glass)
                    Button("See Results") { model.dismissProblems() }.buttonStyle(.glassProminent)
                        .accessibilityIdentifier("issues.seeResults")
                }
                .containerID("main.scanIssues")
                ForEach(Array(problems.enumerated()), id: \.offset) { _, p in
                    ProblemCard(problem: p)
                }
            }
            .padding(28)
        }
        .navigationTitle("Scan")
    }

    private struct ProblemCard: View {
        @Environment(AppModel.self) private var model
        let problem: ScanProblem

        var body: some View {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: problem.impact == .notChecked ? "xmark.circle" : "exclamationmark.triangle")
                    .font(.title3)
                    .foregroundStyle(problem.impact == .notChecked ? .red : .orange)
                    .frame(width: 34, height: 34)
                    .background((problem.impact == .notChecked ? Color.red : .orange).opacity(0.14), in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        problem.title.font(.headline)
                        Text(problem.impact == .notChecked ? "NOT CHECKED" : "MORE TO REVIEW")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(problem.impact == .notChecked ? .red : .orange)
                    }
                    Text(problem.message).foregroundStyle(.secondary)
                    if let path = problem.path {
                        Text(path).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    HStack {
                        if let command = problem.command {
                            Text(command).font(.system(.caption, design: .monospaced)).padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8)).textSelection(.enabled)
                            Button("Copy Command") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(command, forType: .string)
                            }
                        }
                        Button("Try Again") { model.startScan() }
                        // It comes back with every scan, and a new scan won't fix it: set it
                        // aside for good (Settings > Advanced lists it, to stop ignoring).
                        if problem.canBeIgnored {
                            Button("Ignore") { model.ignore(problem) }
                                .accessibilityIdentifier("issues.ignore.\(problem.ignoreKey)")
                        }
                    }
                    .buttonStyle(.glass)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.separator))
        }
    }
}

/// The first scan failed: nothing to show yet.
struct ScanFailedScreen: View {
    @Environment(AppModel.self) private var model
    let message: String
    let log: String
    @State private var showsLog = false

    var body: some View {
        ContentUnavailableView {
            Label("The scan couldn’t finish", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
            Text("Nothing was changed on your Mac.")
        } actions: {
            Button("Try Again") { model.startScan() }.buttonStyle(.glassProminent)
            if !model.scanFailedForMissingCLI {
                Button("Scan Without Updating") { model.startScan(noFetch: true) }.buttonStyle(.glass)
            }
            if !log.isEmpty {
                Button("Show Scan Log…") { showsLog = true }.buttonStyle(.link)
            }
        }
        .containerID("main.scanFailed")
        .sheet(isPresented: $showsLog) { LogSheet(text: log) }
    }
}

extension ScanProblem {
    /// A short title by code; the CLI's message stays below it.
    var title: Text {
        switch code {
        case "fetch_timeout": Text("A repository took too long to update")
        case "fetch_failed": Text("A repository couldn’t be updated")
        case "gh_missing": Text("The GitHub CLI isn’t installed")
        case "gh_unavailable": Text("GitHub couldn’t be reached")
        case "branches_failed": Text("A repository’s branches couldn’t be listed")
        case "simctl_failed": Text("iOS simulators weren’t checked")
        case "spotlight_off": Text("Spotlight is off for this disk")
        case "history_unreadable": Text("The history couldn’t be read")
        default: Text(message)
        }
    }
}

/// The app's mark: a lowercase m with bubbles on the brand gradient.
struct AppMark: View {
    var size: CGFloat = 56

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27)
            .fill(LinearGradient(colors: [Color(red: 0.40, green: 0.91, blue: 0.98), Color(red: 0.05, green: 0.65, blue: 0.91),
                                          Color(red: 0.01, green: 0.41, blue: 0.63)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                Text(verbatim: "m").font(.system(size: size * 0.62, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                    .offset(y: -size * 0.04)
            }
            .overlay(alignment: .topTrailing) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 1.5).frame(width: size * 0.18).offset(x: -size * 0.1, y: size * 0.1)
                    Circle().stroke(.white, lineWidth: 1.2).frame(width: size * 0.1).offset(x: -size * 0.02, y: size * 0.3)
                }
            }
            .accessibilityHidden(true)
    }
}

/// The mark in one colour, for the menu bar: the m and its bubbles. While mobclean works
/// they are cut out of a filled tile, which shows at menu bar size.
struct AppGlyph: View {
    var busy = false

    var body: some View {
        if busy {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                mark.scaleEffect(0.82).blendMode(.destinationOut)
            }
            .compositingGroup()
            .frame(width: 19, height: 16)
        } else {
            mark.frame(width: 19, height: 16)
        }
    }

    private var mark: some View {
        ZStack {
            Text(verbatim: "m").font(.system(size: 15, weight: .heavy, design: .rounded))
                .offset(x: -2.5, y: 1)
            bubble(diameter: 5.5).offset(x: 6, y: -4.5)
            bubble(diameter: 3.5).offset(x: 7.5, y: 1)
        }
    }

    private func bubble(diameter: CGFloat) -> some View {
        Circle().strokeBorder(lineWidth: 1).frame(width: diameter, height: diameter)
    }

    /// Rendered once each: the menu bar label's body runs on every change of the disk or a scan.
    @MainActor static let idleImage = NSImage.template(AppGlyph())
    @MainActor static let busyImage = NSImage.template(AppGlyph(busy: true))
}

extension NSImage {
    /// A view as a template image, which the menu bar tints: its labels draw images, not views.
    @MainActor
    static func template(_ view: some View) -> NSImage {
        let renderer = ImageRenderer(content: view.foregroundStyle(.black).tint(.black))
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
}
