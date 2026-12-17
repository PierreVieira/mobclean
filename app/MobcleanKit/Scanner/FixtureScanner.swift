import Foundation

/// A scanner that reads JSON files instead of running the CLI, for previews, unit
/// tests and e2e. A fixture folder holds any of:
///
/// - `scan.json`: what `scan --json` prints. Missing: an empty scan.
/// - `scan-error.txt`: the scan fails with this message instead.
/// - `progress.json`: an array of progress events played before the scan ends.
/// - `clean.json`: the items a clean fails or skips, by id (or only an `error`).
///   Every other asked item the scan lists, and does not keep, is removed.
/// - `history.json`: what `history --json` prints. Missing: an empty history.
/// - `recreate.json`, or `recreate-error.txt`: the result of recreating a device.
/// - `disk.json`: the volume's name, free and total bytes. Missing: 257 of 994 GB free.
///
/// Items a clean removed are gone from the next scan and are added to the history,
/// so a flow plays out like it does with the CLI.
public actor FixtureScanner: ScannerClient {
    public nonisolated let directory: URL
    /// How long each step waits, so the scanning and cleaning states can be seen.
    public nonisolated let stepDelay: Duration
    private var removedIDs: Set<String> = []
    private var cleanedRecords: [HistoryRecord] = []

    public init(directory: URL, stepDelay: Duration = .zero) {
        self.directory = directory
        self.stepDelay = stepDelay
    }

    public func scan(options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanReport {
        if let events = try readIfPresent("progress.json").map({ try JSONDecoder().decode([ScanProgress].self, from: $0) }) {
            for event in events {
                progress(event)
                try await pause()
            }
        } else {
            try await pause()
        }
        if let message = try text("scan-error.txt") {
            throw ScannerError.failed(status: 1, message: message)
        }
        var report = try readIfPresent("scan.json").map { try ScanReport.decode($0) } ?? ScanReport(items: [])
        report.items.removeAll { removedIDs.contains($0.id) }
        return report
    }

    public func clean(ids: [String], options: ScanOptions) async throws -> CleanResult {
        try await pause()
        // clean.json scripts what fails or is skipped, by id; every other asked item
        // that the scan lists and does not keep is removed. So the app may ask for one
        // item at a time, or all at once, and get the same story.
        let script = try readIfPresent("clean.json").map { try JSONDecoder().decode(CleanResult.self, from: $0) }
        if let error = script?.error { return CleanResult(error: error) }
        let scanned = try readIfPresent("scan.json").map { try ScanReport.decode($0).items } ?? []
        let freeBefore = await diskSpace()?.free ?? 0
        var result = CleanResult()
        for id in ids {
            if let failed = script?.failed.first(where: { $0.id == id }) {
                result.failed.append(failed)
            } else if let skipped = script?.skipped.first(where: { $0.id == id }) {
                result.skipped.append(skipped)
            } else if let item = scanned.first(where: { $0.id == id }), item.verdict != .keep, !removedIDs.contains(id) {
                let scripted = script?.removed.first { $0.id == id }
                let removed = scripted ?? .init(id: item.id, name: item.name, path: item.path, bytes: item.bytes)
                result.removed.append(removed)
                result.freedBytes += removed.bytes
                removedIDs.insert(id)
                cleanedRecords.insert(HistoryRecord(time: .now, itemID: id, category: item.category, name: removed.name,
                                                    path: removed.path, bytes: removed.bytes, backupRef: removed.backupRef,
                                                    device: removed.device), at: 0)
            } else {
                result.skipped.append(.init(id: id, reason: "not found, or kept"))
            }
        }
        result.freeBefore = freeBefore
        result.freeAfter = await diskSpace()?.free ?? 0
        return result
    }

    public func history() async throws -> [HistoryRecord] {
        let recorded = try readIfPresent("history.json").map { try HistoryRecord.decodeList($0) } ?? []
        return cleanedRecords + recorded
    }

    public func recreate(id: String) async throws -> RecreateResult {
        try await pause()
        if let message = try text("recreate-error.txt") {
            throw ScannerError.failed(status: 1, message: message)
        }
        guard let data = try readIfPresent("recreate.json") else {
            throw ScannerError.fixture("no recreate.json in \(directory.lastPathComponent)")
        }
        return try JSONDecoder().decode(RecreateResult.self, from: data)
    }

    public func diskSpace() async -> DiskSpace? {
        let base = (try? readIfPresent("disk.json")).flatMap { $0 }.flatMap { try? JSONDecoder().decode(DiskSpace.self, from: $0) }
            ?? DiskSpace(name: "Macintosh HD", free: 257_000_000_000, total: 994_000_000_000)
        let freed = cleanedRecords.reduce(0) { $0 + $1.bytes }
        return DiskSpace(name: base.name, free: min(base.total, base.free + freed), total: base.total)
    }

    private func pause() async throws {
        if stepDelay > .zero { try await Task.sleep(for: stepDelay) }
    }

    private func readIfPresent(_ name: String) throws -> Data? {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ScannerError.fixture("can't read \(name): \(error.localizedDescription)")
        }
    }

    private func text(_ name: String) throws -> String? {
        try readIfPresent(name).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

/// Picks the scanner for this launch: fixtures when `MOBCLEAN_FIXTURES` or the
/// `-fixtures <folder>` launch argument names a folder, the CLI otherwise.
public enum ScannerFactory {
    public static func make(environment: [String: String] = ProcessInfo.processInfo.environment,
                            arguments: [String] = ProcessInfo.processInfo.arguments) -> any ScannerClient {
        if let dir = fixtureDirectory(environment: environment, arguments: arguments) {
            let ms = Int(environment["MOBCLEAN_FIXTURE_DELAY_MS"] ?? "") ?? 0
            return FixtureScanner(directory: dir, stepDelay: .milliseconds(ms))
        }
        return CLIScanner(locator: CLILocator(environment: environment))
    }

    public static func fixtureDirectory(environment: [String: String], arguments: [String]) -> URL? {
        if let i = arguments.firstIndex(of: "-fixtures"), i + 1 < arguments.count {
            return URL(fileURLWithPath: arguments[i + 1], isDirectory: true)
        }
        if let dir = environment["MOBCLEAN_FIXTURES"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return nil
    }
}
