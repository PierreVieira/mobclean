import Foundation

/// A section of the main window's sidebar. Categories of the CLI are grouped the
/// way the user thinks of them: by agent task and by toolchain.
public enum SidebarSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case overview
    case worktrees
    case branches
    case android
    case ios
    case xcode
    case gradle
    case caches
    case agent
    case history

    public var id: String { rawValue }

    /// The sections that list items, in sidebar order.
    public static let categories: [SidebarSection] = [.worktrees, .branches, .android, .ios, .xcode, .gradle, .caches, .agent]

    /// The ones whose items take space: branches are about tidiness, so they are in no
    /// size, no total and no "Clean everything safe".
    public static let sized: [SidebarSection] = categories.filter { $0 != .branches }

    /// The heading a category section sits under in the sidebar.
    public enum Group: Sendable { case agentTasks, toolchains }

    public var group: Group? {
        switch self {
        case .worktrees, .branches, .android, .ios: .agentTasks
        case .xcode, .gradle, .caches, .agent: .toolchains
        case .overview, .history: nil
        }
    }

    /// Where a CLI category is listed. The category values are fixed by the JSON
    /// contract (docs/cli-json.md). "Old toolchain versions" is split by what it is:
    /// older copies of Xcode go to Xcode, unused system images to the emulators, the
    /// rest (Gradle, Android Studio) to Gradle & Android Studio.
    public init(category: String, path: String = "") {
        switch category {
        case Self.worktreeCategory, "Leftover worktree folders": self = .worktrees
        case Self.branchCategory: self = .branches
        case "Android emulators": self = .android
        case "iOS simulators": self = .ios
        case "Build caches": self = .caches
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

    /// Branches with no worktree.
    public static let branchCategory = "Git branches"
    static let worktreeCategory = "Git worktrees"
    static func isBranch(_ category: String) -> Bool { category == branchCategory }

    /// SF Symbol of the section.
    public var symbol: String {
        switch self {
        case .overview: "chart.pie"
        case .worktrees: "arrow.triangle.branch"
        case .branches: "point.bottomleft.forward.to.point.topright.scurvepath"
        case .android: "candybarphone"
        case .ios: "apple.logo"
        case .xcode: "hammer"
        case .gradle: "shippingbox"
        case .caches: "cylinder.split.1x2"
        case .agent: "sparkles"
        case .history: "clock.arrow.circlepath"
        }
    }

    /// The logo of what the section is about, in the app's asset catalog. The others show `symbol`.
    public var brandMark: String? {
        switch self {
        case .worktrees: "GitMark"
        case .android: "AndroidMark"
        case .xcode: "XcodeMark"
        case .gradle: "GradleMark"
        case .overview, .branches, .ios, .caches, .agent, .history: nil
        }
    }
}
