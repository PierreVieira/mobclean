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
                    Text("Step \(currentIndex + 1) of \(steps.count) · \(progress?.message ?? "")")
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
            if let p = progress, p.removeBytes != nil || p.reviewBytes != nil {
                HStack(spacing: 12) {
                    SoFar(title: "Safe to remove so far", bytes: p.removeBytes ?? 0, tint: .accentColor)
                    SoFar(title: "For your review so far", bytes: p.reviewBytes ?? 0, tint: .orange)
                }
            }
            Text("You can close this window: the scan keeps going in the menu bar.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 560)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerID("main.scanning")
        .navigationTitle("Scanning")
    }

    private struct SoFar: View {
        let title: LocalizedStringKey
        let bytes: Int64
        let tint: Color

        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Bytes(bytes).font(.title2.bold()).foregroundStyle(tint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        }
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
                        Text(problem.message).font(.headline)
                        Text(problem.impact == .notChecked ? "NOT CHECKED" : "MORE TO REVIEW")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(problem.impact == .notChecked ? .red : .orange)
                    }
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

    var body: some View {
        ContentUnavailableView {
            Label("The scan couldn’t finish", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
            Text("Nothing was changed on your Mac.")
        } actions: {
            Button("Try Again") { model.startScan() }.buttonStyle(.glassProminent)
            Button("Scan Without Updating") { model.startScan(noFetch: true) }.buttonStyle(.glass)
        }
        .containerID("main.scanFailed")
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
                Text("m").font(.system(size: size * 0.62, weight: .heavy, design: .rounded)).foregroundStyle(.white)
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
