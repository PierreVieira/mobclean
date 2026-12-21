import Foundation
import Testing
@testable import MobcleanKit

/// A folder with a short path: a socket's has to fit in 103 bytes.
private final class ShortFolder: Sendable {
    let url = URL(fileURLWithPath: "/tmp/mobclean-\(UUID().uuidString.prefix(8))", isDirectory: true)
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// The other end of the socket, as `mobclean mcp` is. Blocking, with a limit.
private final class Server: @unchecked Sendable {
    let fd: Int32
    private var buffer = Data()

    init?(_ path: String) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let ok = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { close(fd); return nil }
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { close(fd) }

    func send(_ text: String) { _ = text.utf8.withContiguousStorageIfAvailable { write(fd, $0.baseAddress!, $0.count) } }

    /// The next line; nil when the app hung up.
    func line() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let i = buffer.firstIndex(of: 0x0A) {
                defer { buffer = Data(buffer[buffer.index(after: i)...]) }
                return Data(buffer[..<i])
            }
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }

    func hello() -> String? { line().flatMap { try? JSONDecoder().decode(AgentMessage.Hello.self, from: $0).nonce } }

    func reply() -> AgentReply? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return line().flatMap { try? decoder.decode(AgentReply.self, from: $0) }
    }

    func ask(_ nonce: String, _ rest: String) -> AgentReply? {
        send(#"{"v":1,"nonce":"\#(nonce)",\#(rest)}"# + "\n")
        return reply()
    }
}

private let anyone = PeerCheck { _ in nil }

@Suite struct AgentSocketTests {
    private let folder = ShortFolder()

    private func listening(_ check: PeerCheck = anyone, patience: Duration = .seconds(5),
                           answer: @escaping @Sendable (AgentCall) async -> AgentReply = { _ in AgentReply(error: .unknownRequest) }) throws -> AgentSocket {
        let s = AgentSocket(directory: folder.url, check: check, patience: patience, answer: answer)
        try s.start()
        return s
    }

