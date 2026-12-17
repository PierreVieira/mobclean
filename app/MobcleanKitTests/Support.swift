import Foundation
@testable import MobcleanKit

/// The fixture folders, copied into the test bundle.
enum Fixtures {
    static func url(_ name: String) -> URL {
        Bundle(for: BundleToken.self).resourceURL!.appendingPathComponent("Fixtures/\(name)", isDirectory: true)
    }

    static func data(_ name: String, _ file: String) throws -> Data {
        try Data(contentsOf: url(name).appendingPathComponent(file))
    }
}

private final class BundleToken {}

/// A process runner that answers from a script instead of running anything.
final class FakeRunner: ProcessRunner, @unchecked Sendable {
    struct Call: Equatable {
        var executable: String
        var arguments: [String]
        var directory: String?
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _environments: [[String: String]] = []
    private var _interrupts: [ProcessInterrupt?] = []
    var interrupts: [ProcessInterrupt?] { lock.withLock { _interrupts } }
    var respond: @Sendable ([String]) -> (ProcessOutput, [String])

    init(respond: @escaping @Sendable ([String]) -> (ProcessOutput, [String])) {
        self.respond = respond
    }

    convenience init(status: Int32 = 0, stdout: String, stderr: String = "", stderrLines: [String] = []) {
        self.init { _ in (ProcessOutput(status: status, stdout: Data(stdout.utf8), stderr: stderr), stderrLines) }
    }

    var calls: [Call] { lock.withLock { _calls } }
    var environments: [[String: String]] { lock.withLock { _environments } }

    func run(executable: URL, arguments: [String], environment: [String: String], directory: URL?,
             interrupt: ProcessInterrupt?, onStderrLine: @escaping @Sendable (String) -> Void) async throws -> ProcessOutput {
        lock.withLock { _interrupts.append(interrupt) }
        lock.withLock {
            _calls.append(Call(executable: executable.path, arguments: arguments, directory: directory?.path))
            _environments.append(environment)
        }
        let (out, lines) = respond(arguments)
        lines.forEach(onStderrLine)
        return out
    }
}

extension CLILocator {
    /// A locator that finds the CLI at /fake/mobclean.
    static var fake: CLILocator {
        CLILocator(environment: ["MOBCLEAN_CLI": "/fake/mobclean", "PATH": "/usr/bin", "HOME": "/nonexistent-home"],
                   isExecutable: { $0 == "/fake/mobclean" })
    }
}

/// Collects values handed to a @Sendable callback.
final class Collector<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [T] = []
    func add(_ v: T) { lock.withLock { _values.append(v) } }
    var values: [T] { lock.withLock { _values } }
}

extension ScannerClient {
    /// A clean without progress or stop, for tests that only look at the result.
    func clean(ids: [String], options: ScanOptions) async throws -> CleanResult {
        try await clean(ids: ids, options: options, stop: nil) { _ in }
    }
}
