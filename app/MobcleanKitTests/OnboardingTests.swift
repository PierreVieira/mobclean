import Foundation
import Testing
@testable import MobcleanKit

/// Fresh defaults for one test.
func freshDefaults() -> UserDefaults {
    let name = "mobclean-test-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

/// GitHub's device flow, scripted.
final class ScriptedHTTP: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String]
    private(set) var forms: [[String: String]] = []

    init(_ answers: [String]) { self.answers = answers }

    func postForm(_ url: URL, _ form: [String: String]) async throws -> Data {
        lock.withLock {
            forms.append(form)
            return Data(answers.removeFirst().utf8)
        }
    }
}

let codeJSON = #"{"device_code":"dc","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device","interval":5,"expires_in":900}"#

@MainActor
@Suite("Preferences")
struct PreferencesTests {
    @Test func defaultsAndPersistence() {
        let d = freshDefaults()
        let p = Preferences(defaults: d)
        #expect(!p.onboarded && p.language == .system && p.projectFolders.isEmpty)
        #expect(p.tieDevicesToTasks && p.gitHub == .cli && !p.terminalCommand)
        #expect(p.showInMenuBar && !p.openAtLogin && p.scanDaily && p.warnLowSpace && p.lowSpaceThreshold == 0.15)
        p.onboarded = true
        p.language = .portuguese
        p.gitHub = .none
        p.terminalCommand = true
        p.showInMenuBar = false
        p.openAtLogin = true
        p.scanDaily = false
        p.warnLowSpace = false
        p.lowSpaceThreshold = 0.1
        p.tieDevicesToTasks = false
        let again = Preferences(defaults: d)
        #expect(again.onboarded && again.language == .portuguese && again.gitHub == .none && again.terminalCommand)
        #expect(!again.showInMenuBar && again.openAtLogin && !again.scanDaily && !again.warnLowSpace)
        #expect(again.lowSpaceThreshold == 0.1 && !again.tieDevicesToTasks)
        #expect(d.stringArray(forKey: "AppleLanguages") == ["pt-BR"])
        again.language = .system
        #expect(d.stringArray(forKey: "AppleLanguages") == nil || d.stringArray(forKey: "AppleLanguages") != ["pt-BR"])
    }

    @Test func prefixes() {
        let p = Preferences(defaults: freshDefaults())
        #expect(p.addPrefix("  App_ "))
        #expect(!p.addPrefix("App_"))
        #expect(!p.addPrefix(""))
        #expect(!p.addPrefix("My App_"))
        #expect(p.addPrefix("Other_"))
        p.removePrefix("App_")
        #expect(p.devicePrefixes == ["Other_"])
        #expect(p.scanOptions.devicePrefixes == ["Other_"])
        p.tieDevicesToTasks = false
        #expect(p.scanOptions.devicePrefixes.isEmpty)
    }

    @Test func folders() {
        let p = Preferences(defaults: freshDefaults())
        #expect(p.addFolder("/Users/me/StudioProjects/", home: "/Users/me"))
        #expect(!p.addFolder("~/StudioProjects", home: "/Users/me"))
        #expect(p.addFolder("/Users/me", home: "/Users/me"))
        #expect(p.addFolder("/Volumes/Work/src", home: "/Users/me"))
        #expect(!p.addFolder("/Volumes/work/SRC", home: "/Users/me")) // case-insensitive APFS
        #expect(p.projectFolders == ["~/StudioProjects", "~", "/Volumes/Work/src"])
        p.removeFolder("~")
        #expect(p.scanOptions.scanDirs == ["~/StudioProjects", "/Volumes/Work/src"])
        #expect(!p.scanOptions.usesDefaultFolders)
    }

    @Test func defaultsForLaunch() {
        #expect(Preferences.defaultsForLaunch(environment: [:]) == .standard)
        #expect(Preferences.defaultsForLaunch(environment: ["MOBCLEAN_DEFAULTS_SUITE": "x-\(UUID())"]) != .standard)
    }
}

@MainActor
@Suite("Onboarding")
struct OnboardingModelTests {
    func make(flow: GitHubDeviceFlow? = nil, tokens: MemoryTokenStore = MemoryTokenStore(), stub: StubScanner = StubScanner())
        -> (OnboardingModel, Preferences, StubScanner) {
        let prefs = Preferences(defaults: freshDefaults())
        return (OnboardingModel(preferences: prefs, scanner: stub, deviceFlow: flow, tokens: tokens), prefs, stub)
    }

