import AppKit
import MobcleanKit
import SwiftUI
import Testing
@testable import mobclean

/// Renders screens off-screen into SCREENSHOT_DIR (passed as TEST_RUNNER_SCREENSHOT_DIR).
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] != nil))
struct RenderViews {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] ?? NSTemporaryDirectory())

    func render(_ view: some View, _ name: String, size: CGSize, dark: Bool = false) async throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
    }

    @Test func portuguese() async throws {
        try await AppLocale.$override.withValue("pt-BR") { try await portugueseScreens() }
    }

    func portugueseScreens() async throws {
        let model = PreviewData.model()
        await model.scan()
        model.acknowledgeScan()
        let pt = Locale(identifier: "pt-BR")
        let main = CGSize(width: 1280, height: 820)
        try await render(MainWindow().environment(model).environment(\.locale, pt), "pt-overview", size: main)
        model.section = .worktrees
        model.focused[.worktrees] = "wt-mac-app-sandbox"
        try await render(MainWindow().environment(model).environment(\.locale, pt), "pt-worktrees", size: main)
        try await render(MenuBarPanel().environment(model).environment(\.locale, pt), "pt-menubar", size: CGSize(width: 404, height: 700))
        model.section = .history
        try await render(MainWindow().environment(model).environment(\.locale, pt), "pt-history", size: main)
    }

    @Test func screens() async throws {
        let model = PreviewData.model()
        await model.scan()
        model.acknowledgeScan()
        let main = CGSize(width: 1280, height: 820)
        try await render(MainWindow().environment(model), "overview", size: main)
        model.section = .worktrees
        model.focused[.worktrees] = "wt-mac-app-sandbox"
        try await render(MainWindow().environment(model), "worktrees", size: main)
        try await render(MenuBarPanel().environment(model), "menubar", size: CGSize(width: 404, height: 700))
        model.requestCleanConfirmation(of: model.checkedItems(in: .worktrees) + model.items(in: .worktrees, filter: .review))
        try await render(CleanSheet().environment(model), "sheet", size: CGSize(width: 520, height: 600))
        let empty = PreviewData.model("empty")
        await empty.scan()
        try await render(MainWindow().environment(empty), "empty", size: main)
        let prefs = Preferences(defaults: UserDefaults(suiteName: "render-\(UUID())")!)
        prefs.devicePrefixes = ["BiblePlanner_", "BlitzSplit_"]
        let onboarding = OnboardingModel(preferences: prefs, scanner: model.scanner,
                                         deviceFlow: GitHubDeviceFlow(clientID: "x", http: FixtureHTTPClient(), sleep: { _ in }),
                                         tokens: MemoryTokenStore())
        await onboarding.load()
        let size = CGSize(width: 760, height: 640)
        for step in OnboardingModel.Step.allCases {
            try await render(OnboardingView {}.environment(onboarding), "onboarding-\(step.rawValue)", size: size)
            onboarding.next()
        }
        let problems = PreviewData.model("problems")
        await problems.scan()
        try await render(MainWindow().environment(problems), "problems", size: main)
    }
}
