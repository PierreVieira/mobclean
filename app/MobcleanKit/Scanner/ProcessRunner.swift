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
    /// Runs it to the end. `onStderrLine` gets each line of standard error as it comes.
    func run(executable: URL, arguments: [String], environment: [String: String],
             onStderrLine: @escaping @Sendable (String) -> Void) async throws -> ProcessOutput
}

/// Runs commands with Foundation's Process.
public struct SystemProcessRunner: ProcessRunner {
    public init() {}

    public func run(executable: URL, arguments: [String], environment: [String: String],
                    onStderrLine: @escaping @Sendable (String) -> Void) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        let stdout = DataBox()
        let stderr = LineSplitter(onLine: onStderrLine)
        out.fileHandleForReading.readabilityHandler = { h in stdout.append(h.availableData) }
        err.fileHandleForReading.readabilityHandler = { h in stderr.append(h.availableData) }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in cont.resume() }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        stdout.append(out.fileHandleForReading.readDataToEndOfFile())
        stderr.append(err.fileHandleForReading.readDataToEndOfFile())
        stderr.finish()
        return ProcessOutput(status: process.terminationStatus, stdout: stdout.data, stderr: stderr.text)
    }
}

/// Bytes gathered from a pipe's handler thread.
final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ chunk: Data) {
        lock.withLock { buffer.append(chunk) }
    }

    var data: Data { lock.withLock { buffer } }
}

/// Splits a byte stream into lines, and keeps the whole text.
final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var all = Data()
    private let onLine: @Sendable (String) -> Void

    init(onLine: @escaping @Sendable (String) -> Void) {
        self.onLine = onLine
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        let lines: [String] = lock.withLock {
            all.append(chunk)
            pending.append(chunk)
            var out: [String] = []
            while let nl = pending.firstIndex(of: 0x0A) {
                out.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...nl)
            }
            return out
        }
        lines.forEach(onLine)
    }

    /// Hands over a last line with no newline.
    func finish() {
        let rest: String? = lock.withLock {
            defer { pending.removeAll() }
            return pending.isEmpty ? nil : String(decoding: pending, as: UTF8.self)
        }
        if let rest { onLine(rest) }
    }

    var text: String { lock.withLock { String(decoding: all, as: UTF8.self) } }
}
