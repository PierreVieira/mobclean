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
        #expect(p.projectFolders == ["~/StudioProjects", "~", "/Volumes/Work/src"])
        p.removeFolder("~")
        #expect(p.scanOptions.scanDirs == ["~/StudioProjects", "/Volumes/Work/src"])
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
        #expect(CLIScanner.gitHubEnvironment(mode: .browser, token: nil, emptyConfigDir: "/e").isEmpty)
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
            if args.first == "xcodebuild" { return (ProcessOutput(status: 0, stdout: Data("Xcode 27.3\nBuild version 27C47\n".utf8)), []) }
            return (ProcessOutput(status: 0, stdout: Data("/System/Volumes/Data:\n\tIndexing enabled.\n".utf8)), [])
        }
        let scanner = CLIScanner(locator: CLILocator(environment: ["HOME": home.path], isExecutable: { _ in false }), runner: runner)
        let tools = await scanner.tools()
        #expect(tools == ToolsStatus(xcode: "Xcode 27.3", androidSDK: home.path + "/Library/Android/sdk", spotlight: true))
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

    @Test func linkAndUnlink() throws {
        let (bin, cli) = try dirs()
        let installer = TerminalCommandInstaller(cli: cli, folders: ["/nonexistent", bin])
        #expect(installer.status() == .off)
        #expect(try installer.set(true) == .linked(bin + "/mobclean"))
        #expect(try installer.set(true) == .linked(bin + "/mobclean"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: bin + "/mobclean") == cli)
        #expect(try installer.set(false) == .off)
        #expect(!FileManager.default.fileExists(atPath: bin + "/mobclean"))
    }

    @Test func anotherMobcleanIsLeftAlone() throws {
        let (bin, cli) = try dirs()
        try "x".write(toFile: bin + "/mobclean", atomically: true, encoding: .utf8)
        let installer = TerminalCommandInstaller(cli: cli, folders: [bin])
        #expect(installer.status() == .other(bin + "/mobclean"))
        #expect(throws: TerminalCommandError.noWritableFolder) { try installer.set(true) }
        #expect(try installer.set(false) == .other(bin + "/mobclean"))
        #expect(FileManager.default.fileExists(atPath: bin + "/mobclean"))
        try FileManager.default.removeItem(atPath: bin + "/mobclean")
        try FileManager.default.createSymbolicLink(atPath: bin + "/mobclean", withDestinationPath: "/usr/local/Cellar/mobclean/0.9/bin/mobclean")
        #expect(installer.status() == .other(bin + "/mobclean"))
    }

    @Test func noCLIInThisBuild() throws {
        let installer = TerminalCommandInstaller(cli: nil, folders: ["/tmp"])
        #expect(installer.status() == .unavailable)
        #expect(try installer.set(true) == .unavailable)
        #expect(TerminalCommandInstaller.defaultFolders(home: "/h").last == "/h/.local/bin")
        #expect(TerminalCommandError.noWritableFolder.errorDescription?.contains(".local/bin") == true)
        #expect(TerminalCommandError.failed("m").errorDescription == "m")
    }

    @Test func cliScannerUsesTheBundledCLI() async throws {
        let (_, cli) = try dirs()
        let locator = CLILocator(environment: ["PATH": "/usr/bin", "HOME": "/nonexistent-home"], bundled: cli)
        #expect(locator.locate()?.path == cli)
        let scanner = CLIScanner(locator: locator)
        let status = await scanner.terminalCommand()
        switch status {
        case .off, .other, .linked: break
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
        await m.load()
        #expect(m.terminal == .off)
        await m.setTerminalCommand(true)
        #expect(prefs.terminalCommand && m.terminal == .linked("/opt/homebrew/bin/mobclean"))
        await m.setTerminalCommand(false)
        #expect(!prefs.terminalCommand)
        await stub.set(terminal: .unavailable)
        await m.setTerminalCommand(true)
        #expect(!prefs.terminalCommand && m.terminalError != nil)
    }

    @Test func fixtureTerminal() async throws {
        let f = FixtureScanner(directory: Fixtures.url("standard"))
        #expect(await f.terminalCommand() == .off)
        #expect(try await f.setTerminalCommand(true) == .linked("/opt/homebrew/bin/mobclean"))
    }
}
