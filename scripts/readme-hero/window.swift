// Prints the id of the main window of a process, for `screencapture -l`.
import CoreGraphics
import Foundation

let pid = Int32(CommandLine.arguments[1])
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
// Layer 0: a window, not the menu bar's icon.
for window in windows where window["kCGWindowOwnerPID"] as? Int32 == pid && window["kCGWindowLayer"] as? Int == 0 {
    print(window["kCGWindowNumber"] ?? "")
    break
}
