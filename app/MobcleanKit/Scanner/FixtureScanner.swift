import Foundation

/// A scanner that reads JSON files instead of running the CLI, for previews, unit
/// tests and e2e. A fixture folder holds any of:
///
/// - `scan.json`: what `scan --json` prints. Missing: an empty scan.
/// - `scan-error.txt`: the scan fails with this message instead.
/// - `progress.json`: an array of `--progress` events played before the scan ends.
/// - `clean.json`: the items a clean fails or skips, by id (or only an `error`).
///   Every other asked item the scan lists, and does not keep, is removed.
/// - `clean-progress.json`: an array of `--progress` events played before a clean removes.
/// - `history.json`: what `history --json` prints. Missing: an empty history.
/// - `recreate.json`, or `recreate-error.txt`: the result of recreating a device.
/// - `restore.json`, or `restore-error.txt`: the result of restoring a worktree. With
///   `--branch` (a new branch) the error file is skipped, as the CLI's advice says.
///   A deleted branch needs neither: it comes back at its saved commit, and a name one of
///   the scan's branches has is refused, as the CLI does.
/// - `privacy.json` and `terms.json`: what `privacy --json` and `terms --json` print, in
///   every language. Missing: they can't be read.
/// - `disk.json`: the volume's name, free and total bytes. Missing: 257 of 994 GB free.
/// - `system.json`: `{"github": GitHubStatus, "tools": ToolsStatus, "folders": {path: repositories}}`.
///   Missing: gh signed in as "octocat", Xcode 27.3, the Android SDK and Spotlight found,
///   20 repositories in any folder.
///
/// Items a clean removed are gone from the next scan and are added to the history,
/// so a flow plays out like it does with the CLI.
public actor FixtureScanner: ScannerClient {
    public nonisolated let directory: URL
    /// How long each step waits, so the scanning and cleaning states can be seen.
    public nonisolated let stepDelay: Duration
    private var removedIDs: Set<String> = []
    private var scans = 0
    private var cleanedRecords: [HistoryRecord] = []
    private var restoredRecords: [HistoryRecord] = []
    private var requestRecords: [HistoryRecord] = []
    /// Saved commits of branches that were deleted for good.
    private var deletedCopies: Set<String> = []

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
        // scan-2.json, when the folder has one, is what every scan after the first finds.
        scans += 1
        let later = scans > 1 ? try readIfPresent("scan-2.json") : nil
        var report = try (later ?? readIfPresent("scan.json")).map { try ScanReport.decode($0) } ?? ScanReport(items: [])
        report.items.removeAll { removedIDs.contains($0.id) }
        return report
    }

    public func clean(ids asked: [String], options: ScanOptions, stop: ProcessInterrupt?,
                      progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> CleanResult {
        // ID@COMMIT names a branch, and =VERDICT:REASON says what was approved; the
        // result names the item by id.
        let ids = asked.map { String($0.prefix { $0 != "@" && $0 != "=" }) }
        // clean.json scripts what fails or is skipped, by id; every other asked item
        // that the scan lists, and does not keep, is removed. Items go one at a time,
        // with the CLI's events, and a stop request ends it after the current one.
        let script = try readIfPresent("clean.json").map { try JSONDecoder().decode(CleanResult.self, from: $0) }
        if let error = script?.error { return CleanResult(error: error) }
        let scanned = try readIfPresent("scan.json").map { try ScanReport.decode($0).items } ?? []
        let freeBefore = await diskSpace()?.free ?? 0
        for event in try readIfPresent("clean-progress.json").map({ try JSONDecoder().decode([ScanProgress].self, from: $0) }) ?? [] {
            progress(event)
            try await pause()
        }
        var result = CleanResult()
        for (i, id) in ids.enumerated() {
            if stop?.isRequested == true {
                result.stopped = true
                result.notReached = ids[i...].map { id in
                    let item = scanned.first { $0.id == id }
                    return .init(id: id, name: item?.name ?? id, bytes: item?.bytes ?? 0)
                }
                break
            }
            let item = scanned.first { $0.id == id }
            if let failed = script?.failed.first(where: { $0.id == id }) {
                progress(ScanProgress(event: "item_started", phase: "clean", done: i, total: ids.count, id: id, name: failed.name))
                try await pause()
                result.failed.append(failed)
                progress(ScanProgress(event: "item_failed", phase: "clean", done: i + 1, total: ids.count, id: id, name: failed.name,
                                      error: failed.error))
            } else if let skipped = script?.skipped.first(where: { $0.id == id }) {
                result.skipped.append(skipped)
            } else if let item, item.verdict != .keep, !removedIDs.contains(id) {
                progress(ScanProgress(event: "item_started", phase: "clean", done: i, total: ids.count, id: id, name: item.name,
                                      bytes: item.bytes))
                try await pause()
                let scripted = script?.removed.first { $0.id == id }
                let saved = item.isBranch ? "refs/mobclean/branches/" + item.name.replacingOccurrences(of: "/", with: "-") + "-" + item.id : nil
                let removed = scripted ?? .init(id: item.id, name: item.name, path: item.path, bytes: item.bytes, backupRef: saved)
                result.removed.append(removed)
                result.freedBytes += removed.bytes
                removedIDs.insert(id)
                cleanedRecords.insert(HistoryRecord(time: .now, itemID: id, category: item.category, name: removed.name,
                                                    path: removed.path, bytes: removed.bytes, backupRef: removed.backupRef,
                                                    device: removed.device, branch: item.facts.branch,
                                                    repo: item.facts.repo, head: item.facts.head, reasonCode: item.reasonCode,
                                                    details: item.details, restorable: item.isBranch ? true : nil), at: 0)
                progress(ScanProgress(event: "item_removed", phase: "clean", done: i + 1, total: ids.count, id: id, name: item.name,
                                      bytes: removed.bytes))
            } else {
                result.skipped.append(.init(id: id, name: item?.name, reason: "not found, or kept",
                                            reasonCode: item == nil ? "not_found" : "kept"))
            }
        }
        result.freeBefore = freeBefore
        result.freeAfter = await diskSpace()?.free ?? 0
        return result
    }

    /// Like `clean(ids:)`: `clean.json` says which approved items changed.
    public func clean(approved: [ApprovedItem], answering answers: RequestAnswer, options: ScanOptions, stop: ProcessInterrupt?,
                      mayStart: @escaping @Sendable () async -> Bool,
                      progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> CleanResult {
        guard await mayStart() else { throw ScannerError.notStarted }
        let result = try await clean(ids: approved.map(\.id), options: options, stop: stop, progress: progress)
        let removed = Set(result.removed.map(\.id))
        for i in cleanedRecords.indices where removed.contains(cleanedRecords[i].itemID) {
            cleanedRecords[i].agent = answers.agent
            cleanedRecords[i].request = .init(answers, approved: approved.count)
        }
        return result
    }

    public func record(_ request: RequestRecord) async throws {
        requestRecords.insert(HistoryRecord(time: .now, event: request.event, itemID: request.id, category: "", name: "",
                                            agent: request.agent, action: request.action, items: request.items), at: 0)
    }

    public func history() async throws -> [HistoryRecord] {
        let recorded = try readIfPresent("history.json").map { try HistoryRecord.decodeList($0) } ?? []
        return (requestRecords + restoredRecords + cleanedRecords + recorded).map { record in
            var r = record
            if r.restorable == true, let ref = r.backupRef, deletedCopies.contains(ref) { r.restorable = false }
            return r
        }
    }

    public func deleteCopies(refs: [String]) async throws -> DeleteCopiesResult {
        try await pause()
        var result = DeleteCopiesResult()
        let records = try await history()
        for ref in refs {
            if let r = records.first(where: { $0.backupRef == ref && $0.restorable == true }) {
                deletedCopies.insert(ref)
                result.deleted.append(.init(id: r.itemID, branch: r.branch ?? r.name, backupRef: ref))
            } else {
                result.notFound.append(ref)
            }
        }
        return result
    }

    /// Brings a deleted branch back, unless the scan lists one with the name.
    private func restoreBranch(_ record: HistoryRecord, as newName: String?, _ answers: RequestAnswer?) throws -> RestoreResult {
        guard record.restorable == true else {
            throw ScannerError.restoreRefused(code: "saved_copy_gone", message: "its saved commit was deleted", existing: nil)
        }
        let name = newName ?? record.branch ?? record.name
        let scanned = try readIfPresent("scan.json").map { try ScanReport.decode($0).items } ?? []
        if let taken = scanned.first(where: { $0.isBranch && $0.name == name && !removedIDs.contains($0.id) }) {
            throw ScannerError.restoreRefused(code: "branch_exists", message: "a branch named \(name) already exists",
                                              existing: ExistingBranch(branch: name, head: taken.facts.head ?? ""))
        }
        let repo = record.repo ?? record.path
        let r = RestoreResult(name: name, id: newName == nil ? record.itemID : record.itemID + "-" + name, path: repo, repo: repo, branch: name,
                              backupRef: record.backupRef)
        restoredRecords.insert(HistoryRecord(time: .now, event: .restored, itemID: r.id, category: record.category, name: name,
                                             path: repo, backupRef: r.backupRef, branch: name, repo: repo, head: record.head,
                                             agent: answers?.agent, request: answers.map { .init($0, approved: 1) }), at: 0)
        return r
    }

    public func recreate(id: String, answering answers: RequestAnswer?) async throws -> RecreateResult {
        try await pause()
        if let message = try text("recreate-error.txt") {
            throw ScannerError.failed(status: 1, message: message)
        }
        guard let data = try readIfPresent("recreate.json") else {
            throw ScannerError.fixture("no recreate.json in \(directory.lastPathComponent)")
        }
        let r = try JSONDecoder().decode(RecreateResult.self, from: data)
        restoredRecords.insert(HistoryRecord(time: .now, event: .recreated, itemID: r.id,
                                             category: r.isAndroid ? "Android emulators" : "iOS simulators",
                                             name: r.name, path: r.path, agent: answers?.agent,
                                             request: answers.map { .init($0, approved: 1) }), at: 0)
        return r
    }

    public func legal(_ text: LegalText, language: String, offline: Bool) async throws -> LegalDocument {
        guard let data = try readIfPresent("\(text.rawValue).json") else {
            throw ScannerError.fixture("no \(text.rawValue).json in \(directory.lastPathComponent)")
        }
        var document = try JSONDecoder().decode(LegalDocument.self, from: data)
        document.language = language
        return document
    }

    public func diskSpace() async -> DiskSpace? {
        let base = (try? readIfPresent("disk.json")).flatMap { $0 }.flatMap { try? JSONDecoder().decode(DiskSpace.self, from: $0) }
            ?? DiskSpace(name: "Macintosh HD", free: 257_000_000_000, total: 994_000_000_000)
        let freed = cleanedRecords.reduce(0) { $0 + $1.bytes }
        return DiskSpace(name: base.name, free: min(base.total, base.free + freed), total: base.total)
    }

    private struct System: Decodable {
        var github: GitHubStatus?
        var tools: ToolsStatus?
        var folders: [String: Int]?
    }

    private func system() -> System? {
        (try? readIfPresent("system.json")).flatMap { $0 }.flatMap { try? JSONDecoder().decode(System.self, from: $0) }
    }

    public func inspect(folder: String) async -> FolderSummary {
        guard let folders = system()?.folders else { return FolderSummary(exists: true, repositories: 20) }
        return folders[folder].map { FolderSummary(exists: true, repositories: $0) } ?? FolderSummary(exists: false, repositories: 0)
    }

    public func gitHubStatus() async -> GitHubStatus {
        system()?.github ?? GitHubStatus(installed: true, signedIn: true, account: "octocat")
    }

    public func tools() async -> ToolsStatus {
        system()?.tools ?? ToolsStatus(xcode: "Xcode 27.3", androidSDK: "~/Library/Android/sdk", spotlight: true)
    }

    private var terminalLinked = false

    public func cliVersion() async -> String? { "1.0.0" }

    public func terminalCommand() async -> TerminalCommandStatus {
        terminalLinked ? .linked("/opt/homebrew/bin/mobclean") : .off
    }

    public func terminalLinkMark(_ link: String) async -> String? { terminalLinked ? "fixture" : nil }

    public func linkTerminalCommandByDefault() async -> String? {
        guard !terminalLinked else { return nil }
        terminalLinked = true
        return "/opt/homebrew/bin/mobclean"
    }

    public func setTerminalCommand(_ on: Bool, ownedLink: String?) async throws -> TerminalCommandStatus {
        terminalLinked = on
        return await terminalCommand()
    }

    public func restore(id: String, path: String?, branch: String?, answering answers: RequestAnswer?) async throws -> RestoreResult {
        try await pause()
        if let record = try await history().first(where: { $0.isBranch && $0.event == .removed && $0.restoreID == id }) {
            return try restoreBranch(record, as: branch, answers)
        }
        if branch == nil, let message = try text("restore-error.txt") {
            throw ScannerError.failed(status: 1, message: message)
        }
        guard let data = try readIfPresent("restore.json") else {
            throw ScannerError.fixture("no restore.json in \(directory.lastPathComponent)")
        }
        var r = try JSONDecoder().decode(RestoreResult.self, from: data)
        if let branch { r.branch = branch }
        if let path { r.path = path }
        restoredRecords.insert(HistoryRecord(time: .now, event: .restored, itemID: r.id, category: "Git worktrees", name: r.name,
                                             path: r.path, backupRef: r.backupRef, branch: r.branch, agent: answers?.agent,
                                             request: answers.map { .init($0, approved: 1) }), at: 0)
        return r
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
                            arguments: [String] = ProcessInfo.processInfo.arguments,
                            gitHubEnvironment: @escaping @Sendable () -> [String: String] = { [:] }) -> any ScannerClient {
        if let dir = fixtureDirectory(environment: environment, arguments: arguments) {
            let ms = Int(environment["MOBCLEAN_FIXTURE_DELAY_MS"] ?? "") ?? 0
            return FixtureScanner(directory: dir, stepDelay: .milliseconds(ms))
        }
        return CLIScanner(locator: CLILocator(environment: environment), gitHubEnvironment: gitHubEnvironment)
    }

    /// Whether this launch runs on fixtures.
    public static func usesFixtures(environment: [String: String] = ProcessInfo.processInfo.environment,
                                    arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        fixtureDirectory(environment: environment, arguments: arguments) != nil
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

/// GitHub's device flow answered from memory, for e2e on fixtures: a fixed code, then
/// a token on the first poll.
public struct FixtureHTTPClient: HTTPClient {
    public init() {}

    public func postForm(_ url: URL, _ form: [String: String]) async throws -> Data {
        if url.path.hasSuffix("/device/code") {
            return Data(#"{"device_code":"dc","user_code":"8F2C-71KD","verification_uri":"https://github.com/login/device","interval":1,"expires_in":900}"#.utf8)
        }
        return Data(#"{"access_token":"fixture-token","token_type":"bearer"}"#.utf8)
    }
}
