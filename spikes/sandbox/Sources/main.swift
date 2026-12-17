// SandboxSpike: a throwaway App Sandbox app that measures what mobclean could do
// from the Mac App Store. Build it with build.sh and run it as README.md shows.
//
//   SandboxSpike grant [folder...]   ask for each folder in an open panel, keep a bookmark
//   SandboxSpike probe [nogrant]     run every probe, print JSON (nogrant: skip the bookmarks)
//   SandboxSpike exec tool [args]    run one tool (a path, or a bundled helper) with the grants on
import AppKit
import Foundation

// NSHomeDirectory() is the container inside the sandbox; the account record has the real home.
let home = String(cString: getpwuid(getuid())!.pointee.pw_dir)
let fixtureRepo = "\(home)/StudioProjects/mobclean-spike-fixture"
let bookmarksFile = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("bookmarks.plist")
let defaultGrants = ["\(home)/Library/Developer", "\(home)/.gradle", "\(home)/.android", "\(home)/StudioProjects"]
let spikeSimulator = "mobclean-spike"

struct Probe: Codable { let name: String; let ok: Bool; let detail: String }
var results: [Probe] = []

func record(_ name: String, _ ok: Bool, _ detail: String) {
    let d = detail.trimmingCharacters(in: .whitespacesAndNewlines)
    results.append(Probe(name: name, ok: ok, detail: String(d.prefix(400))))
}

struct Output { let code: Int32; let out: String; let err: String; var all: String { out + err } }

/// Runs a tool. code -1: it never started; -2: it timed out.
/// Output goes to files, not pipes: a grandchild that keeps a pipe open (an ssh or credential
/// helper) would otherwise hang the read past the timeout.
func run(_ path: String, _ args: [String], cwd: String? = nil, env extra: [String: String] = [:], timeout: TimeInterval = 60) -> Output {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    // Why: the inherited cwd (wherever the spike was started) is outside the sandbox.
    p.currentDirectoryURL = URL(fileURLWithPath: cwd ?? NSHomeDirectory())
    var env = ProcessInfo.processInfo.environment
    env.merge(extra) { $1 }
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=10"
    p.environment = env
    let tmp = FileManager.default.temporaryDirectory
    let outURL = tmp.appendingPathComponent(UUID().uuidString), errURL = tmp.appendingPathComponent(UUID().uuidString)
    FileManager.default.createFile(atPath: outURL.path, contents: nil)
    FileManager.default.createFile(atPath: errURL.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: outURL); try? FileManager.default.removeItem(at: errURL) }
    guard let outFH = try? FileHandle(forWritingTo: outURL), let errFH = try? FileHandle(forWritingTo: errURL) else {
        return Output(code: -1, out: "", err: "cannot open output files")
    }
    p.standardOutput = outFH
    p.standardError = errFH
    do { try p.run() } catch { return Output(code: -1, out: "", err: "\(error)") }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    if p.isRunning { p.terminate(); return Output(code: -2, out: "", err: "timed out") }
    try? outFH.close(); try? errFH.close()
    let read = { (u: URL) in String(decoding: (try? Data(contentsOf: u)) ?? Data(), as: UTF8.self) }
    return Output(code: p.terminationStatus, out: read(outURL), err: read(errURL))
}

func lineCount(_ s: String) -> Int { s.split(separator: "\n").count }
func lines(_ s: String) -> String { "\(lineCount(s)) lines; first: \(s.split(separator: "\n").first ?? "")" }

/// Runs a probe. By default it passes on exit 0; `ok` can ask more of it, such as results
/// or a side effect, so that a tool that exits 0 having done nothing is not counted.
func cmd(_ name: String, _ path: String, _ args: [String], cwd: String? = nil, env: [String: String] = [:],
         summarize: ((String) -> String)? = nil, ok: ((Output) -> Bool)? = nil) {
    let o = run(path, args, cwd: cwd, env: env)
    let passed = o.code == 0 && (ok?(o) ?? true)
    let shown = o.code == 0 ? (summarize?(o.out) ?? o.out) + o.err : o.all
    record(name, passed, "exit \(o.code): \(shown)")
}