    @Test func answersCallsInOrder() throws {
        let seen = Collector<AgentCall>()
        let s = try listening { call in
            seen.add(call)
            return AgentReply(error: .unknownRequest)
        }
        defer { s.stop() }
        let server = try #require(Server(s.path))
        let nonce = try #require(server.hello())
        #expect(server.ask(nonce, #""op":"clean","connection":"codex","ids":["aaaaaaaaaaaa"]"#)?.error == .unknownRequest)
        #expect(server.ask(nonce, #""op":"status","connection":"codex","request_id":"req-01234567","wait_ms":999999999"#)?.error == .unknownRequest)
        #expect(seen.values == [AgentCall(connection: "codex", operation: .clean(ids: ["aaaaaaaaaaaa"])),
                                AgentCall(connection: "codex", operation: .status(requestID: "req-01234567", wait: .seconds(60)))])
    }

    @Test func onlyTheUserCanOpenIt() throws {
        let s = try listening()
        defer { s.stop() }
        var st = stat()
        #expect(lstat(s.path, &st) == 0 && st.st_mode & 0o777 == 0o600 && st.st_mode & S_IFMT == S_IFSOCK)
    }

    @Test func malformedCallsAreRefusedAndHungUpOn() throws {
        let s = try listening { _ in
            Issue.record("a bad call was answered")
            return AgentReply(error: .unknownRequest)
        }
        defer { s.stop() }
        let good = #""op":"clean","connection":"codex","ids":["aaaaaaaaaaaa"]"#
        for bad in ["x", "", "[]", "{}", #"{"v":1,"nonce":"NONCE","op":"approve","connection":"codex","request_id":"req-01234567"}"#,
                    #"{"v":2,"nonce":"NONCE",\#(good)}"#, #"{"v":1,"nonce":"other",\#(good)}"#, #"{"v":1,\#(good)}"#,
                    #"{"v":1,"nonce":"NONCE","op":"clean","connection":"codex","ids":[]}"#,
                    #"{"v":1,"nonce":"NONCE","op":"clean","connection":"codex","ids":["aaaaaaaaaaaa","aaaaaaaaaaaa"]}"#,
                    #"{"v":1,"nonce":"NONCE","op":"clean","connection":"codex","ids":["aaaaaaaaaaaa=REMOVE:pr_merged"]}"#,
                    #"{"v":1,"nonce":"NONCE","op":"clean","connection":"Codex\n","ids":["aaaaaaaaaaaa"]}"#,
                    #"{"v":1,"nonce":"NONCE","op":"status","connection":"codex"}"#] {
            let server = try #require(Server(s.path))
            let nonce = try #require(server.hello())
            server.send(bad.replacingOccurrences(of: "NONCE", with: nonce) + "\n")
            #expect(server.reply()?.error?.code == "bad_message", "\(bad)")
            #expect(server.line() == nil, "\(bad)")
        }
    }

    @Test func tooManyIDsAndTooLongLines() throws {
        let many = (0...AgentMessage.maxIDs).map { "\"" + String(format: "%012x", $0) + "\"" }.joined(separator: ",")
        #expect(throws: AgentError.self) {
            try AgentCall.parse(Data(#"{"v":1,"nonce":"n","op":"clean","connection":"codex","ids":[\#(many)]}"#.utf8), nonce: "n")
        }
        let s = try listening()
        defer { s.stop() }
        let server = try #require(Server(s.path))
        #expect(server.hello() != nil)
        // With no end in sight, and without waiting for one.
        server.send(String(repeating: "a", count: AgentMessage.maxCall + 1))
        #expect(server.reply()?.error == .tooLarge)
        #expect(server.line() == nil)
    }

    @Test func aPeerWithTheWrongSignatureHearsNothing() throws {
        let s = try listening(PeerCheck { _ in "wrong" }) { _ in
            Issue.record("it was answered")
            return AgentReply(error: .unknownRequest)
        }
        defer { s.stop() }
        let server = try #require(Server(s.path))
        server.send("{}\n")
        #expect(server.line() == nil)
    }

    @Test func aSilentOrSlowPeerIsLeft() throws {
        let s = try listening(patience: .milliseconds(200))
        defer { s.stop() }
        let server = try #require(Server(s.path))
        #expect(server.hello() != nil)
        server.send("{")
        #expect(server.line() == nil)
    }

    @Test func leavingCancelsTheWaitOnly() async throws {
        let canceled = Collector<Bool>()
        let s = try listening { _ in
            try? await Task.sleep(for: .seconds(20))
            canceled.add(Task.isCancelled)
            return AgentReply(error: .unknownRequest)
        }
        defer { s.stop() }
        do {
            let server = try #require(Server(s.path))
            let nonce = try #require(server.hello())
            server.send(#"{"v":1,"nonce":"\#(nonce)","op":"status","connection":"codex","request_id":"req-01234567"}"# + "\n")
            try await Task.sleep(for: .milliseconds(100))
        }
        for _ in 0..<200 where canceled.values.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(canceled.values == [true])
        // And others are served.
        #expect(Server(s.path)?.hello() != nil)
    }

    @Test func severalAtOnceUpToALimit() throws {
        let s = try listening()
        defer { s.stop() }
        let servers = (0..<AgentSocket.maxConnections).compactMap { _ in Server(s.path) }
        let nonces = servers.compactMap { $0.hello() }
        #expect(Set(nonces).count == AgentSocket.maxConnections)
        #expect(Server(s.path)?.hello() == nil)
        for (server, nonce) in zip(servers, nonces) {
            #expect(server.ask(nonce, #""op":"status","connection":"codex","request_id":"req-01234567""#)?.error == .unknownRequest)
        }
    }

    @Test func aSocketLeftByACrashIsReplaced() throws {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        // Anything in its place goes, a link's target not included.
        let target = folder.url.appendingPathComponent("target")
        try Data("keep".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("agents.sock"), withDestinationURL: target)
        let s = try listening()
        defer { s.stop() }
        #expect(Server(s.path)?.hello() != nil)
        #expect(try Data(contentsOf: target) == Data("keep".utf8))
    }

    @Test func theSecondCopyWaitsForTheFirst() throws {
        let first = try listening()
        let second = AgentSocket(directory: folder.url, check: anyone) { _ in AgentReply(error: .notReady) }
        #expect(throws: AgentSocket.SocketError.inUse) { try second.start() }
        // Trying did not break the first.
        #expect(Server(first.path)?.hello() != nil)
        first.stop()
        #expect(Server(first.path) == nil)
        try second.start()
        #expect(Server(first.path)?.hello() != nil)
        second.stop()
    }

    @Test func aLongPathIsAnError() {
        let long = folder.url.appendingPathComponent(String(repeating: "a", count: 90))
        #expect(throws: AgentSocket.SocketError.pathTooLong) {
            try AgentSocket(directory: long, check: anyone) { _ in AgentReply(error: .notReady) }.start()
        }
    }
}

