import MobcleanKit
import SwiftUI

@main
struct MobcleanApp: App {
    @State private var model = AppModel(scanner: ScannerFactory.make())

    var body: some Scene {
        Window("mobclean", id: WindowID.main) {
            MainWindow()
                .environment(model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1280, height: 820)

        MenuBarExtra {
            MenuBarPanel()
                .environment(model)
        } label: {
            Image(systemName: "bubbles.and.sparkles")
                .accessibilityLabel("mobclean")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

enum WindowID {
    static let main = "main"
}
