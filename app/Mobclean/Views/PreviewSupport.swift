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
}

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
