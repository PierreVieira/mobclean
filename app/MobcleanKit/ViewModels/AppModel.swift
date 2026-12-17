import Foundation
import Observation

/// Where the last scan stands.
public enum ScanState: Hashable, Sendable {
    case idle
    case scanning(ScanProgress?)
    case finished(ScanReport)
    case failed(String)
}

/// Where the last clean stands.
public enum CleanState: Hashable, Sendable {
    case idle
    case cleaning(count: Int, bytes: Int64)
    case finished(CleanResult)
    case failed(String)
}

/// The state both surfaces show: the menu bar and the main window.
@MainActor
@Observable
public final class AppModel {
    public let scanner: any ScannerClient
    public var options: ScanOptions
    public private(set) var scanState: ScanState = .idle
    public private(set) var cleanState: CleanState = .idle
    /// The last report that finished, kept while a new scan runs.
    public private(set) var report: ScanReport?
    /// Items ticked for cleaning. A scan ticks every REMOVE item; REVIEW items only
    /// when the user ticks them.
    public private(set) var checked: Set<String> = []
    /// REMOVE items the user unticked. They stay unticked in later scans; REVIEW
    /// ticks do not carry over, so a new scan never picks more than the user saw.
    private var unticked: Set<String> = []
    public var section: SidebarSection = .overview
    /// The item shown in the detail pane, per section.
    public var focused: [SidebarSection: String] = [:]

    private var scanTask: Task<Void, Never>?

    public init(scanner: any ScannerClient, options: ScanOptions = ScanOptions()) {
        self.scanner = scanner
        self.options = options
    }

    public var isScanning: Bool {
        if case .scanning = scanState { return true }
        return false
    }

    public var isCleaning: Bool {
        if case .cleaning = cleanState { return true }
        return false
    }

    // MARK: Scan

    /// Starts a scan, unless one is running.
    public func startScan() {
        guard !isScanning, !isCleaning else { return }
        scanState = .scanning(nil)
        scanTask = Task { await runScan() }
    }

    /// Scans and waits for it to end.
    public func scan() async {
        startScan()
        await scanTask?.value
    }

    private func runScan() async {
        do {
            let result = try await scanner.scan(options: options) { [weak self] p in
                Task { @MainActor in
                    guard let self, self.isScanning else { return }
                    self.scanState = .scanning(p)
                }
            }
            report = result
            checked = Set(result.items.filter { $0.verdict == .remove && !unticked.contains($0.id) }.map(\.id))
            focused = [:]
            scanState = .finished(result)
        } catch {
            scanState = .failed(Self.message(error))
        }
    }

    // MARK: Selection

    public func isChecked(_ item: Item) -> Bool { item.isSelectable && checked.contains(item.id) }

    public func toggle(_ item: Item) {
        setChecked(item, !isChecked(item))
    }

    public func setChecked(_ item: Item, _ on: Bool) {
        guard item.isSelectable else { return }
        if on {
            checked.insert(item.id)
            unticked.remove(item.id)
        } else {
            checked.remove(item.id)
            if item.verdict == .remove { unticked.insert(item.id) }
        }
    }

    /// The ticked items, in a section or everywhere.
    public func checkedItems(in section: SidebarSection? = nil) -> [Item] {
        guard let report else { return [] }
        let list = section.map { report.items(in: $0) } ?? report.items
        return list.filter { isChecked($0) }
    }

    public func items(in section: SidebarSection, filter: Verdict? = nil) -> [Item] {
        let list = report?.items(in: section) ?? []
        return filter.map { f in list.filter { $0.verdict == f } } ?? list
    }

    /// The item in the detail pane: the one picked, or the first.
    public func focusedItem(in section: SidebarSection) -> Item? {
        let list = items(in: section)
        return list.first { $0.id == focused[section] } ?? list.first
    }

    // MARK: Clean

    /// Removes exactly these items, then scans again so the lists match the disk.
    public func clean(_ items: [Item]) async {
        let picked = items.filter(\.isSelectable)
        guard !picked.isEmpty, !isCleaning, !isScanning else { return }
        cleanState = .cleaning(count: picked.count, bytes: picked.reduce(0) { $0 + $1.bytes })
        do {
            let result = try await scanner.clean(ids: picked.map(\.id), options: options)
            for removed in result.removed { checked.remove(removed.id) }
            if let error = result.error, result.removed.isEmpty {
                cleanState = .failed(error)
            } else {
                cleanState = .finished(result)
            }
        } catch {
            cleanState = .failed(Self.message(error))
        }
        // Scan again whatever happened: a clean that failed halfway may have removed
        // some items already, and the lists must match the disk.
        await scan()
    }

    public func dismissClean() {
        if !isCleaning { cleanState = .idle }
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
