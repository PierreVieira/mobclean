import AppKit
import Testing
@testable import mobclean

@Suite("App delegate")
@MainActor
struct AppDelegateTests {
    /// Asked directly: with more than one `Window` scene SwiftUI keeps the app running
    /// anyway, so the e2e test alone can't tell whether the delegate is there.
    @Test func closingTheLastWindowDoesNotQuit() {
        #expect(!AppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }
}
