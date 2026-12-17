import MobcleanKit
import SwiftUI

/// Settings. Its panes come in their own change; this is the frame.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                Form {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
                .formStyle(.grouped)
            }
        }
        .frame(width: 560, height: 360)
    }
}