@Suite struct PeerCheckTests {
    private let folder = ShortFolder()

    /// The other end is this test's own process, whose program is Apple's xctest.
    private func myself() throws -> PeerProcess {
        var fds: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer { fds.forEach { close($0) } }
        return try #require(PeerProcess(socket: fds[0]))
    }

    @Test func theSameCodePassesAndAnotherDoesNot() throws {
        let me = try myself()
        #expect(me.user == geteuid())
        let program = try #require(Bundle.main.executableURL)
        #expect(PeerCheck.refusal(of: me, requirement: try PeerCheck.codeHash(of: program)) == nil)
        #expect(PeerCheck.refusal(of: me, requirement: try PeerCheck.codeHash(of: URL(fileURLWithPath: "/bin/ls"))) != nil)
        #expect(PeerCheck.refusal(of: me, requirement: PeerCheck.developerID(team: "ABCDE12345")) != nil)
        // A requirement that can't be read lets nobody in.
        #expect(PeerCheck.refusal(of: me, requirement: "") != nil)
        #expect(PeerCheck.refusal(of: me, requirement: "nonsense (") != nil)
        // Nor does a helper that isn't there.
        #expect(PeerCheck.bundled(helper: folder.url.appendingPathComponent("no")).refusal(me) != nil)
    }

    /// What the check after each message counts on.
    @Test func theTokenIsOfWhoUsedTheSocketLast() throws {
        var fds: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer { fds.forEach { close($0) } }
        let before = PeerProcess(socket: fds[0])
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sh")
        // It stays until it is read from: the token is of a process that is running.
        other.arguments = ["-c", "echo x; read line"]
        other.standardOutput = FileHandle(fileDescriptor: fds[1], closeOnDealloc: false)
        let input = Pipe()
        other.standardInput = input
        try other.run()
        var byte: UInt8 = 0
        #expect(read(fds[0], &byte, 1) == 1)
        #expect(PeerProcess(socket: fds[0]) != before)
        try input.fileHandleForWriting.close()
        other.waitUntilExit()
    }

    @Test func anOldTokenOfThisPidIsAnotherProcess() throws {
        var data = try myself().token
        // The pid's version, the last of the token's eight numbers.
        data[data.count - 4] &-= 1
        var code: SecCode?
        #expect(SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) != errSecSuccess)
    }
}

@MainActor
@Suite struct AgentStoreTests {
    private let folder = ShortFolder()
    private var file: URL { folder.url.appendingPathComponent("agents.json") }

