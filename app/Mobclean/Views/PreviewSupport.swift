#if DEBUG
import MobcleanKit
import SwiftUI

/// A model on one of app/Fixtures, for previews.
@MainActor
enum PreviewData {
    static func model(_ fixture: String = "standard") -> AppModel {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/\(fixture)")
        return AppModel(scanner: FixtureScanner(directory: dir))
    }

    /// Requests of agents on a fixture, taken through the steps of `drive`.
    static func review(_ model: AppModel, _ file: String = "request", withoutAsking: Bool = false, drive: (AgentReview) async -> Void = { _ in }) async -> AgentReview? {
        guard let scanner = model.scanner as? FixtureScanner else { return nil }
        let url = scanner.directory.deletingLastPathComponent().appendingPathComponent("agents/\(file).json")
        let preferences = Preferences(defaults: UserDefaults(suiteName: "preview-\(UUID())")!)
        preferences.agentsRemoveWithoutAsking = withoutAsking
        guard let service = try? AgentService(scanner: scanner, preferences: preferences, requests: url) else { return nil }
        service.start()
        let all = file == "queue" || file == "bring-back" ? 2 : 1
        while service.requests.requests.count < all || service.requests.requests.contains(where: { $0.state == .checking || $0.isWithoutAsking }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let review = AgentReview(requests: service.requests, sleep: { _ in })
        await drive(review)
        return review
    }

    /// Approves what is ticked, as the sheet's button does, and waits for the result.
    static func approve(_ review: AgentReview) async {
        guard let r = review.requests.waiting.first else { return }
        await review.settle(r.id, on: .sheet)
        review.approve(r, items: r.tickedItems, on: .sheet)
        while review.requests.isRemoving { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

/// A screen of an agent's request, once its state is ready.
struct AgentPreview: View {
    var fixture = "standard"
    var file = "request"
    var sheet = false
    var language = "en"
    var withoutAsking = false
    var drive: (AgentReview) async -> Void = { _ in }
    @State private var model: AppModel?
    @State private var review: AgentReview?

    var body: some View {
        VStack {
            if let model, let review {
                Group {
                    if sheet, let id = review.requests.requests.first?.id { AgentSheet(review: review, id: id) } else { MenuBarPanel() }
                }
                .environment(model).environment(review)
                .environment(\.locale, Locale(identifier: language))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task {
            AppLocale.apply(AppLanguage(rawValue: language) ?? .english)
            let m = PreviewData.model(fixture)
            await m.refreshDisk()
            review = await PreviewData.review(m, file, withoutAsking: withoutAsking, drive: drive)
            model = m
        }
    }
}

#Preview("Agent · menu bar", traits: .fixedLayout(width: 404, height: 620)) { AgentPreview() }
#Preview("Agent · list to approve", traits: .fixedLayout(width: 520, height: 680)) { AgentPreview(sheet: true) }
#Preview("Agent · several", traits: .fixedLayout(width: 404, height: 420)) { AgentPreview(file: "queue") }
#Preview("Agent · fetch failed", traits: .fixedLayout(width: 520, height: 720)) { AgentPreview(fixture: "agents-changed", sheet: true, language: "pt-BR") }
#Preview("Agent · one changed", traits: .fixedLayout(width: 520, height: 680)) {
    AgentPreview(fixture: "agents-changed", sheet: true, drive: PreviewData.approve)
}
#Preview("Agent · denied", traits: .fixedLayout(width: 404, height: 260)) {
    AgentPreview(language: "es") { r in r.deny(r.requests.waiting.map(\.id)) }
}
#Preview("Agent · done", traits: .fixedLayout(width: 404, height: 260)) { AgentPreview(drive: PreviewData.approve) }

#Preview("Agent · some went without asking", traits: .fixedLayout(width: 520, height: 520)) {
    AgentPreview(file: "mixed", sheet: true, withoutAsking: true)
}
#Preview("Agent · the rest was denied", traits: .fixedLayout(width: 404, height: 300)) {
    AgentPreview(file: "mixed", language: "pt-BR", withoutAsking: true) { r in r.deny(r.requests.waiting.map(\.id)) }
}
#Preview("Agent · restore", traits: .fixedLayout(width: 520, height: 460)) { AgentPreview(file: "bring-back", sheet: true) }
#Preview("Agent · restored", traits: .fixedLayout(width: 520, height: 320)) {
    AgentPreview(file: "bring-back", sheet: true, language: "pt-BR") { review in
        guard let r = review.requests.requests.first else { return }
        await review.settle(r.id, on: .sheet)
        review.approveBringingBack(r)
        while review.requests.request(r.id)?.isOpen == true { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
#Preview("Agent · to bring back, menu bar", traits: .fixedLayout(width: 404, height: 460)) { AgentPreview(file: "bring-back", language: "es") }
#Preview("Agents · remove without asking?", traits: .fixedLayout(width: 500, height: 420)) { ConfirmWithoutAsking { _ in } }
#Preview("History · by agents", traits: .fixedLayout(width: 1000, height: 700)) {
    let model = PreviewData.model("agents-history")
    HistoryScreen().environment(model).task { await model.refreshDiskAndHistory(); model.historyFilter = .agents }
}

/// Settings > Agents on the fixture's home, or a step of its sheet.
struct AgentSettingsPreview: View {
    var language = "en"
    var drive: ((AgentConnector) -> Void)?
    @State private var service: AgentService?

    var body: some View {
        VStack {
            if let service {
                Group {
                    if drive != nil { AgentSettingsSheet(connector: service.connector) } else { AgentsForm(agents: service) }
                }
                .environment(Preferences(defaults: UserDefaults(suiteName: "preview-\(UUID())")!))
                .environment(\.notifications, FixtureNotifications(.denied))
                .environment(\.locale, Locale(identifier: language))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task {
            AppLocale.apply(AppLanguage(rawValue: language) ?? .english)
            guard let scanner = PreviewData.model().scanner as? FixtureScanner else { return }
            let home = scanner.directory.deletingLastPathComponent().appendingPathComponent("agents-home")
            let new = try? AgentService(scanner: scanner, preferences: Preferences(defaults: UserDefaults(suiteName: "preview-\(UUID())")!), requests: nil, home: home)
            new?.connector.refresh()
            if let new { drive?(new.connector) }
            service = new
        }
    }
}

private extension AgentConnector {
    func connectNow(_ agent: SupportedAgent) {
        askToConnect(agent)
        if case .connect(let plan) = step { connect(plan) }
    }
}

#Preview("Agents · settings", traits: .fixedLayout(width: 620, height: 960)) { AgentSettingsPreview() }
#Preview("Agents · settings, pt", traits: .fixedLayout(width: 620, height: 640)) { AgentSettingsPreview(language: "pt-BR") }
#Preview("Agents · connect", traits: .fixedLayout(width: 500, height: 520)) { AgentSettingsPreview { $0.askToConnect(.claudeCode) } }
#Preview("Agents · update", traits: .fixedLayout(width: 500, height: 380)) { AgentSettingsPreview(language: "es") { $0.askToConnect(.codex) } }
#Preview("Agents · damaged", traits: .fixedLayout(width: 500, height: 300)) { AgentSettingsPreview { $0.askToConnect(.antigravity) } }
#Preview("Agents · connected", traits: .fixedLayout(width: 500, height: 420)) { AgentSettingsPreview(language: "pt-BR") { $0.connectNow(.claudeCode) } }
#Preview("Agents · disconnect", traits: .fixedLayout(width: 500, height: 200)) { AgentSettingsPreview { $0.askToDisconnect(.init(id: "codex", name: "Codex")) } }
#Preview("Agents · by hand", traits: .fixedLayout(width: 500, height: 560)) { AgentSettingsPreview { $0.askToSetUp() } }

#Preview("Main · worktrees", traits: .fixedLayout(width: 1280, height: 820)) {
    let model = PreviewData.model()
    MainWindow().environment(model)
        .task { await model.scan(); model.section = .worktrees }
}

#Preview("Main · overview", traits: .fixedLayout(width: 1280, height: 820)) {
    let model = PreviewData.model()
    MainWindow().environment(model).task { await model.scan() }
}

#Preview("Main · empty", traits: .fixedLayout(width: 1280, height: 820)) {
    let model = PreviewData.model("empty")
    MainWindow().environment(model).task { await model.scan() }
}

#Preview("Clean sheet", traits: .fixedLayout(width: 560, height: 620)) {
    let model = PreviewData.model()
    CleanSheet().environment(model)
        .task {
            await model.scan()
            model.requestCleanConfirmation(of: model.checkedItems(in: .worktrees) + model.items(in: .worktrees, filter: .review).prefix(1))
        }
}

#Preview("Menu bar", traits: .fixedLayout(width: 400, height: 700)) {
    let model = PreviewData.model()
    MenuBarPanel().environment(model).task { await model.scan(); model.acknowledgeScan() }
}
#endif