    @Test func steps() {
        let (m, prefs, _) = make()
        #expect(m.step == .welcome && !m.canGoBack && !m.canSkip && !m.isLast)
        m.back()
        #expect(m.step == .welcome)
        m.next()
        #expect(m.step == .folders && m.canSkip && m.canGoBack)
        m.next(); m.next(); m.next()
        #expect(m.step == .menuBar && m.isLast && !m.canSkip)
        m.next()
        #expect(m.step == .menuBar)
        m.back()
        #expect(m.step == .permissions)
        m.finish()
        #expect(prefs.onboarded)
    }

    @Test func loadFindsUsualFoldersAndTools() async {
        let stub = StubScanner()
        await stub.set(folders: ["~/StudioProjects": FolderSummary(exists: true, repositories: 20),
                                 "~/Developer": FolderSummary(exists: true, repositories: 0)])
        let (m, prefs, _) = make(stub: stub)
        await m.load()
        #expect(prefs.projectFolders == ["~/StudioProjects"])
        #expect(m.folders["~/StudioProjects"]?.repositories == 20)
        #expect(m.gitHubStatus?.account == "octocat")
        #expect(m.tools?.xcode == "Xcode 27.3")
        #expect(prefs.gitHub == .cli)
        await m.addFolder("/elsewhere")
        #expect(m.folders["/elsewhere"]?.exists == false)
        await m.addFolder("/elsewhere")
        m.removeFolder("/elsewhere")
        #expect(m.folders["/elsewhere"] == nil && !prefs.projectFolders.contains("/elsewhere"))
        // Folders already chosen are inspected, not replaced by the usual ones.
        let (m2, prefs2, _) = make(stub: stub)
        prefs2.projectFolders = ["/mine"]
        await m2.load()
        #expect(prefs2.projectFolders == ["/mine"])
        #expect(m2.folders["/mine"]?.exists == false)
    }

    @Test func withoutGhSignedInFallsBackToGitOnlyOrTheToken() async {
        let stub = StubScanner()
        await stub.set(github: GitHubStatus(installed: false, signedIn: false))
        let (m, prefs, _) = make(stub: stub)
        await m.load()
        #expect(prefs.gitHub == .none)
        let (m2, prefs2, _) = make(tokens: MemoryTokenStore("t"), stub: stub)
        #expect(m2.signIn == .signedIn)
        await m2.load()
        #expect(prefs2.gitHub == .browser)
    }

    @Test func prefixDraft() {
        let (m, prefs, _) = make()
        m.prefixDraft = "App_"
        m.addPrefix()
        #expect(prefs.devicePrefixes == ["App_"] && m.prefixDraft.isEmpty)
        m.prefixDraft = "App_"
        m.addPrefix()
        #expect(m.prefixDraft == "App_")
    }

    @Test func fullDiskAccess() {
        let (m, prefs, _) = make()
        prefs.projectFolders = ["~/StudioProjects"]
        #expect(!m.needsFullDiskAccess)
        prefs.projectFolders = ["~/Documents/code"]
        #expect(m.needsFullDiskAccess)
    }

    @Test func browserSignIn() async {
        let tokens = MemoryTokenStore()
        let flow = GitHubDeviceFlow(clientID: "id", http: FixtureHTTPClient(), sleep: { _ in })
        let (m, prefs, _) = make(flow: flow, tokens: tokens)
        #expect(m.browserSignInAvailable)
        prefs.gitHub = .browser
        m.startSignIn()
        await m.waitForSignIn()
        #expect(m.signIn == .signedIn)
        #expect(tokens.read() == "fixture-token")
        #expect(prefs.gitHub == .browser)
        m.signOut()
        #expect(tokens.read() == nil && m.signIn == .idle && prefs.gitHub == .none)
    }

