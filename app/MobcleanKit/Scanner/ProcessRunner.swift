import Foundation

/// What a finished process left.
public struct ProcessOutput: Hashable, Sendable {
    public var status: Int32
    public var stdout: Data
    public var stderr: String

    public init(status: Int32, stdout: Data, stderr: String = "") {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Runs a command. A protocol so tests can stand in for the CLI.
public protocol ProcessRunner: Sendable {
    /// Runs it to the end, in `directory`. `onStderrLine` gets each line of standard
    /// error as it comes. `interrupt`, when given, can send it SIGTERM while it runs.
    func run(executable: URL, arguments: [String], environment: [String: String], directory: URL?,
             interrupt: ProcessInterrupt?, onStderrLine: @escaping @Sendable (String) -> Void) async throws -> ProcessOutput
}

extension ProcessRunner {
    func run(executable: URL, arguments: [String], environment: [String: String], directory: URL?,
             onStderrLine: @escaping @Sendable (String) -> Void) async throws -> ProcessOutput {
        try await run(executable: executable, arguments: arguments, environment: environment, directory: directory,
                      interrupt: nil, onStderrLine: onStderrLine)
    }
}

/// Asks a running process to stop, with SIGTERM: mobclean's clean then finishes the
/// item it is removing and reports. Asking before it started stops it as it starts.
/// Asking again does nothing: a second SIGTERM would stop the clean at once, in the
/// middle of an item.
public final class ProcessInterrupt: @unchecked Sendable {
    private let lock = NSLock()
    private var requested = false
    private var handler: (@Sendable () -> Void)?

    public init() {}

    public var isRequested: Bool { lock.withLock { requested } }

    public func request() {
        let h: (@Sendable () -> Void)? = lock.withLock {
            guard !requested else { return nil }
            requested = true
            return handler
        }
        h?()
    }

    /// The runner says how to stop the process; a request made before runs it now.
    func attach(_ stop: @escaping @Sendable () -> Void) {
        let now: Bool = lock.withLock {
            handler = stop
            return requested
        }
        if now { stop() }
    }
}

/// Runs commands with Foundation's Process.
public struct SystemProcessRunner: ProcessRunner {
    public init() {}

    public func run(executable: URL, arguments: [String], environment: [String: String], directory: URL?,
                    interrupt: ProcessInterrupt?, onStderrLine: @escaping @Sendable (String) -> Void) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let state = LaunchState()
        let exit = ExitSignal()
        process.terminationHandler = { _ in exit.fire() }

        return try await withTaskCancellationHandler {
            do {
                try process.run()
            } catch {
                try? out.fileHandleForReading.close()
                try? err.fileHandleForReading.close()
                throw error
            }
            // Cancelled before it started: stop it now rather than letting it run to the end.
            if state.launched() { process.terminate() }
            let box = ProcessBox(process)
            interrupt?.attach { box.terminate() }
            // One reader per pipe, started right away so a full pipe never blocks the CLI.
            // Process closed the child's ends: both reach EOF once the CLI is done.
            async let stdout = Self.readToEnd(out.fileHandleForReading)
            async let stderr = Self.readLines(err.fileHandleForReading, onLine: onStderrLine)
            let (data, text) = await (stdout, stderr)
            await exit.wait()
            return ProcessOutput(status: process.terminationStatus, stdout: data, stderr: text)
        } onCancel: {
            if state.cancel() { process.terminate() }
        }
    }

    private static func readToEnd(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let data = (try? handle.readToEnd()) ?? Data()
                try? handle.close()
                cont.resume(returning: data)
            }
        }
    }

    private static func readLines(_ handle: FileHandle, onLine: @escaping @Sendable (String) -> Void) async -> String {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let splitter = LineSplitter(onLine: onLine)
                while let chunk = try? handle.read(upToCount: 4096), !chunk.isEmpty {
                    splitter.append(chunk)
                }
                splitter.finish()
                try? handle.close()
                cont.resume(returning: splitter.text)
            }
        }
    }
}

/// A Process to signal from another thread.
final class ProcessBox: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }
    func terminate() { if process.isRunning { process.terminate() } }
}

/// Fires once when the process exits; waiting after that returns at once.
final class ExitSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiter: CheckedContinuation<Void, Never>?

    func fire() {
        let w: CheckedContinuation<Void, Never>? = lock.withLock {
            fired = true
            defer { waiter = nil }
            return waiter
        }
        w?.resume()
    }

    func wait() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let now: Bool = lock.withLock {
                if fired { return true }
                waiter = cont
                return false
            }
            if now { cont.resume() }
        }
    }
}

/// Whether a process was launched and whether its task was cancelled, so a
/// cancellation that comes before the launch still stops it.
final class LaunchState: @unchecked Sendable {
    private let lock = NSLock()
    private var isLaunched = false
    private var isCancelled = false

    /// Marks it launched; true when it was cancelled before, so it must be stopped.
    func launched() -> Bool {
        lock.withLock {
            isLaunched = true
            return isCancelled
        }
    }

    /// Marks it cancelled; true when it is running, so it must be stopped.
    func cancel() -> Bool {
        lock.withLock {
            isCancelled = true
            return isLaunched
        }
    }
}

/// Splits a byte stream into lines, and keeps the whole text. Used from one thread.
final class LineSplitter {
    private var pending = Data()
    private var all = Data()
    private let onLine: (String) -> Void

    init(onLine: @escaping (String) -> Void) {
        self.onLine = onLine
    }

    func append(_ chunk: Data) {
        all.append(chunk)
        pending.append(chunk)
        while let nl = pending.firstIndex(of: 0x0A) {
            onLine(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...nl)
        }
    }

    /// Hands over a last line with no newline.
    func finish() {
        if !pending.isEmpty { onLine(String(decoding: pending, as: UTF8.self)) }
        pending.removeAll()
    }

    var text: String { String(decoding: all, as: UTF8.self) }
}