/// Xcode's developer folder; `xcode-select -p` runs in the sandbox, the xcrun shims do not.
let developerDir: String = {
    let o = run("/usr/bin/xcode-select", ["-p"])
    let dir = o.out.trimmingCharacters(in: .whitespacesAndNewlines)
    return o.code == 0 && !dir.isEmpty ? dir : "/Applications/Xcode.app/Contents/Developer"
}()
let simctl = "\(developerDir)/usr/bin/simctl"
/// How the CLI would have to run in the sandbox: the real home, no global git config (which
/// git can't read there), and Xcode's own tools ahead of the /usr/bin shims.
let sandboxEnv = ["HOME": home, "GIT_CONFIG_GLOBAL": "/dev/null",
                  "PATH": "\(developerDir)/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin"]

/// The UDIDs of simulators with this name, read through simctl (which needs no grant to list).
func simulators(named name: String) -> [String] {
    let o = run(simctl, ["list", "devices", "--json"])
    guard let start = o.out.firstIndex(of: "{"), let data = String(o.out[start...]).data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let byRuntime = obj["devices"] as? [String: [[String: Any]]] else { return [] }
    return byRuntime.values.flatMap { $0 }.filter { $0["name"] as? String == name }.compactMap { $0["udid"] as? String }
}

// MARK: grants

func grant(_ folders: [String]) {
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.activate(ignoringOtherApps: true)
    var bookmarks = (NSDictionary(contentsOf: bookmarksFile) as? [String: Data]) ?? [:]
    for folder in folders {
        let panel = NSOpenPanel()
        panel.message = "Grant SandboxSpike access to \(folder): press Open"
        panel.prompt = "Grant"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: folder)
        guard panel.runModal() == .OK, let url = panel.url else { print("skipped \(folder)"); continue }
        do {
            bookmarks[url.path] = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            print("granted \(url.path)")
        } catch { print("bookmark failed for \(url.path): \(error)") }
    }
    (bookmarks as NSDictionary).write(to: bookmarksFile, atomically: true)
}

func resolveBookmarks() -> [URL] {
    guard let saved = NSDictionary(contentsOf: bookmarksFile) as? [String: Data] else {
        record("bookmarks.resolve", false, "no bookmarks saved"); return []
    }
    var urls: [URL] = []
    for (path, data) in saved.sorted(by: { $0.key < $1.key }) {
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
            let started = url.startAccessingSecurityScopedResource()
            record("bookmarks.resolve \(path)", started, "started=\(started) stale=\(stale)")
            if started { urls.append(url) }
        } catch { record("bookmarks.resolve \(path)", false, "\(error)") }
    }
    return urls
}

// MARK: probes

func fileProbes() {
    let fm = FileManager.default
    for dir in defaultGrants + [home] {
        do { record("list \(dir)", true, "\(try fm.contentsOfDirectory(atPath: dir).count) entries") }
        catch { record("list \(dir)", false, (error as NSError).localizedDescription) }
    }
    for path in ["\(home)/.android/avd", "\(home)/.config/gh/hosts.yml", "\(home)/.ssh"] {
        record("read \(path)", fm.isReadableFile(atPath: path), fm.isReadableFile(atPath: path) ? "readable" : "not readable")
    }
    if let inis = try? fm.contentsOfDirectory(atPath: "\(home)/.android/avd").filter({ $0.hasSuffix(".ini") }), let first = inis.first {
        let text = (try? String(contentsOfFile: "\(home)/.android/avd/\(first)", encoding: .utf8)) ?? ""
        record("read avd ini", !text.isEmpty, "\(inis.count) .ini files; \(first): \(text.prefix(80))")
    } else { record("read avd ini", false, "cannot list ~/.android/avd") }
    for path in ["\(home)/Library/Developer/mobclean-spike", "\(home)/.gradle/mobclean-spike", "\(home)/.android/avd/MobcleanSpike.avd", "\(home)/.android/avd/MobcleanSpike.ini"] {
        do { try fm.removeItem(atPath: path); record("delete \(path)", !fm.fileExists(atPath: path), "removed") }
        catch { record("delete \(path)", false, (error as NSError).localizedDescription) }
    }
    let trash = "\(fixtureRepo)/to-trash"
    do { try fm.trashItem(at: URL(fileURLWithPath: trash), resultingItemURL: nil); record("trash \(trash)", !fm.fileExists(atPath: trash), "moved to Trash") }
    catch { record("trash \(trash)", false, (error as NSError).localizedDescription) }
    cloneAttrs("\(fixtureRepo)/README")
}

