// SandboxSpike: a throwaway App Sandbox app that measures what mobclean could do
// from the Mac App Store. Run it through ../run.sh, never by hand.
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

struct Probe: Codable { let name: String; let ok: Bool; let detail: String }
var results: [Probe] = []

func record(_ name: String, _ ok: Bool, _ detail: String) {
    let d = detail.trimmingCharacters(in: .whitespacesAndNewlines)
    results.append(Probe(name: name, ok: ok, detail: String(d.prefix(400))))
}

/// Runs a tool and returns (exit status, stdout+stderr). -1 means it never started.
func run(_ path: String, _ args: [String], cwd: String? = nil, env extra: [String: String] = [:], timeout: TimeInterval = 60) -> (Int32, String) {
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
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    let deadline = Date().addingTimeInterval(timeout)
    var data = Data()
    let reader = DispatchQueue(label: "read")
    let done = DispatchSemaphore(value: 0)
    reader.async { data = pipe.fileHandleForReading.readDataToEndOfFile(); done.signal() }
    while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    if p.isRunning { p.terminate(); return (-2, "timed out") }
    done.wait()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func cmd(_ name: String, _ path: String, _ args: [String], cwd: String? = nil, summarize: ((String) -> String)? = nil) {
    let (code, out) = run(path, args, cwd: cwd)
    let shown = code == 0 ? (summarize?(out) ?? out) : out
    record(name, code == 0, "exit \(code): \(shown)")
}

func lines(_ s: String) -> String { "\(s.split(separator: "\n").count) lines; first: \(s.split(separator: "\n").first ?? "")" }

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
    do { try fm.trashItem(at: URL(fileURLWithPath: trash), resultingItemURL: nil); record("trash \(trash)", true, "moved to Trash") }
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
    let xcodeGit = "/Applications/Xcode.app/Contents/Developer/usr/bin/git"
    let cltGit = "/Library/Developer/CommandLineTools/usr/bin/git"
    cmd("git via /usr/bin shim", "/usr/bin/git", ["--version"])
    cmd("git from Xcode.app", xcodeGit, ["--version"])
    cmd("git from CommandLineTools", cltGit, ["--version"])
    cmd("xcode-select -p", "/usr/bin/xcode-select", ["-p"])
    cmd("git worktree list", xcodeGit, ["-C", fixtureRepo, "worktree", "list", "--porcelain"], summarize: lines)
    cmd("git status in worktree", xcodeGit, ["-C", "\(fixtureRepo)-wt", "status", "--porcelain"])
    cmd("git worktree remove", xcodeGit, ["-C", fixtureRepo, "worktree", "remove", "--force", "--force", "\(fixtureRepo)-wt"])
    cmd("git fetch https", xcodeGit, ["-C", fixtureRepo, "fetch", "--quiet", "https-origin"])
    cmd("git fetch ssh", xcodeGit, ["-C", fixtureRepo, "fetch", "--quiet", "ssh-origin"])
    cmd("xcrun simctl list (shim)", "/usr/bin/xcrun", ["simctl", "list", "devices", "--json"], summarize: lines)
    let simctl = "/Applications/Xcode.app/Contents/Developer/usr/bin/simctl"
    cmd("simctl list (direct)", simctl, ["list", "devices", "--json"], summarize: lines)
    let udid = (try? String(contentsOfFile: "\(fixtureRepo)/.spike-sim-udid", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "none"
    cmd("simctl delete (direct)", simctl, ["delete", udid])
    cmd("mdfind whole Mac", "/usr/bin/mdfind", ["kMDItemFSName == 'gradle-wrapper.properties'"], summarize: lines)
    cmd("mdfind -onlyin projects", "/usr/bin/mdfind", ["-onlyin", "\(home)/StudioProjects", "kMDItemFSName == 'gradle-wrapper.properties'"], summarize: lines)
    cmd("lsof cwd of all processes", "/usr/sbin/lsof", ["-a", "-d", "cwd", "-F", "pcn"], summarize: lines)
    cmd("ps -axo command", "/bin/ps", ["-axo", "pid=,command="], summarize: lines)
    cmd("du -sk ~/.gradle", "/usr/bin/du", ["-sk", "\(home)/.gradle"])
    cmd("plutil Xcode Info.plist", "/usr/bin/plutil", ["-extract", "CFBundleShortVersionString", "raw", "-o", "-", "/Applications/Xcode.app/Contents/Info.plist"])
    cmd("gh --version", "/opt/homebrew/bin/gh", ["--version"], summarize: lines)
    cmd("gh auth status", "/opt/homebrew/bin/gh", ["auth", "status"])
    cmd("gh pr list", "/opt/homebrew/bin/gh", ["pr", "list", "-R", "PierreVieira/mobclean", "--state", "all", "--limit", "1"])
    cmd("child rm -rf in grant", "/bin/rm", ["-rf", "\(fixtureRepo)/child-delete"])
}

func helperProbes() {
    let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path
    let helper = "\(helpers)/mobclean"
    cmd("helper mobclean version", helper, ["version"])
    // The CLI as it is today (HOME is the container, git/xcrun come from PATH), then as it
    // would need to run: the real home, and Xcode's own git and simctl ahead of the /usr/bin shims.
    let fixed = ["HOME": home, "GIT_CONFIG_GLOBAL": "/dev/null", "PATH": "/Applications/Xcode.app/Contents/Developer/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
    for (label, env) in [("as is", [String: String]()), ("real HOME, Xcode git first", fixed)] {
        let (code, out) = run(helper, ["scan", "--json", "--all", "--scan-dir", "\(home)/StudioProjects"], env: env, timeout: 300)
        var counts: [String: Int] = [:]
        if let start = out.firstIndex(of: "["), let data = String(out[start...]).data(using: .utf8),
           let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for i in items { counts["\(i["category"] ?? "?")/\(i["verdict"] ?? "?")", default: 0] += 1 }
        }
        record("helper mobclean scan --json --all (\(label))", code == 0 && !counts.isEmpty, "exit \(code); items: \(counts.sorted { $0.key < $1.key })")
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
    let fixed = ["HOME": home, "GIT_CONFIG_GLOBAL": "/dev/null", "PATH": "/Applications/Xcode.app/Contents/Developer/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
    let argv = Array(args.dropFirst())
    let tool = argv[0].hasPrefix("/") ? argv[0] : Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(argv[0])").path
    let (code, out) = run(tool, Array(argv.dropFirst()), env: fixed, timeout: 300)
    print(out); print("exit \(code)")
    urls.forEach { $0.stopAccessingSecurityScopedResource() }
default:
    print("usage: SandboxSpike grant [folder...] | probe [nogrant] | exec tool [args...]")
}