    @Test func startsEmptyAndKeepsWhatIsConnected() throws {
        let store = AgentStore(directory: folder.url)
        #expect(store.connections.isEmpty && !store.isUnreadable)
        var gone: [String] = []
        store.onDisconnect = { gone.append($0) }
        try store.connect(claude)
        try store.connect(codex)
        try store.connect(AgentConnection(id: "codex", name: "Codex 2"))
        try store.setScan(folders: ["~/a"], devicePrefixes: [])
        #expect(AgentStore(directory: folder.url).connections.map(\.name) == ["Claude Code", "Codex 2"])
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        try store.disconnect("codex")
        #expect(gone == ["codex"] && store.connection("codex") == nil)
        for bad in ["", "Codex", "a b", "codex\n", "-a", String(repeating: "a", count: 65)] {
            #expect(throws: AgentStore.StoreError.invalidID(bad)) { try store.connect(AgentConnection(id: bad, name: "x")) }
        }
    }

    @Test(arguments: ["{", "[]", #"{"version":2,"connections":[{"id":"codex","name":"Codex"}],"scan":{"folders":[],"device_prefixes":[]}}"#])
    func aDamagedFileLetsNobodyInAndIsLeftAlone(text: String) throws {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        let store = AgentStore(directory: folder.url)
        #expect(store.isUnreadable && store.connections.isEmpty)
        #expect(throws: AgentStore.StoreError.unreadable) { try store.connect(claude) }
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }

    @Test func onlyTheVersionMustBeInTheFile() throws {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data(#"{"version":1,"connections":[{"id":"codex","name":"Codex"}],"scan":{}}"#.utf8).write(to: file)
        #expect(AgentStore(directory: folder.url).connections == [codex])
        try Data(#"{"version":1}"#.utf8).write(to: file)
        #expect(!AgentStore(directory: folder.url).isUnreadable)
    }

    /// The same messages the command's tests read (internal/applink).
    @Test func sharedFixture() throws {
        let all = try #require(JSONSerialization.jsonObject(with: Fixtures.data("agents", "messages.json")) as? [String: Any])
        func data(_ v: Any?) throws -> Data { try JSONSerialization.data(withJSONObject: #require(v)) }
        func same(_ v: some Encodable, _ raw: Any?) throws {
            #expect(try JSONSerialization.jsonObject(with: AgentMessage.encode(v)) as? NSDictionary == raw as? NSDictionary)
        }
        let nonce = try JSONDecoder().decode(AgentMessage.Hello.self, from: data(all["hello"])).nonce
        try same(AgentMessage.Hello(nonce: nonce), all["hello"])
        let calls = try #require(all["calls"] as? [Any]).map { try AgentCall.parse(data($0), nonce: nonce) }
        #expect(calls.map(\.operation) == [.clean(ids: ["7f263ec25c13", "76e3f6c8e293"]), .status(requestID: "req-0123456789abcdef", wait: .seconds(45)),
                                          .bringBack(.restore, id: "1cee96f1c153"), .bringBack(.recreate, id: "56dfee93291d")])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for raw in try #require(all["replies"] as? [Any]) { try same(decoder.decode(AgentReply.self, from: data(raw)), raw) }
        try same(JSONDecoder().decode(AgentStore.File.self, from: data(all["settings"])), all["settings"])
    }
}

@MainActor
@Suite struct AgentServiceTests {
    private let folder = ShortFolder()
    private let scanner = StubScanner()
    private let preferences = Preferences(defaults: UserDefaults(suiteName: "agents-\(UUID())")!)

    private func service() -> AgentService {
        AgentService(scanner: scanner, preferences: preferences, directory: folder.url, check: anyone, retry: .milliseconds(20))
    }

    @Test func eachCallIsCheckedAgainstTheConnections() async throws {
        let s = service()
        let ask = AgentCall(connection: "claude-code", operation: .clean(ids: [AgentRequestTests.safe.id]))
        #expect(await s.answer(ask).error == .notReady)
        preferences.onboarded = true
        #expect(await s.answer(ask).error == .notConnected("claude-code"))
        try s.store.connect(claude)
        await scanner.set(scan: .success(ScanReport(items: [AgentRequestTests.safe])))
        let id = try #require(await s.answer(ask).request?.id)
        let status = AgentCall(connection: "claude-code", operation: .status(requestID: id, wait: .zero))
        await s.requests.idle()
        #expect(await s.answer(status).request?.state == "waiting")
        // Another connection doesn't see it.
        try s.store.connect(codex)
        #expect(await s.answer(AgentCall(connection: "codex", operation: .status(requestID: id, wait: .zero))).error == .unknownRequest)
        try s.store.disconnect("claude-code")
        #expect(s.requests.request(id)?.state == .canceled)
        #expect(await s.answer(status).error == .notConnected("claude-code"))
        #expect(await scanner.approvals.isEmpty)
    }

    /// Another copy of the app, or an edit, took the connection away.
    @Test func aConnectionGoneFromTheFileCantBeApproved() async throws {
        preferences.onboarded = true
        let s = service()
        try s.store.connect(claude)
        await scanner.set(scan: .success(ScanReport(items: [AgentRequestTests.safe])))
        let id = try #require(await s.answer(AgentCall(connection: "claude-code", operation: .clean(ids: [AgentRequestTests.safe.id]))).request?.id)
        await s.requests.idle()
        #expect(s.requests.request(id)?.state == .waiting)
        try AgentStore(directory: folder.url).disconnect("claude-code")
        #expect(!s.requests.approve(id))
        #expect(s.requests.request(id)?.state == .canceled)
        #expect(await scanner.approvals.isEmpty)
    }

    @Test func aWholeRequestOverTheSocket() async throws {
        preferences.onboarded = true
        preferences.projectFolders = ["~/Code"]
        let s = service()
        try s.store.connect(claude)
        await scanner.set(scan: .success(ScanReport(items: [AgentRequestTests.safe])))
        s.start()
        while s.status != .listening { try await Task.sleep(for: .milliseconds(5)) }
        // A second copy of the app takes over when this one quits.
        let other = service()
        other.start()
        while other.status != .anotherCopy { try await Task.sleep(for: .milliseconds(5)) }

        let path = folder.url.appendingPathComponent("agents.sock").path
        let answer = Task.detached { () -> (AgentReply?, AgentReply?) in
            guard let server = Server(path), let nonce = server.hello() else { return (nil, nil) }
            let first = server.ask(nonce, #""op":"clean","connection":"claude-code","ids":["aaaaaaaaaaaa"]"#)
            let id = first?.request?.id ?? ""
            return (first, server.ask(nonce, #""op":"status","connection":"claude-code","request_id":"\#(id)","wait_ms":4000"#))
        }
        while s.requests.waiting.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        s.requests.deny(s.requests.waiting[0].id)
        let (first, last) = await answer.value
        #expect(["checking", "waiting"].contains(first?.request?.state) && last?.request?.state == "denied")
        await s.requests.idle()
        #expect(await scanner.approvals.isEmpty)

        // Folders chosen later reach the file too.
        preferences.projectFolders = ["~/Code", "~/Work"]
        let file = folder.url.appendingPathComponent("agents.json")
        for _ in 0..<200 where try !String(contentsOf: file, encoding: .utf8).contains("~/Work") { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try String(contentsOf: file, encoding: .utf8).contains("~/Work"))

        s.stop()
        while other.status != .listening { try await Task.sleep(for: .milliseconds(5)) }
        other.stop()
        #expect(other.status == .off)
    }

    @Test func theFolderFollowsTheEnvironment() {
        #expect(MobcleanFolder.url(environment: ["MOBCLEAN_HOME": "/x"]).path == "/x")
        #expect(MobcleanFolder.url(environment: ["HOME": "/Users/me"]).path == "/Users/me/Library/Application Support/mobclean")
    }
}
