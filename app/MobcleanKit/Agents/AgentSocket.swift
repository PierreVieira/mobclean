import Foundation
import os

/// The Unix socket `mobclean mcp` asks the app through (docs/agent-socket.md). It checks
/// who is there, reads calls, and writes what `answer` says.
final class AgentSocket: @unchecked Sendable {
    enum SocketError: Error, Hashable {
        /// Another copy of the app listens.
        case inUse
        case pathTooLong
        case system(String, Int32)
    }

    static let maxConnections = 16
    /// How long the other side has to send a whole line, or to take one.
    let patience: Duration

    private let directory: URL
    private let check: PeerCheck
    private let answer: @Sendable (AgentCall) async -> AgentReply
    private let lock = NSLock()
    private var lockFile: Int32 = -1
    private var source: DispatchSourceRead?
    private var connections = 0
    static let log = Logger(subsystem: "io.github.pierrevieira.mobclean", category: "agents")

    init(directory: URL, check: PeerCheck, patience: Duration = .seconds(10), answer: @escaping @Sendable (AgentCall) async -> AgentReply) {
        self.directory = directory
        self.check = check
        self.patience = patience
        self.answer = answer
    }

    deinit { stop() }

    var path: String { directory.appendingPathComponent("agents.sock").path }

    /// Starts to listen, unless it already does.
    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard source == nil else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw SocketError.pathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The lock, and not the socket, says whether another copy is there: it ends with
        // its process, where a crash leaves the socket behind.
        let held = Darwin.open(directory.appendingPathComponent("agents.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard held >= 0 else { throw SocketError.system("open", errno) }
        guard flock(held, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(held)
            throw error == EWOULDBLOCK ? SocketError.inUse : SocketError.system("flock", error)
        }
        do {
            source = try listen(at: address)
            lockFile = held
        } catch {
            close(held)
            throw error
        }
    }

    private func listen(at address: sockaddr_un) throws -> DispatchSourceRead {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        func failed(_ step: String) -> SocketError {
            let error = errno
            close(fd)
            return .system(step, error)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var address = address
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else { throw failed("bind") }
        // Before listen: until then nobody can connect, so it is never open to others.
        guard chmod(path, 0o600) == 0 else { throw failed("chmod") }
        guard Darwin.listen(fd, Int32(Self.maxConnections)) == 0 else { throw failed("listen") }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        source.setEventHandler { [weak self] in self?.accept(from: fd) }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard let source else { return }
        unlink(path)
        source.cancel()
        self.source = nil
        close(lockFile)
        lockFile = -1
    }

    private func accept(from listener: Int32) {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return }
        let room = lock.withLock {
            guard connections < Self.maxConnections else { return false }
            connections += 1
            return true
        }
        guard room else {
            close(fd)
            return
        }
        // A thread of its own: it blocks, and Swift's own threads must not.
        let thread = Thread { [weak self] in
            self?.serve(fd)
            close(fd)
            self?.lock.withLock { self?.connections -= 1 }
        }
        thread.name = "agents socket"
        thread.start()
    }

    /// One connection, from the greeting to the end.
    private func serve(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Every wait is a poll with an end.
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard let peer = PeerProcess(socket: fd) else { return }
        if let why = check.refusal(peer) {
            Self.log.error("refused a program on the agents' socket: \(why, privacy: .public)")
            return
        }
        let nonce = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        guard write(AgentMessage.encode(AgentMessage.Hello(nonce: nonce)), to: fd) else { return }
        var buffer = Data()
        while true {
            let line: Data
            switch readLine(from: fd, &buffer) {
            case .line(let l): line = l
            case .tooLong:
                _ = write(AgentMessage.encode(AgentReply(error: .tooLarge)), to: fd)
                return
            case .ended: return
            }
            // The socket can be handed to another program after the first check: the token is
            // the one of who used it last, and a program run in its place has another one.
            guard PeerProcess(socket: fd) == peer else { return }
            let call: AgentCall
            do {
                call = try AgentCall.parse(line, nonce: nonce)
            } catch {
                _ = write(AgentMessage.encode(AgentReply(error: error)), to: fd)
                return
            }
            guard let reply = wait(for: call, on: fd) else { return }
            var data = AgentMessage.encode(reply)
            let fits = data.count <= AgentMessage.maxReply
            if !fits { data = AgentMessage.encode(AgentReply(error: .tooLarge)) }
            guard write(data, to: fd), fits else { return }
        }
    }

    /// The answer, or nil when the other side left before it came.
    private func wait(for call: AgentCall, on fd: Int32) -> AgentReply? {
        let box = OSAllocatedUnfairLock<AgentReply?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        let task = Task { [answer] in
            let reply = await answer(call)
            box.withLock { $0 = reply }
            done.signal()
        }
        while done.wait(timeout: .now() + .milliseconds(500)) == .timedOut {
            // Nothing there yet is EAGAIN; the end is 0.
            var byte: UInt8 = 0
            let n = recv(fd, &byte, 1, MSG_PEEK)
            if n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR) {
                task.cancel()
                return nil
            }
        }
        return box.withLock { $0 }
    }

    private enum Read {
        case line(Data)
        case tooLong
        /// It hung up, broke, or took too long.
        case ended
    }

    private func readLine(from fd: Int32, _ buffer: inout Data) -> Read {
        let end = ContinuousClock.now + patience
        var chunk = [UInt8](repeating: 0, count: 16 << 10)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                return line.count > AgentMessage.maxCall ? .tooLong : .line(line)
            }
            if buffer.count > AgentMessage.maxCall { return .tooLong }
            guard ready(fd, POLLIN, until: end) else { return .ended }
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { buffer.append(contentsOf: chunk[0..<n]) } else if n == 0 || (errno != EAGAIN && errno != EINTR) { return .ended }
        }
    }

    private func write(_ data: Data, to fd: Int32) -> Bool {
        let end = ContinuousClock.now + patience
        var sent = 0
        while sent < data.count {
            guard ready(fd, POLLOUT, until: end) else { return false }
            let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + sent, data.count - sent) }
            if n > 0 { sent += n } else if errno != EAGAIN && errno != EINTR { return false }
        }
        return true
    }

    private func ready(_ fd: Int32, _ event: Int32, until end: ContinuousClock.Instant) -> Bool {
        while true {
            let left = end - .now
            guard left > .zero else { return false }
            var p = pollfd(fd: fd, events: Int16(event), revents: 0)
            let n = poll(&p, 1, Int32(left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000) + 1)
            if n > 0 { return true }
            if n < 0 && errno != EINTR { return false }
        }
    }
}
