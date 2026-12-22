import Foundation

extension CLIScanner {
    private var home: String { locator.environment["HOME"] ?? NSHomeDirectory() }

    public func inspect(folder: String) async -> FolderSummary {
        let path = Self.expandTilde(folder, home: home)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return FolderSummary(exists: false, repositories: 0)
        }
        let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let homePath = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        // Off the cooperative pool: a big folder takes a while to walk.
        let count = await Task.detached {
            let deep = !FileManager.default.fileExists(atPath: root + "/.git")
            var found = Set<String>()
            Self.findRepositories(under: root, home: homePath, deep: deep, into: &found)
            return found.count
        }.value
        return FolderSummary(exists: true, repositories: count)
    }

    /// As the CLI finds them with --scan-dir (internal/scan/scan.go, findRepos).
    private static func findRepositories(under folder: String, home: String, deep: Bool, into found: inout Set<String>) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder)) ?? [] {
            let path = (folder as NSString).appendingPathComponent(name)
            var gitIsDir: ObjCBool = false
            // A .git file is a linked worktree or a submodule: not counted, nor walked.
            if files.fileExists(atPath: path + "/.git", isDirectory: &gitIsDir) {
                // Once, however many links lead to it.
                if gitIsDir.boolValue { found.insert(URL(fileURLWithPath: path).resolvingSymlinksInPath().path) }
                continue
            }
            if name.hasPrefix(".") || name == "node_modules" || name.hasSuffix(".app") || name.hasSuffix(".photoslibrary")
                || (name == "Library" && folder == home) { continue }
            // Not through a symlink: `attributesOfItem` reads the link itself.
            if deep, (try? files.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeDirectory {
                findRepositories(under: path, home: home, deep: deep, into: &found)
            }
        }
    }

    public func gitHubStatus() async -> GitHubStatus {
        guard let gh = locator.find("gh") else { return GitHubStatus(installed: false, signedIn: false) }
        guard let out = try? await runTool(gh, ["auth", "status", "--hostname", "github.com"]) else {
            return GitHubStatus(installed: true, signedIn: false)
        }
        let text = String(decoding: out.stdout, as: UTF8.self) + out.stderr
        return GitHubStatus(installed: true, signedIn: out.status == 0, account: Self.ghAccount(text))
    }

    public func tools() async -> ToolsStatus {
        var status = ToolsStatus()
        // xcode-select -p never asks to install anything; /usr/bin/xcrun would, on a Mac
        // with no developer tools at all.
        if let out = try? await runTool(URL(fileURLWithPath: "/usr/bin/xcode-select"), ["-p"]), out.status == 0 {
            let dir = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if dir.hasSuffix("/Contents/Developer"),
               let v = try? await runTool(URL(fileURLWithPath: dir + "/usr/bin/xcodebuild"), ["-version"]), v.status == 0 {
                status.xcode = String(decoding: v.stdout, as: UTF8.self).split(separator: "\n").first.map(String.init)
            } else if !dir.isEmpty {
                status.xcode = kitString("Command Line Tools only")
            }
        }
        let env = locator.environment
        let sdkCandidates = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"], home + "/Library/Android/sdk"].compactMap { $0 }
        status.androidSDK = sdkCandidates.first { FileManager.default.fileExists(atPath: $0) }
        if let out = try? await runTool(URL(fileURLWithPath: "/usr/bin/mdutil"), ["-s", "/System/Volumes/Data"]) {
            status.spotlight = Self.spotlightEnabled(String(decoding: out.stdout, as: UTF8.self) + out.stderr)
        }
        return status
    }

    var terminalInstaller: TerminalCommandInstaller {
        TerminalCommandInstaller(cli: locator.bundled.flatMap { locator.isExecutable($0) ? $0 : nil },
                                 folders: TerminalCommandInstaller.defaultFolders(home: home),
                                 alsoSearched: locator.mobcleanFolders(home: home))
    }

    public func linkTerminalCommandByDefault() async -> String? { terminalInstaller.linkByDefault() }

    public func terminalCommand() async -> TerminalCommandStatus { terminalInstaller.status() }

    public func terminalLinkMark(_ link: String) async -> String? { TerminalCommandInstaller.mark(of: link) }

    public func setTerminalCommand(_ on: Bool, ownedLink: String?) async throws -> TerminalCommandStatus {
        try terminalInstaller.set(on, ownedLink: ownedLink)
    }

    private func runTool(_ url: URL, _ args: [String]) async throws -> ProcessOutput {
        try await runner.run(executable: url, arguments: args, environment: locator.environment,
                             directory: URL(fileURLWithPath: home, isDirectory: true)) { _ in }
    }

    /// The account in `gh auth status` output: "Logged in to github.com account octocat (keyring)".
    static func ghAccount(_ text: String) -> String? {
        for marker in ["account ", "as "] {
            if let r = text.range(of: "Logged in to github.com " + marker) {
                let rest = text[r.upperBound...]
                let name = rest.prefix { !$0.isWhitespace && $0 != "(" }
                if !name.isEmpty { return String(name) }
            }
        }
        return nil
    }

    /// `mdutil -s` says "Indexing enabled." or "Indexing disabled.".
    static func spotlightEnabled(_ text: String) -> Bool? {
        if text.contains("Indexing enabled") { return true }
        if text.contains("Indexing disabled") || text.contains("No index") { return false }
        return nil
    }
}
