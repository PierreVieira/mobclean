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
            try await render(OnboardingView {}.environment(onboarding).environment(LegalModel(scanner: model.scanner)), "onboarding-\(step.rawValue)", size: size)
            onboarding.next()
        }
        let problems = PreviewData.model("problems")
        await problems.scan()
        try await render(MainWindow().environment(problems), "problems", size: main)
    }

    /// The twelve screens of the design canvas's page for branches.
    @Test func branches() async throws {
        for language in ["en", "pt-BR", "es"] {
            try await AppLocale.$override.withValue(language) { try await branchScreens(language) }
        }
    }

    func branchScreens(_ language: String) async throws {
        let locale = Locale(identifier: language)
        let main = CGSize(width: 1280, height: 820), sheet = CGSize(width: 520, height: 620)
        func shot(_ view: some View, _ name: String, _ size: CGSize) async throws {
            try await render(view.environment(\.locale, locale), "branches-\(language)-\(name)", size: size)
        }
        func padded(_ view: some View) -> some View {
            VStack(alignment: .leading, spacing: 14) { view }.padding(22).frame(maxHeight: .infinity, alignment: .top)
        }
        let prefs = Preferences(defaults: UserDefaults(suiteName: "render-\(UUID())")!)
        let model = AppModel(scanner: PreviewData.model("branches").scanner, preferences: prefs)
        await model.scan()
        model.acknowledgeScan()
        try await shot(MainWindow().environment(model), "overview", main)
        model.section = .branches
        try await shot(MainWindow().environment(model), "list", main)
        model.focused[.branches] = "br-web-wasm"
        try await shot(MainWindow().environment(model), "list-review", main)
        let picked = model.checkedItems(in: .branches) + model.items(in: .branches).filter { $0.id == "br-web-wasm" }
        model.requestCleanConfirmation(of: picked)
        try await shot(CleanSheet().environment(model), "sheet", sheet)
        model.closeCleanSheet()
        await model.clean(picked)
        try await shot(CleanSheet().environment(model), "done", sheet)
        model.closeCleanSheet()
        let deleted = try #require(model.history.first { $0.itemID == "br-web-wasm" })
        model.section = .history
        try await shot(MainWindow().environment(model), "history", main)
        try await shot(padded(ConfirmRestoreBranch(record: deleted)).environment(model), "restore", sheet)
        let taken = RestoreFailure(ScannerError.restoreRefused(code: "branch_exists", message: "", existing: ExistingBranch(branch: "spike/web-wasm", head: "b62fa90")), path: nil)
        try await shot(padded(RestoreBranchFailed(record: deleted, failure: taken)).environment(model), "name", sheet)
        try await shot(padded(ConfirmDeleteCopies(records: model.historyGroups[0].savedCopies)).environment(model), "copies", sheet)
        await model.restore(deleted)
        try await shot(MainWindow().environment(model), "restored", main)

        let skipped = PreviewData.model("branches-skipped")
        await skipped.scan()
        await skipped.clean(skipped.checkedItems(in: .branches) + skipped.items(in: .branches).filter { $0.id == "br-web-wasm" })
        try await shot(CleanSheet().environment(skipped), "skipped", sheet)
        for fixture in ["branches-no-github", "branches-none"] {
            let m = PreviewData.model(fixture)
            await m.scan()
            m.section = .branches
            try await shot(MainWindow().environment(m), fixture, main)
        }
        prefs.projectFolders = ["~/StudioProjects"]
        let onboarding = OnboardingModel(preferences: prefs, scanner: model.scanner,
                                         deviceFlow: GitHubDeviceFlow(clientID: "x", http: FixtureHTTPClient(), sleep: { _ in }),
                                         tokens: MemoryTokenStore())
        await onboarding.load()
        try await shot(ProjectsPane().environment(prefs).environment(onboarding), "settings", CGSize(width: 620, height: 800))
        try await shot(AlwaysKeepEditor(prefs: prefs) {}, "always-keep", CGSize(width: 460, height: 400))
    }
}
