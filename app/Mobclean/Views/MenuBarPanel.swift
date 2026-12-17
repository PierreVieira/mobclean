import MobcleanKit
import SwiftUI

/// The menu bar panel. Its states come in their own change; this is the frame.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("mobclean").font(.headline)
            if let report = model.report {
                let totals = report.totals()
                Text("\(ByteFormat.string(totals.remove)) safe to remove")
                    .accessibilityIdentifier("menubar.summary")
            }
            HStack {
                Button("Scan") { model.startScan() }
                    .disabled(model.isScanning || model.isCleaning)
                Spacer()
                Button("Open mobclean") {
                    openWindow(id: WindowID.main)
                    NSApp.activate()
                }
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}
