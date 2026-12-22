import Foundation

/// Hands events to `mobclean-usage.app`, the program inside mobclean that has Google's
/// Firebase SDK, one line of JSON each on its standard input.
///
/// Why a program apart: mobclean can't be sandboxed, and outside the sandbox the SDK keeps
/// its data in a folder every such app shares, where each one erases the others'. The helper
/// is sandboxed, so it has a folder of its own, and Google's code can't read the user's files.
public final class UsageHelper: UsageSink, @unchecked Sendable {
    /// From the app's bundle.
    public static let inBundle = "Contents/Helpers/mobclean-usage.app"

    private let executable: URL
    /// Everything below is used only on this queue: a slow helper never holds the app.
    private let queue = DispatchQueue(label: "mobclean.usage")
    private var process: Process?
    private var pipe: Pipe?
    /// A helper that keeps dying isn't started forever.
    private var startsLeft = maxStarts
    private static let maxStarts = 3

    /// The helper inside this app; nil in a build without the Firebase project's settings,
    /// which has nowhere to send to.
    public static func bundled(in app: URL = Bundle.main.bundleURL) -> UsageHelper? {
        let contents = app.appendingPathComponent(inBundle).appendingPathComponent("Contents")
        let executable = contents.appendingPathComponent("MacOS/mobclean-usage")
        let files = FileManager.default
        guard files.fileExists(atPath: contents.appendingPathComponent("Resources/GoogleService-Info.plist").path),
              files.isExecutableFile(atPath: executable.path) else { return nil }
        return UsageHelper(executable: executable)
    }

    init(executable: URL) { self.executable = executable }

    public func send(_ event: UsageEvent) {
        guard let line = try? JSONEncoder().encode(event) else { return }
        queue.async { self.write(line) }
    }

    public func forget() {
        queue.async {
            // Turning it off must always work, however many helpers were started before.
            self.startsLeft = Self.maxStarts
            self.write(Data(#"{"forget":true}"#.utf8))
            // It ends when its input does; the next event starts another.
            self.close()
        }
    }

    /// Waits until everything asked for so far was written.
    func flush() { queue.sync {} }

    private func close() {
        try? pipe?.fileHandleForWriting.close()
        pipe = nil
        process = nil
    }

    private func write(_ line: Data) {
        if process?.isRunning != true { start() }
        guard let fd = pipe?.fileHandleForWriting.fileDescriptor else { return }
        let bytes = line + Data("\n".utf8)
        // A line this short goes whole or not at all. One that doesn't is a lost count.
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    private func start() {
        close()
        guard startsLeft > 0 else { return }
        startsLeft -= 1
        let process = Process(), pipe = Pipe()
        process.executableURL = executable
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        // Not the user's environment, which can hold keys.
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        let fd = pipe.fileHandleForWriting.fileDescriptor
        // A helper that died must not end the app with SIGPIPE, nor a stuck one hold it.
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        do {
            try process.run()
            self.process = process
            self.pipe = pipe
        } catch {}
    }
}