    @Test func signInFailsOrIsCancelled() async {
        let (none, _, _) = make()
        #expect(!none.browserSignInAvailable)
        none.startSignIn()
        #expect(none.signIn == .failed("Signing in with GitHub isn’t available in this build."))

        let denied = GitHubDeviceFlow(clientID: "id", http: ScriptedHTTP([codeJSON, #"{"error":"access_denied"}"#]), sleep: { _ in })
        let (m, _, _) = make(flow: denied)
        m.startSignIn()
        await m.waitForSignIn()
        #expect(m.signIn == .failed("The sign-in was cancelled on GitHub."))

        // The user picked another way while signing in: the token is kept, the choice stands.
        let quick = GitHubDeviceFlow(clientID: "id", http: FixtureHTTPClient(), sleep: { _ in try await Task.sleep(for: .milliseconds(50)) })
        let (q, qPrefs, _) = make(flow: quick)
        qPrefs.gitHub = .browser
        q.startSignIn()
        qPrefs.gitHub = .none
        await q.waitForSignIn()
        #expect(q.signIn == .signedIn && qPrefs.gitHub == .none)

        // A newer attempt replaces an older one, whose result is dropped.
        let twice = GitHubDeviceFlow(clientID: "id", http: ScriptedHTTP([codeJSON, codeJSON, #"{"access_token":"t2"}"#]),
                                     sleep: { _ in try await Task.sleep(for: .milliseconds(30)) })
        let (r, _, _) = make(flow: twice)
        r.startSignIn()
        r.startSignIn()
        await r.waitForSignIn()
        #expect(r.signIn == .signedIn)

        let slow = GitHubDeviceFlow(clientID: "id", http: ScriptedHTTP([codeJSON]), sleep: { _ in try await Task.sleep(for: .seconds(60)) })
        let (c, _, _) = make(flow: slow)
        c.startSignIn()
        try? await Task.sleep(for: .milliseconds(50))
        if case .waiting(let code) = c.signIn { #expect(code.userCode == "ABCD-1234") } else { Issue.record("not waiting") }
        c.cancelSignIn()
        #expect(c.signIn == .idle)
    }
}

@Suite("GitHub device flow and tokens")
struct DeviceFlowTests {
    @Test func pollsUntilTheToken() async throws {
        let http = ScriptedHTTP([codeJSON, #"{"error":"authorization_pending"}"#, #"{"error":"slow_down","interval":10}"#,
                                 #"{"access_token":"tok"}"#])
        let waits = Collector<Duration>()
        let flow = GitHubDeviceFlow(clientID: "cid", http: http, sleep: { waits.add($0) })
        let code = try await flow.start()
        #expect(code.userCode == "ABCD-1234" && code.verificationURI.host == "github.com")
        #expect(try await flow.token(for: code) == "tok")
        #expect(waits.values == [.seconds(5), .seconds(5), .seconds(10)])
        #expect(http.forms.first == ["client_id": "cid"])
        #expect(http.forms.last?["grant_type"] == "urn:ietf:params:oauth:grant-type:device_code")
    }

    @Test func failures() async throws {
        let none = GitHubDeviceFlow(clientID: "", http: ScriptedHTTP([]))
        await #expect(throws: GitHubSignInError.notConfigured) { try await none.start() }
        let garbled = GitHubDeviceFlow(clientID: "c", http: ScriptedHTTP(["<html>"]))
        await #expect(throws: GitHubSignInError.unexpected("<html>")) { try await garbled.start() }
        let code = try JSONDecoder().decode(DeviceCode.self, from: Data(codeJSON.utf8))
        let expired = GitHubDeviceFlow(clientID: "c", http: ScriptedHTTP([#"{"error":"expired_token"}"#]), sleep: { _ in })
        await #expect(throws: GitHubSignInError.expired) { try await expired.token(for: code) }
        let odd = GitHubDeviceFlow(clientID: "c", http: ScriptedHTTP([#"{"error":"bad_verification_code"}"#]), sleep: { _ in })
        await #expect(throws: GitHubSignInError.unexpected("bad_verification_code")) { try await odd.token(for: code) }
        #expect(GitHubSignInError.keychain(-1).errorDescription?.contains("-1") == true)
        #expect(GitHubSignInError.expired.errorDescription?.isEmpty == false)
        #expect(GitHubSignInError.unexpected("m").errorDescription == "m")
        #expect(GitHubDeviceFlow.bundledClientID == nil)
    }

    @Test func keychainRoundTrip() throws {
        let store = KeychainTokenStore(service: "io.github.pierrevieira.mobclean.tests", account: UUID().uuidString)
        defer { store.delete() }
        #expect(store.read() == nil)
        try store.save("one")
        try store.save("two")
        #expect(store.read() == "two")
        store.delete()
        #expect(store.read() == nil)
    }

    @Test func memoryStore() throws {
        let s = MemoryTokenStore()
        try s.save("x")
        #expect(s.read() == "x")
        s.delete()
        #expect(s.read() == nil)
    }

    @Test func environmentPerMode() {
        #expect(CLIScanner.gitHubEnvironment(mode: .cli, token: "t", emptyConfigDir: "/e").isEmpty)
        #expect(CLIScanner.gitHubEnvironment(mode: .browser, token: "t", emptyConfigDir: "/e") == ["GH_TOKEN": "t"])
        #expect(CLIScanner.gitHubEnvironment(mode: .browser, token: nil, emptyConfigDir: "/e")["GH_CONFIG_DIR"] == "/e")
        #expect(Preferences.gitHubMode(in: freshDefaults()) == .cli)
        #expect(CLIScanner.gitHubEnvironment(mode: .none, token: "t", emptyConfigDir: "/e")["GH_CONFIG_DIR"] == "/e")
    }

    @Test func cliGetsTheEnvironment() async throws {
        let runner = FakeRunner(stdout: "[]")
        let scanner = CLIScanner(locator: .fake, runner: runner, gitHubEnvironment: { ["GH_TOKEN": "t"] })
        _ = try await scanner.scan(options: ScanOptions()) { _ in }
        #expect(runner.environments.first?["GH_TOKEN"] == "t")
    }
}

@Suite("System probes")
struct SystemProbeTests {
    @Test func folderRepositories() async throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: home.appendingPathComponent("code/a/.git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("code/b"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("code/c/.git"), withIntermediateDirectories: true)
        let scanner = CLIScanner(locator: CLILocator(environment: ["HOME": home.path], isExecutable: { _ in false }))
        #expect(await scanner.inspect(folder: "~/code") == FolderSummary(exists: true, repositories: 2))
        #expect(await scanner.inspect(folder: "~/nope") == FolderSummary(exists: false, repositories: 0))
    }

    @Test func gitHubStatusFromGh() async {
        let signedIn = FakeRunner(status: 0, stdout: "", stderr: "github.com\n  ✓ Logged in to github.com account octocat (keyring)\n")
        let locator = CLILocator(environment: ["PATH": "/x", "HOME": "/h"], isExecutable: { $0 == "/x/gh" })
        let status = await CLIScanner(locator: locator, runner: signedIn).gitHubStatus()
        #expect(status == GitHubStatus(installed: true, signedIn: true, account: "octocat"))
        #expect(signedIn.calls.first?.arguments == ["auth", "status", "--hostname", "github.com"])
        let out = FakeRunner(status: 1, stdout: "", stderr: "You are not logged into any GitHub hosts.")
        #expect(await CLIScanner(locator: locator, runner: out).gitHubStatus() == GitHubStatus(installed: true, signedIn: false))
        let missing = CLILocator(environment: ["PATH": "/x"], isExecutable: { _ in false })
        #expect(await CLIScanner(locator: missing, runner: out).gitHubStatus() == GitHubStatus(installed: false, signedIn: false))
        #expect(CLIScanner.ghAccount("✓ Logged in to github.com as hubot (oauth_token)") == "hubot")
        #expect(CLIScanner.ghAccount("nothing") == nil)
    }

    @Test func toolsFound() async throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Android/sdk"), withIntermediateDirectories: true)
        let runner = FakeRunner { args in
            if args == ["-p"] { return (ProcessOutput(status: 0, stdout: Data("/Applications/Xcode.app/Contents/Developer\n".utf8)), []) }
            if args == ["-version"] { return (ProcessOutput(status: 0, stdout: Data("Xcode 27.3\nBuild version 27C47\n".utf8)), []) }
            return (ProcessOutput(status: 0, stdout: Data("/System/Volumes/Data:\n\tIndexing enabled.\n".utf8)), [])
        }
        let scanner = CLIScanner(locator: CLILocator(environment: ["HOME": home.path], isExecutable: { _ in false }), runner: runner)
        let tools = await scanner.tools()
        #expect(tools == ToolsStatus(xcode: "Xcode 27.3", androidSDK: home.path + "/Library/Android/sdk", spotlight: true))
        #expect(runner.calls.first?.executable == "/usr/bin/xcode-select")
        #expect(runner.calls.contains { $0.executable == "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild" })
        let clt = FakeRunner { args in
            args == ["-p"] ? (ProcessOutput(status: 0, stdout: Data("/Library/Developer/CommandLineTools\n".utf8)), [])
                : (ProcessOutput(status: 1, stdout: Data()), [])
        }
        let cltTools = await CLIScanner(locator: CLILocator(environment: ["HOME": home.path], isExecutable: { _ in false }), runner: clt).tools()
        #expect(cltTools.xcode == "Command Line Tools only" && cltTools.spotlight == nil)
        let none = FakeRunner(status: 2, stdout: "")
        #expect(await CLIScanner(locator: CLILocator(environment: ["HOME": "/nonexistent"], isExecutable: { _ in false }), runner: none).tools().xcode == nil)
        #expect(CLIScanner.spotlightEnabled("Indexing disabled.") == false)
        #expect(CLIScanner.spotlightEnabled("Error: unknown") == nil)
    }

    @Test func fixtureSystem() async {
        let standard = FixtureScanner(directory: Fixtures.url("standard"))
        #expect(await standard.inspect(folder: "~/StudioProjects").repositories == 20)
        #expect(await standard.inspect(folder: "~/nope").exists == false)
        #expect(await standard.gitHubStatus().signedIn)
        #expect(await standard.tools().xcode == "Xcode 27.3")
        let bare = FixtureScanner(directory: URL(fileURLWithPath: "/nonexistent"))
        #expect(await bare.inspect(folder: "~/x").repositories == 20)
        let fixtureHTTP = FixtureHTTPClient()
        #expect(try! await fixtureHTTP.postForm(URL(string: "https://github.com/login/device/code")!, [:]).count > 0)
    }

    @Test func factorySaysWhenItUsesFixtures() {
        #expect(ScannerFactory.usesFixtures(environment: ["MOBCLEAN_FIXTURES": "/f"], arguments: []))
        #expect(!ScannerFactory.usesFixtures(environment: [:], arguments: []))
    }
}

@MainActor
@Suite("Devices not tied to tasks")
struct TieDevicesTests {
    @Test func taskDevicesAreKeptWhenTheSwitchIsOff() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try ScanReport.decode(Fixtures.data("standard", "scan.json"))))
        let prefs = Preferences(defaults: freshDefaults())
        prefs.tieDevicesToTasks = false
        prefs.projectFolders = ["/p"]
        let model = AppModel(scanner: stub, preferences: prefs)
        #expect(model.effectiveOptions.scanDirs == ["/p"])
        await model.scan()
        let avd = try #require(model.report?.items.first { $0.id == "avd-BiblePlanner_watch_page_drag" })
        #expect(avd.verdict == .keep && avd.reasonCode == "tasks_off")
        // The state the menu bar reads and the ticks agree with the report.
        if case .finished(let r) = model.scanState { #expect(r == model.report) } else { Issue.record("not finished") }
        #expect(!model.checkedItems().contains { $0.id == avd.id })
        #expect(model.lastScanStarted != nil)
        // Other items keep the CLI's verdict.
        #expect(model.report?.items.first { $0.id == "wt-shared-strings" }?.verdict == .remove)
        prefs.tieDevicesToTasks = true
        await model.scan()
        #expect(model.report?.items.first { $0.id == "avd-BiblePlanner_watch_page_drag" }?.verdict == .remove)
    }
}

@Suite("Terminal command")
struct TerminalCommandTests {
    func dirs() throws -> (bin: String, cli: String) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let cli = root.appendingPathComponent("mobclean.app/Contents/Helpers/mobclean")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        return (bin.path, cli.path)
    }

    @Test func linkAndUnlinkItsOwnLink() throws {
        let (bin, cli) = try dirs()
        let installer = TerminalCommandInstaller(cli: cli, folders: ["/nonexistent", bin])
        #expect(installer.status() == .off)
        #expect(try installer.set(true, ownedLink: nil) == .linked(bin + "/mobclean"))
        #expect(try installer.set(true, ownedLink: nil) == .linked(bin + "/mobclean"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: bin + "/mobclean") == cli)
        // A link it didn't make (Homebrew's cask) stays.
        #expect(try installer.set(false, ownedLink: nil) == .linked(bin + "/mobclean"))
        #expect(try installer.set(false, ownedLink: bin + "/mobclean") == .off)
        #expect(!FileManager.default.fileExists(atPath: bin + "/mobclean"))
    }

    @Test func anotherMobcleanComesFirst() throws {
        let (bin, cli) = try dirs()
        try "x".write(toFile: bin + "/mobclean", atomically: true, encoding: .utf8)
        let installer = TerminalCommandInstaller(cli: cli, folders: [bin])
        #expect(installer.status() == .other(bin + "/mobclean"))
        #expect(throws: TerminalCommandError.shadowed(bin + "/mobclean")) { try installer.set(true, ownedLink: nil) }
        #expect(try installer.set(false, ownedLink: bin + "/mobclean") == .other(bin + "/mobclean"))
        try FileManager.default.removeItem(atPath: bin + "/mobclean")
        try FileManager.default.createSymbolicLink(atPath: bin + "/mobclean", withDestinationPath: "/usr/bin/true")
        #expect(installer.status() == .other(bin + "/mobclean"))
    }

    @Test func staleLinksAreReplaced() throws {
        let (bin, cli) = try dirs()
        try FileManager.default.createSymbolicLink(atPath: bin + "/mobclean", withDestinationPath: "/Users/me/Downloads/mobclean.app/Contents/Helpers/mobclean")
        let installer = TerminalCommandInstaller(cli: cli, folders: [bin])
        #expect(installer.status() == .stale(bin + "/mobclean"))
        #expect(try installer.set(true, ownedLink: nil) == .linked(bin + "/mobclean"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: bin + "/mobclean") == cli)
    }

    /// Homebrew links a formula's command with a relative path, read from the link's folder:
    /// while it leads to a command it is another mobclean, not a stale link of ours.
    @Test func aRelativeLinkIsAnotherMobclean() throws {
        let (bin, cli) = try dirs()
        let fm = FileManager.default
        let cellar = URL(fileURLWithPath: bin).deletingLastPathComponent().appendingPathComponent("Cellar/mobclean-cli/1.0.0/bin").path
        try fm.createDirectory(atPath: cellar, withIntermediateDirectories: true)
        #expect(fm.createFile(atPath: cellar + "/mobclean", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755]))
        let relative = "../Cellar/mobclean-cli/1.0.0/bin/mobclean"
        try fm.createSymbolicLink(atPath: bin + "/mobclean", withDestinationPath: relative)
        let installer = TerminalCommandInstaller(cli: cli, folders: [bin])
        #expect(installer.status() == .other(bin + "/mobclean"))
        #expect(throws: TerminalCommandError.self) { try installer.set(true, ownedLink: nil) }
        #expect(try fm.destinationOfSymbolicLink(atPath: bin + "/mobclean") == relative)

        // Leading nowhere, it is in the way of nothing: it can be replaced.
        try fm.removeItem(atPath: cellar + "/mobclean")
        #expect(installer.status() == .stale(bin + "/mobclean"))
    }

    @Test func noWritableFolderAndNoCLI() throws {
        let (_, cli) = try dirs()
        #expect(throws: TerminalCommandError.noWritableFolder) {
            try TerminalCommandInstaller(cli: cli, folders: ["/nonexistent"]).set(true, ownedLink: nil)
        }
        let installer = TerminalCommandInstaller(cli: nil, folders: ["/tmp"])
        #expect(installer.status() == .unavailable)
        #expect(try installer.set(true, ownedLink: nil) == .unavailable)
        #expect(TerminalCommandInstaller.defaultFolders(home: "/h").last == "/h/.local/bin")
        #expect(TerminalCommandError.noWritableFolder.errorDescription?.contains(".local/bin") == true)
        #expect(TerminalCommandError.shadowed("/x").errorDescription?.contains("/x") == true)
        #expect(TerminalCommandError.failed("m").errorDescription == "m")
        #expect(TerminalCommandStatus.linked("/x").isLinked && !TerminalCommandStatus.off.isLinked)
    }

    @Test func cliScannerUsesTheBundledCLI() async throws {
        let (_, cli) = try dirs()
        let locator = CLILocator(environment: ["PATH": "/usr/bin", "HOME": "/nonexistent-home"], bundled: cli)
        #expect(locator.locate()?.path == cli)
        let scanner = CLIScanner(locator: locator)
        let status = await scanner.terminalCommand()
        switch status {
        case .off, .other, .linked, .stale: break
        case .unavailable: Issue.record("a bundled CLI is there")
        }
        #expect(CLILocator(environment: ["MOBCLEAN_CLI": "/x"], bundled: cli, isExecutable: { _ in true }).locate()?.path == "/x")
        #expect(CLILocator.bundledPath == nil || CLILocator.bundledPath!.hasSuffix("Contents/Helpers/mobclean"))
    }

    @MainActor
    @Test func onboardingToggle() async {
        let stub = StubScanner()
        let prefs = Preferences(defaults: freshDefaults())
        let m = OnboardingModel(preferences: prefs, scanner: stub, deviceFlow: nil, tokens: MemoryTokenStore())
        prefs.onboarded = true
        await m.load()
        #expect(m.terminal == .off)
        await m.setTerminalCommand(true)
        #expect(prefs.terminalCommand && m.terminalIsOn && m.terminal == .linked("/opt/homebrew/bin/mobclean"))
        #expect(prefs.terminalLink == "/opt/homebrew/bin/mobclean" && !m.terminalLinkedByOther)
        await m.setTerminalCommand(false)
        #expect(!prefs.terminalCommand && prefs.terminalLink == nil)
        // Linked by Homebrew's cask: on, but not the app's to remove.
        await stub.set(terminal: .linked("/opt/homebrew/bin/mobclean"))
        await m.load()
        #expect(m.terminalIsOn && m.terminalLinkedByOther)
        await stub.set(terminal: .unavailable)
        await m.load()
        await m.setTerminalCommand(true)
        #expect(!prefs.terminalCommand && m.terminalError != nil)
    }

    @MainActor
    @Test func onboardingLinksTheCommandWhenNothingIsInTheWay() async {
        let stub = StubScanner()
        let prefs = Preferences(defaults: freshDefaults())
        let m = OnboardingModel(preferences: prefs, scanner: stub, deviceFlow: nil, tokens: MemoryTokenStore())
        await m.load()
        #expect(m.terminalIsOn && prefs.terminalCommand && prefs.terminalLink == "/opt/homebrew/bin/mobclean")
        // Turned off by hand: a later load leaves it off, and so does a relaunch before
        // onboarding is finished.
        await m.setTerminalCommand(false)
        await m.load()
        #expect(!m.terminalIsOn && !prefs.terminalCommand)
        let relaunched = OnboardingModel(preferences: prefs, scanner: stub, deviceFlow: nil, tokens: MemoryTokenStore())
        await relaunched.load()
        #expect(!relaunched.terminalIsOn && !prefs.terminalCommand && !prefs.onboarded)
    }

    @MainActor
    @Test func decisionIsKept() {
        let defaults = freshDefaults()
        #expect(!Preferences(defaults: defaults).terminalCommandDecided)
        Preferences(defaults: defaults).terminalCommandDecided = true
        #expect(Preferences(defaults: defaults).terminalCommandDecided)
    }

    @Test func linkByDefaultOnlyWhenNoOtherIsFound() throws {
        let (bin, cli) = try dirs()
        let (goBin, _) = try dirs()
        let link = bin + "/mobclean"
        let installer = TerminalCommandInstaller(cli: cli, folders: [bin], alsoSearched: [bin, goBin])
        // One from go install, in a folder the app doesn't link in.
        try "x".write(toFile: goBin + "/mobclean", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: goBin + "/mobclean")
        // Said to the user, and not hidden by the switch either.
        #expect(installer.linkByDefault() == nil && installer.status() == .other(goBin + "/mobclean"))
        #expect(throws: TerminalCommandError.shadowed(goBin + "/mobclean")) { try installer.set(true, ownedLink: nil) }
        try FileManager.default.removeItem(atPath: goBin + "/mobclean")
        // A link to another copy of the app is the user's to fix.
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/Users/me/Downloads/mobclean.app/Contents/Helpers/mobclean")
        #expect(installer.linkByDefault() == nil && installer.status() == .stale(link))
        try FileManager.default.removeItem(atPath: link)
        #expect(installer.linkByDefault() == link && installer.status() == .linked(link))
        #expect(installer.linkByDefault() == nil)
        // No folder to link in: nothing happens, and nothing fails.
        #expect(TerminalCommandInstaller(cli: cli, folders: ["/nonexistent"]).linkByDefault() == nil)
        #expect(TerminalCommandInstaller(cli: nil, folders: [bin]).linkByDefault() == nil)
    }

    @MainActor
    @Test func onboardingLeavesAnotherMobcleanAlone() async {
        let stub = StubScanner()
        await stub.set(terminal: .other("/opt/homebrew/bin/mobclean"))
        let prefs = Preferences(defaults: freshDefaults())
        let m = OnboardingModel(preferences: prefs, scanner: stub, deviceFlow: nil, tokens: MemoryTokenStore())
        await m.load()
        #expect(m.terminal == .other("/opt/homebrew/bin/mobclean") && !prefs.terminalCommand && m.terminalError == nil)
    }

    @MainActor
    @Test func theDefaultIsTriedOnce() async {
        let stub = StubScanner()
        await stub.set(terminal: .other("/Users/me/go/bin/mobclean"))
        let prefs = Preferences(defaults: freshDefaults())
        let m = OnboardingModel(preferences: prefs, scanner: stub, deviceFlow: nil, tokens: MemoryTokenStore())
        await m.load()
        #expect(!m.terminalCanChange && prefs.terminalCommandDecided)
        // The other one is gone: still not linked without being asked.
        await stub.set(terminal: .off)
        await m.load()
        #expect(m.terminal == .off && m.terminalCanChange && !prefs.terminalCommand)
        #expect(await stub.defaultLinks == 1)
    }

    @MainActor
    @Test func turnedOffWhileLinkingByDefault() async {
        let stub = StubScanner()
        let prefs = Preferences(defaults: freshDefaults())
        let m = OnboardingModel(preferences: prefs, scanner: stub, deviceFlow: nil, tokens: MemoryTokenStore())
        await stub.set(duringDefaultLink: { await m.setTerminalCommand(false) })
        await m.load()
        #expect(await stub.terminal == .off)
        #expect(!m.terminalIsOn && !prefs.terminalCommand && prefs.terminalLink == nil)
    }

    /// `brew install --cask mobclean` after the app linked the command: same path, but
    /// Homebrew's link now.
    @MainActor
    @Test func aLinkHomebrewReplacedIsNotTheApps() async {
        let stub = StubScanner()
        let prefs = Preferences(defaults: freshDefaults())
        let m = OnboardingModel(preferences: prefs, scanner: stub, deviceFlow: nil, tokens: MemoryTokenStore())
        await m.load()
        #expect(prefs.terminalLinkMark == "app's" && m.terminalCanChange)
        await stub.set(linkMark: "brew's")
        await m.load()
        #expect(m.terminalIsOn && m.terminalLinkedByOther && !m.terminalCanChange)
        #expect(prefs.terminalLink == nil && prefs.terminalLinkMark == nil)
    }

    @Test func aLinksMarkIsItsOwn() throws {
        let (bin, cli) = try dirs()
        let link = bin + "/mobclean"
        #expect(TerminalCommandInstaller.mark(of: link) == nil && TerminalCommandInstaller.mark(of: cli) == nil)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: cli)
        let first = try #require(TerminalCommandInstaller.mark(of: link))
        #expect(TerminalCommandInstaller.mark(of: link) == first)
        try FileManager.default.removeItem(atPath: link)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: cli)
        #expect(TerminalCommandInstaller.mark(of: link) != first)
    }

    @Test func whereAnotherMobcleanMayBe() {
        let l = CLILocator(environment: ["PATH": "/usr/bin:rel", "GOBIN": "/gobin", "GOPATH": "/g1:/g2", "HOME": "/h"], bundled: nil,
                           isExecutable: { $0 == "/h/.cargo/bin/mobclean" })
        #expect(l.mobcleanFolders(home: "/h") == ["/usr/bin", "/opt/homebrew/bin", "/usr/local/bin", "/gobin", "/g1/bin", "/g2/bin",
                                                  "/h/go/bin", "/h/bin", "/h/.local/bin", "/h/.cargo/bin", "/opt/local/bin"])
        #expect(l.locate()?.path == "/h/.cargo/bin/mobclean")
    }

    @Test func fixtureTerminal() async throws {
        let f = FixtureScanner(directory: Fixtures.url("standard"))
        #expect(await f.terminalCommand() == .off)
        #expect(try await f.setTerminalCommand(true, ownedLink: nil) == .linked("/opt/homebrew/bin/mobclean"))
    }
}

@MainActor
@Suite("GitHub off by choice")
struct GitHubOffTests {
    @Test func ghProblemsAreNotNews() async throws {
        let stub = StubScanner()
        var report = try ScanReport.decode(Fixtures.data("standard", "scan.json"))
        report.problems = [ScanProblem(code: "gh_unavailable", message: "m"), ScanProblem(code: "gh_missing", message: "m"),
                           ScanProblem(code: "fetch_failed", message: "m")]
        await stub.set(scan: .success(report))
        let prefs = Preferences(defaults: freshDefaults())
        prefs.gitHub = .none
        let model = AppModel(scanner: stub, preferences: prefs)
        await model.scan()
        #expect(model.report?.problems.map(\.code) == ["fetch_failed"])
        prefs.gitHub = .cli
        await model.scan()
        #expect(model.report?.problems.count == 3)
    }
}
