import Foundation

/// A section of the main window's sidebar. Categories of the CLI are grouped the
/// way the user thinks of them: by agent task and by toolchain.
public enum SidebarSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case overview
    case worktrees
    case android
    case ios
    case xcode
    case gradle
    case agent
    case history

    public var id: String { rawValue }

    /// The sections that list items, in sidebar order.
    public static let categories: [SidebarSection] = [.worktrees, .android, .ios, .xcode, .gradle, .agent]

    /// The heading a category section sits under in the sidebar.
    public enum Group: Sendable { case agentTasks, toolchains }

    public var group: Group? {
        switch self {
        case .worktrees, .android, .ios: .agentTasks
        case .xcode, .gradle, .agent: .toolchains
        case .overview, .history: nil
        }
    }

    /// Where a CLI category is listed. Older copies of Xcode are toolchain items in
    /// the CLI, and Xcode items in the app.
    public init(category: String, name: String = "") {
        switch category {
        case "Git worktrees", "Leftover worktree folders": self = .worktrees
        case "Android emulators": self = .android
        case "iOS simulators": self = .ios
        case "Xcode DerivedData", "Xcode leftovers": self = .xcode
        case "Old toolchain versions":
            self = name.hasPrefix("Xcode") ? .xcode : .gradle
        default: self = .agent
        }
    }

    /// SF Symbol of the section.
    public var symbol: String {
        switch self {
        case .overview: "chart.pie"
        case .worktrees: "arrow.triangle.branch"
        case .android: "candybarphone"
        case .ios: "iphone"
        case .xcode: "hammer"
        case .gradle: "shippingbox"
        case .agent: "sparkles"
        case .history: "clock.arrow.circlepath"
        }
    }
}