/// The same getattrlist(2) call internal/scan/usage_darwin.go makes.
func cloneAttrs(_ path: String) {
    var al = attrlist()
    al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
    // ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_EXT_FLAGS | ATTR_CMNEXT_CLONE_REFCNT
    al.forkattr = attrgroup_t(0x8 | 0x100 | 0x200 | 0x1000)
    var buf = [UInt8](repeating: 0, count: 64)
    let r = getattrlist(path, &al, &buf, buf.count, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED))
    record("getattrlist clone attrs", r == 0, r == 0 ? "returned forkattr bits 0x\(String(UInt32(buf[20]) | UInt32(buf[21]) << 8, radix: 16))" : String(cString: strerror(errno)))
}

func commandProbes() {
    let xcodeGit = "\(developerDir)/usr/bin/git"
    let cltGit = "/Library/Developer/CommandLineTools/usr/bin/git"
    cmd("git via /usr/bin shim", "/usr/bin/git", ["--version"])
    cmd("git from Xcode", xcodeGit, ["--version"])
    cmd("git from CommandLineTools", cltGit, ["--version"])
    cmd("xcode-select -p", "/usr/bin/xcode-select", ["-p"])
    cmd("git with the real HOME and the user's ~/.gitconfig", xcodeGit, ["-C", fixtureRepo, "rev-parse", "--git-common-dir"], env: ["HOME": home])
    cmd("git worktree list", xcodeGit, ["-C", fixtureRepo, "worktree", "list", "--porcelain"], summarize: lines, ok: { lineCount($0.out) > 0 })
    cmd("git status in worktree", xcodeGit, ["-C", "\(fixtureRepo)-wt", "status", "--porcelain"])
    cmd("git worktree remove", xcodeGit, ["-C", fixtureRepo, "worktree", "remove", "--force", "--force", "\(fixtureRepo)-wt"],
        ok: { _ in !FileManager.default.fileExists(atPath: "\(fixtureRepo)-wt") })
    cmd("git fetch https", xcodeGit, ["-C", fixtureRepo, "fetch", "--quiet", "https-origin"])
    cmd("git fetch ssh", xcodeGit, ["-C", fixtureRepo, "fetch", "--quiet", "ssh-origin"])
    cmd("xcrun simctl list (shim)", "/usr/bin/xcrun", ["simctl", "list", "devices", "--json"], summarize: lines)
    cmd("simctl list (direct)", simctl, ["list", "devices", "--json"], summarize: lines, ok: { lineCount($0.out) > 0 })
    if let udid = simulators(named: spikeSimulator).first {
        cmd("simctl delete (direct)", simctl, ["delete", udid], ok: { _ in !simulators(named: spikeSimulator).contains(udid) })
    } else { record("simctl delete (direct)", false, "no \(spikeSimulator) simulator found: run fixtures.sh") }
    cmd("mdfind whole Mac", "/usr/bin/mdfind", ["kMDItemFSName == 'gradle-wrapper.properties'"], summarize: lines, ok: { lineCount($0.out) > 0 })
    cmd("mdfind -onlyin projects", "/usr/bin/mdfind", ["-onlyin", "\(home)/StudioProjects", "kMDItemFSName == 'gradle-wrapper.properties'"], summarize: lines, ok: { lineCount($0.out) > 0 })
    cmd("lsof cwd of all processes", "/usr/sbin/lsof", ["-a", "-d", "cwd", "-F", "pcn"], summarize: lines)
    cmd("ps -axo command", "/bin/ps", ["-axo", "pid=,command="], summarize: lines)
    cmd("du -sk ~/.gradle", "/usr/bin/du", ["-sk", "\(home)/.gradle"], ok: { $0.err.isEmpty })
    cmd("plutil Xcode Info.plist", "/usr/bin/plutil", ["-extract", "CFBundleShortVersionString", "raw", "-o", "-", "\(developerDir)/../Info.plist"])
    cmd("gh --version", "/opt/homebrew/bin/gh", ["--version"], summarize: lines)
    cmd("gh auth status", "/opt/homebrew/bin/gh", ["auth", "status"])
    cmd("gh pr list", "/opt/homebrew/bin/gh", ["pr", "list", "-R", "PierreVieira/mobclean", "--state", "all", "--limit", "1"])
    cmd("child rm -rf in grant", "/bin/rm", ["-rf", "\(fixtureRepo)/child-delete"],
        ok: { _ in !FileManager.default.fileExists(atPath: "\(fixtureRepo)/child-delete") })
}

