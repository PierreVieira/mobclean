import Foundation

/// Finds the mobclean binary: `MOBCLEAN_CLI`, then the copy inside the app
/// (`Contents/Helpers/mobclean`, so app and CLI are one version), then the PATH and
/// the folders Homebrew and `go install` use (an app started from Finder gets a short PATH).
public struct CLILocator: Sendable {
    public var environment: [String: String]
    public var isExecutable: @Sendable (String) -> Bool

    /// The CLI inside the app's bundle, when there is one.
    public var bundled: String?

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                bundled: String? = CLILocator.bundledPath,
                isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.environment = environment
        self.bundled = bundled
        self.isExecutable = isExecutable
    }

    /// Where the app's build puts the CLI (app/scripts/embed-cli.sh).
    public static var bundledPath: String? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mobclean")
        return Bundle.main.bundleURL.pathExtension == "app" ? url.path : nil
    }

    public func locate() -> URL? {
        if let explicit = environment["MOBCLEAN_CLI"], !explicit.isEmpty {
            return isExecutable(explicit) ? URL(fileURLWithPath: explicit) : nil
        }
        if let bundled, isExecutable(bundled) { return URL(fileURLWithPath: bundled) }
        return mobcleanFolders(home: environment["HOME"] ?? NSHomeDirectory()).lazy
            .map { ($0 as NSString).appendingPathComponent("mobclean") }
            .first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// Where a mobclean may already be: the PATH, Homebrew's folders, Go's, and the usual
    /// folders for one's own tools. An app opened from Finder gets a short PATH, so the
    /// ones Terminal would add are named here.
    public func mobcleanFolders(home: String) -> [String] {
        var folders = toolFolders
        if let bin = environment["GOBIN"] { folders.append(bin) }
        for path in (environment["GOPATH"] ?? "").split(separator: ":") { folders.append("\(path)/bin") }
        for dir in ["go/bin", "bin", ".local/bin", ".cargo/bin"] { folders.append("\(home)/\(dir)") }
        folders.append("/opt/local/bin")
        return folders.filter { $0.hasPrefix("/") }
    }

    /// The PATH, then Homebrew's folders. Only absolute folders: a relative PATH entry
    /// would pick a binary by the working directory.
    private var toolFolders: [String] {
        ((environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"])
            .filter { $0.hasPrefix("/") }
    }

    /// A tool on the PATH, then in Homebrew's folders.
    public func find(_ name: String) -> URL? {
        for dir in toolFolders {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if isExecutable(candidate) { return URL(fileURLWithPath: candidate) }
        }
        return nil
    }
}

/// The real scanner: runs the mobclean CLI and decodes its JSON.
public struct CLIScanner: ScannerClient {
    public var locator: CLILocator
    public var runner: ProcessRunner
    /// Passes `--progress`: the CLI writes NDJSON events on standard error.
    public var reportsProgress: Bool
    /// Added to the CLI's environment on every run: how it reaches GitHub (a token
    /// from the browser sign-in, or no GitHub at all), per the user's choice.
    public var gitHubEnvironment: @Sendable () -> [String: String]
    /// Shared by the copies of this scanner.
    private let gate = WorkGate()

    public init(locator: CLILocator = CLILocator(), runner: ProcessRunner = SystemProcessRunner(),
                reportsProgress: Bool = true, gitHubEnvironment: @escaping @Sendable () -> [String: String] = { [:] }) {
        self.locator = locator
        self.runner = runner
        self.reportsProgress = reportsProgress
        self.gitHubEnvironment = gitHubEnvironment
    }

    /// The environment that makes the CLI's `gh` use a mode. `.none` points gh at an
    /// empty config folder, so it finds no account and the CLI decides by git alone.
    public static func gitHubEnvironment(mode: GitHubMode, token: String?, emptyConfigDir: String) -> [String: String] {
        switch mode {
        case .cli: [:]
        // A browser mode with no token yet is git only, not the user's gh.
        case .browser: token.map { ["GH_TOKEN": $0] } ?? ["GH_CONFIG_DIR": emptyConfigDir, "GH_TOKEN": "", "GITHUB_TOKEN": ""]
        case .none: ["GH_CONFIG_DIR": emptyConfigDir, "GH_TOKEN": "", "GITHUB_TOKEN": ""]
        }
    }

    public func scan(options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanReport {
        var args = ["scan", "--json"]
        if reportsProgress { args.append("--progress") }
        args += scanFlags(options)
        let command = args
        let out = try await gate.run {
            try await run(command) { line in
                if let p = Self.parseProgress(line) { progress(p) }
            }
        }
        guard out.status == 0 else { throw Self.failure(out) }
        do {
            var report = try ScanReport.decode(out.stdout)
            // The notes and warnings, without the --progress events.
            report.log = out.stderr.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return report
        } catch {
            throw ScannerError.unreadableOutput(String(describing: error))
        }
    }

    public func clean(ids: [String], options: ScanOptions, stop: ProcessInterrupt?,
                      progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> CleanResult {
        try await clean(ids, options: options, stop: stop, progress: progress)
    }

    public func clean(approved: [ApprovedItem], answering answers: RequestAnswer, options: ScanOptions, stop: ProcessInterrupt?,
                      mayStart: @escaping @Sendable () async -> Bool,
                      progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> CleanResult {
        try await clean(approved.map(\.argument), flags: answers.flags, options: options, stop: stop, mayStart: mayStart, progress: progress)
    }

    private func clean(_ ids: [String], flags: [String] = [], options: ScanOptions, stop: ProcessInterrupt?,
                       mayStart: @escaping @Sendable () async -> Bool = { true },
                       progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> CleanResult {
        precondition(!ids.isEmpty, "clean needs ids: the app never cleans by verdict alone")
        var args = ["clean"] + flags
        for id in ids { args += ["--id", id] }
        args += ["--yes", "--json"]
        if reportsProgress { args.append("--progress") }
        args += scanFlags(options)
        // Stopping sends SIGTERM: the CLI finishes the item it is removing, skips the
        // rest and still prints its result (exit 143), with stopped and not_reached.
        let command = args
        let out = try await gate.run {
            guard await mayStart() else { throw ScannerError.notStarted }
            return try await run(command, interrupt: stop) { line in
                if let p = Self.parseProgress(line) { progress(p) }
            }
        }
        // clean --json prints its result whatever happened, failures included.
        if let result = try? JSONDecoder().decode(CleanResult.self, from: out.stdout) {
            return result
        }
        throw Self.failure(out)
    }

    public func history() async throws -> [HistoryRecord] {
        let out = try await run(["history", "--json"])
        guard out.status == 0 else { throw Self.failure(out) }
        do {
            return try HistoryRecord.decodeList(out.stdout)
        } catch {
            throw ScannerError.unreadableOutput(String(describing: error))
        }
    }

    public func record(_ request: RequestRecord) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let out = try await run(["record-request", String(decoding: try encoder.encode(request), as: UTF8.self)])
        guard out.status == 0 else { throw Self.failure(out) }
    }

    public func recreate(id: String, answering answers: RequestAnswer?) async throws -> RecreateResult {
        let out = try await run(["recreate", "--json"] + (answers?.whose ?? []) + [id])
        // Exit 1 with a device in the output: it was recreated, but not recorded in the
        // history. That is a warning, not a failure: the device exists.
        if let r = try? JSONDecoder().decode(RecreateResult.self, from: out.stdout), !r.id.isEmpty {
            return r
        }
        throw Self.failure(out)
    }

    public func cliVersion() async -> String? {
        guard let out = try? await run(["version"]), out.status == 0 else { return nil }
        // "mobclean 1.0.0"
        let text = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.split(separator: " ").last.map(String.init)
    }

    public func legal(_ text: LegalText, language: String, offline: Bool) async throws -> LegalDocument {
        let out = try await run([text.rawValue, "--json", "--lang", language] + (offline ? ["--offline"] : []))
        guard out.status == 0 else { throw Self.failure(out) }
        do {
            return try JSONDecoder().decode(LegalDocument.self, from: out.stdout)
        } catch {
            throw ScannerError.unreadableOutput(String(describing: error))
        }
    }

    public func diskSpace() async -> DiskSpace? {
        DiskSpace.of(URL(fileURLWithPath: locator.environment["HOME"] ?? NSHomeDirectory()))
    }

    public func restore(id: String, path: String?, branch: String?, answering answers: RequestAnswer?) async throws -> RestoreResult {
        var args = ["restore", "--json"] + (answers?.whose ?? [])
        if let path { args += ["--path", Self.expandTilde(path, home: locator.environment["HOME"] ?? NSHomeDirectory())] }
        if let branch { args += ["--branch", branch] }
        let command = args + [id]
        let out = try await gate.run { try await run(command) }
        // Exit 1 with a worktree in the output: it was restored, but not recorded.
        if let r = try? JSONDecoder().decode(RestoreResult.self, from: out.stdout), !r.id.isEmpty {
            return r
        }
        struct Refusal: Decodable {
            var error: String?
            var error_code: String?
            var existing: ExistingBranch?
        }
        if let r = try? JSONDecoder().decode(Refusal.self, from: out.stdout), let code = r.error_code {
            throw ScannerError.restoreRefused(code: code, message: r.error ?? "", existing: r.existing)
        }
        throw Self.failure(out)
    }

    public func deleteCopies(refs: [String]) async throws -> DeleteCopiesResult {
        precondition(!refs.isEmpty, "delete-copies needs refs: the app never deletes every copy at once")
        let out = try await gate.run { try await run(["delete-copies", "--yes", "--json"] + refs) }
        // Exit 1 with copies in the output: some went, some couldn't.
        if let r = try? JSONDecoder().decode(DeleteCopiesResult.self, from: out.stdout), r.error == nil { return r }
        throw Self.failure(out)
    }

    /// The flags that say what a scan looks at; a clean passes the same ones.
    func scanFlags(_ options: ScanOptions) -> [String] {
        let home = locator.environment["HOME"] ?? NSHomeDirectory()
        var dirs = options.scanDirs.map { Self.expandTilde($0, home: home) }
        if dirs.isEmpty && options.usesDefaultFolders {
            dirs = ScanOptions.defaultScanDirs(home: home) { path in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            }
        }
        var args: [String] = []
        for dir in dirs { args += ["--scan-dir", dir] }
        for prefix in options.devicePrefixes { args += ["--device-prefix", prefix] }
        if options.noFetch { args.append("--no-fetch") }
        if options.keepBranches { args.append("--keep-branches") }
        if let s = options.minIdle { args += ["--min-idle", "\(s)s"] }
        if let s = options.simIdle { args += ["--sim-idle", "\(s)s"] }
        if let n = options.prLimit { args += ["--pr-limit", "\(n)"] }
        if options.noDiscover { args.append("--no-discover") }
        if options.noBranches { args.append("--no-branches") }
        if let s = options.branchIdle { args += ["--branch-idle", "\(s)s"] }
        if let patterns = options.alwaysKeep {
            // Patterns given replace the CLI's own; an empty one alone means none.
            for p in patterns.isEmpty ? [""] : patterns { args += ["--always-keep", p] }
        }
        return args
    }

    /// No shell runs the CLI, so `~` is expanded here.
    static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return path
    }

    private func run(_ args: [String], interrupt: ProcessInterrupt? = nil,
                     onStderrLine: @escaping @Sendable (String) -> Void = { _ in }) async throws -> ProcessOutput {
        guard let cli = locator.locate() else { throw ScannerError.cliNotFound }
        var env = locator.environment
        // gh, git, xcrun and the Android tools are looked up on the PATH by the CLI.
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        env["PATH"] = (current + extra.filter { !current.contains($0) }).joined(separator: ":")
        env.merge(gitHubEnvironment()) { $1 }
        // The home folder, not the app's working directory (/ from Finder).
        let home = URL(fileURLWithPath: env["HOME"] ?? NSHomeDirectory(), isDirectory: true)
        return try await runner.run(executable: cli, arguments: args, environment: env, directory: home,
                                    interrupt: interrupt, onStderrLine: onStderrLine)
    }

    /// A progress line is one JSON object; anything else on standard error is not progress.
    static func parseProgress(_ line: String) -> ScanProgress? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{") else { return nil }
        return try? JSONDecoder().decode(ScanProgress.self, from: Data(trimmed.utf8))
    }

    /// The error of a failed run: the JSON `error` field when there is one, else the
    /// last line of standard error.
    static func failure(_ out: ProcessOutput) -> ScannerError {
        struct ErrorBody: Decodable { var error: String? }
        if let body = try? JSONDecoder().decode(ErrorBody.self, from: out.stdout), let e = body.error, !e.isEmpty {
            return .failed(status: out.status, message: e, log: out.stderr)
        }
        let lines = out.stderr.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let last = lines.last { !$0.isEmpty && !$0.hasPrefix("{") } ?? ""
        let prefix = "mobclean: "
        return .failed(status: out.status, message: last.hasPrefix(prefix) ? String(last.dropFirst(prefix.count)) : last,
                       log: out.stderr)
    }
}
