import Foundation

/// What the menu bar panel shows, from the most pressing state down.
public enum MenuBarState: Hashable, Sendable {
    /// No scan has finished yet.
    case firstScan
    case scanning
    /// The scan failed. `last` is the report of the last scan that worked.
    case scanFailed(message: String, log: String, last: ScanReport?)
    /// A scan just finished and the user has not looked at it.
    case scanComplete
    /// Results, with something to clean or review.
    case normal
    /// Results, and nothing to clean or review.
    case nothingToClean
    case cleaning(CleanProgress)
    case cleaned(CleanSummary)
    /// The clean ended with items it could not remove.
    case cleanNeedsAttention(CleanSummary)
}

/// The figures the menu bar shows of a report.
public struct ReportSummary: Hashable, Sendable {
    public struct SectionTotal: Hashable, Sendable, Identifiable {
        public var id: SidebarSection { section }
        public var section: SidebarSection
        public var remove: Int64
        public var review: Int64
        /// Every item of it, KEEP ones too.
        public var all: Int64
    }

    public var removeCount: Int
    public var removeBytes: Int64
    public var reviewCount: Int
    public var reviewBytes: Int64
    public var keepCount: Int
    /// Sections with REMOVE items, and with REVIEW items, biggest first.
    public var removeSections: [SidebarSection]
    public var reviewSections: [SidebarSection]
    /// Every section with items, by what can be removed, then by size.
    public var sections: [SectionTotal]

    public init(_ report: ScanReport) {
        let remove = report.items.filter { $0.verdict == .remove }
        let review = report.items.filter { $0.verdict == .review }
        removeCount = remove.count
        removeBytes = remove.reduce(0) { $0 + $1.bytes }
        reviewCount = review.count
        reviewBytes = review.reduce(0) { $0 + $1.bytes }
        keepCount = report.items.count - remove.count - review.count
        sections = SidebarSection.categories.compactMap { s in
            let items = report.items(in: s)
            guard !items.isEmpty else { return nil }
            let t = report.totals(in: s)
            return SectionTotal(section: s, remove: t.remove, review: t.review, all: items.reduce(0) { $0 + $1.bytes })
        }
        .sorted { ($0.remove, $0.review, $1.section.rawValue) > ($1.remove, $1.review, $0.section.rawValue) }
        removeSections = sections.filter { $0.remove > 0 }.map(\.section)
        reviewSections = sections.filter { $0.review > 0 }.sorted { $0.review > $1.review }.map(\.section)
    }

    /// Where the space is: sections by everything they hold.
    public var bySize: [SectionTotal] { sections.sorted { ($0.all, $1.section.rawValue) > ($1.all, $0.section.rawValue) } }
}

extension AppModel {
    public var menuBarState: MenuBarState {
        switch cleanState {
        case .cleaning(let p): return .cleaning(p)
        case .finished(let s): return s.needsAttention ? .cleanNeedsAttention(s) : .cleaned(s)
        case .idle: break
        }
        switch scanState {
        case .idle: return report == nil ? .firstScan : .normal
        case .scanning: return .scanning
        case .failed(let message, let log): return .scanFailed(message: message, log: log, last: report)
        case .finished(let r):
            if scanJustFinished && !r.isClean { return .scanComplete }
            return r.isClean ? .nothingToClean : .normal
        }
    }

    public var summary: ReportSummary? { report.map(ReportSummary.init) }

    /// How much more (or less) the last scan found safe to remove than the one before.
    public var removeChangeSinceLastScan: Int64? {
        guard let report, let previousReport else { return nil }
        return ReportSummary(report).removeBytes - ReportSummary(previousReport).removeBytes
    }
}
