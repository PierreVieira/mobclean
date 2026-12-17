import Foundation

/// Finds the mobclean binary. For now: `MOBCLEAN_CLI`, then the PATH, then the
/// folders Homebrew and `go install` use (an app started from Finder gets a short
/// PATH). Bundling the CLI in the app comes later.
public struct CLILocator: Sendable {
    public var environment: [String: String]
    public var isExecutable: @Sendable (String) -> Bool

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.environment = environment
        self.isExecutable = isExecutable
    }

    public func locate() -> URL? {
        if let explicit = environment["MOBCLEAN_CLI"], !explicit.isEmpty {
            return isExecutable(explicit) ? URL(fileURLWithPath: explicit) : nil
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let fallback = ["/opt/homebrew/bin", "/usr/local/bin", home + "/go/bin"]
        for dir in path + fallback where !dir.isEmpty {
            let candidate = (dir as NSString).appendingPathComponent("mobclean")
            if isExecutable(candidate) { return URL(fileURLWithPath: candidate) }
        }
        return nil
    }
}

/// The real scanner: runs the mobclean CLI and decodes its JSON.
public struct CLIScanner: ScannerClient {
    public var locator: CLILocator
    public var runner: ProcessRunner
    /// Passes `--progress`, for CLIs that print progress lines on standard error.
    public var reportsProgress: Bool

    public init(locator: CLILocator = CLILocator(), runner: ProcessRunner = SystemProcessRunner(),
                reportsProgress: Bool = false) {
        self.locator = locator
        self.runner = runner
        self.reportsProgress = reportsProgress
    }

    public func scan(options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanReport {
        var args = ["scan", "--json"]
        if reportsProgress { args.append("--progress") }
        for dir in options.scanDirs { args += ["--scan-dir", dir] }
        for prefix in options.devicePrefixes { args += ["--device-prefix", prefix] }
        let out = try await run(args) { line in
            if let p = Self.parseProgress(line) { progress(p) }
        }
        guard out.status == 0 else { throw Self.failure(out) }
        do {
            return try ScanReport.decode(out.stdout)
        } catch {
            throw ScannerError.unreadableOutput(String(describing: error))
        }
    }

    public func clean(ids: [String]) async throws -> CleanResult {
        precondition(!ids.isEmpty, "clean needs ids: the app never cleans by verdict alone")
        var args = ["clean"]
        for id in ids { args += ["--id", id] }
        args += ["--yes", "--json"]
        let out = try await run(args)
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

    public func recreate(id: String) async throws -> RecreateResult {
        let out = try await run(["recreate", "--json", id])
        if out.status == 0, let r = try? JSONDecoder().decode(RecreateResult.self, from: out.stdout) {
            return r
        }
        throw Self.failure(out)
    }

    private func run(_ args: [String], onStderrLine: @escaping @Sendable (String) -> Void = { _ in }) async throws -> ProcessOutput {
        guard let cli = locator.locate() else { throw ScannerError.cliNotFound }
        var env = locator.environment
        // gh, git, xcrun and the Android tools are looked up on the PATH by the CLI.
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        env["PATH"] = (current + extra.filter { !current.contains($0) }).joined(separator: ":")
        return try await runner.run(executable: cli, arguments: args, environment: env, onStderrLine: onStderrLine)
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
            return .failed(status: out.status, message: e)
        }
        let lines = out.stderr.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let last = lines.last { !$0.isEmpty && !$0.hasPrefix("{") } ?? ""
        return .failed(status: out.status, message: last.replacingOccurrences(of: "mobclean: ", with: ""))
    }
}
