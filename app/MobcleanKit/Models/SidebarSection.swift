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

    /// Where a CLI category is listed. The category values are fixed by the JSON
    /// contract (docs/cli-json.md). "Old toolchain versions" is split by what it is:
    /// older copies of Xcode go to Xcode, unused system images to the emulators, the
    /// rest (Gradle, Android Studio) to Gradle & Android Studio.
    public init(category: String, path: String = "") {
        switch category {
        case "Git worktrees", "Leftover worktree folders", Self.branchCategory: self = .worktrees
        case "Android emulators": self = .android
        case "iOS simulators": self = .ios
        case "Xcode DerivedData", "Xcode leftovers": self = .xcode
        case "Old toolchain versions":
            if (path as NSString).lastPathComponent.hasPrefix("Xcode") {
                self = .xcode
            } else if path.contains("/system-images/") {
                self = .android
            } else {
                self = .gradle
            }
        // A category of a newer CLI: listed with agent data rather than hidden.
        default: self = .agent
        }
    }

    /// Branches with no worktree. The app has no screens for them yet, and they are
    /// deleted only one by one, so scans and the history leave them out.
    static let branchCategory = "Git branches"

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