func helperProbes() {
    let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path
    let helper = "\(helpers)/mobclean"
    cmd("helper mobclean version", helper, ["version"], ok: { $0.out.hasPrefix("mobclean") })
    // The CLI as it is today (HOME is the container, git/xcrun come from PATH), then as it would
    // have to run in the sandbox.
    for (label, env) in [("as is", [String: String]()), ("real HOME, Xcode git first, no global git config", sandboxEnv)] {
        let o = run(helper, ["scan", "--json", "--all", "--scan-dir", "\(home)/StudioProjects"], env: env, timeout: 300)
        var counts: [String: Int] = [:]
        if let data = o.out.data(using: .utf8), let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for i in items { counts["\(i["category"] ?? "?")/\(i["verdict"] ?? "?")", default: 0] += 1 }
        }
        record("helper mobclean scan --json --all (\(label))", o.code == 0 && !counts.isEmpty, "exit \(o.code); items: \(counts.sorted { $0.key < $1.key })")
    }
    cmd("embedded gh --version", "\(helpers)/gh", ["--version"], summarize: lines)
    cmd("embedded gh auth status", "\(helpers)/gh", ["auth", "status"])
}

/// What procs.go needs, asked in-process instead of through ps and lsof.
func processProbes() {
    let n = proc_listallpids(nil, 0)
    var pids = [pid_t](repeating: 0, count: Int(max(n, 0)) + 64)
    let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    record("proc_listallpids", got > 0, "\(got) pids")
    var cwdOK = 0, cwdDenied = 0, pathOK = 0
    for pid in pids.prefix(Int(max(got, 0))) where pid > 0 {
        var info = proc_vnodepathinfo()
        let r = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size))
        if r > 0 { cwdOK += 1 } else { cwdDenied += 1 }
        var buf = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 { pathOK += 1 }
    }
    record("proc_pidinfo cwd of other processes", cwdOK > 1, "cwd readable for \(cwdOK), denied for \(cwdDenied)")
    record("proc_pidpath of other processes", pathOK > 1, "path readable for \(pathOK) of \(got)")
    let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleURL != nil }
    record("NSWorkspace.runningApplications", !apps.isEmpty, "\(apps.count) apps with a bundle URL")
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "grant":
    grant(args.count > 1 ? Array(args.dropFirst()) : defaultGrants)
case "probe":
    record("sandboxed", ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil, "container \(NSHomeDirectory())")
    let urls = args.contains("nogrant") ? [] : resolveBookmarks()
    fileProbes()
    commandProbes()
    processProbes()
    helperProbes()
    urls.forEach { $0.stopAccessingSecurityScopedResource() }
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try! enc.encode(results), as: UTF8.self))
case "exec":
    // Runs a command inside the sandbox with the grants active, for poking at one probe.
    let urls = resolveBookmarks()
    let argv = Array(args.dropFirst())
    guard let first = argv.first else { print("usage: SandboxSpike exec tool [args...]"); exit(2) }
    let tool = first.hasPrefix("/") ? first : Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(first)").path
    let o = run(tool, Array(argv.dropFirst()), env: sandboxEnv, timeout: 300)
    print(o.out + o.err); print("exit \(o.code)")
    urls.forEach { $0.stopAccessingSecurityScopedResource() }
default:
    print("usage: SandboxSpike grant [folder...] | probe [nogrant] | exec tool [args...]")
}
