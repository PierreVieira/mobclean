import Darwin
import Foundation

/// Why mobclean left an agent's settings as they were.
public enum SettingsProblem: Error, Hashable, Sendable {
    /// The file has an error.
    case syntax(SettingsSyntaxError)
    /// The servers are written in a way mobclean doesn't edit.
    case uneditable(line: Int)
    /// It can't be opened, or isn't a file: why, as macOS says it.
    case unreadable(String)
    /// The file, or its folder, doesn't take changes.
    case readOnly
    /// Something else wrote to it after its lines were shown.
    case changed
    /// The copy couldn't be saved, so the file wasn't touched.
    case copyFailed(String)
    case writeFailed(String)
}

/// An agent's settings file. It is read whole, and only written over the very content
/// that was read.
struct SettingsFile: Hashable, Sendable {
    struct Snapshot: Hashable, Sendable {
        /// The file itself, past any links to it.
        var target: URL
        /// Nil when there is no file yet.
        var bytes: [UInt8]?
    }

    /// What tells that a file is the same without reading it. Nil without a file.
    struct Stamp: Hashable, Sendable {
        var file: UInt64
        var size: Int64
        var seconds: Int
        var nanoseconds: Int
    }

    var stamp: Stamp? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Stamp(file: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
    }

    /// Runs between the last look at the file and its replacement. For tests.
    @TaskLocal static var beforeReplacing: (@Sendable () -> Void)?

    static let largest = 64 << 20

    var url: URL

    func read() throws(SettingsProblem) -> Snapshot {
        var link = stat()
        guard lstat(url.path, &link) == 0 else {
            guard errno == ENOENT else { throw .unreadable(Self.lastError()) }
            return Snapshot(target: url, bytes: nil)
        }
        // A link is followed to the end: replacing it would leave the real file behind.
        guard let real = realpath(url.path, nil) else { throw .unreadable(Self.lastError()) }
        defer { free(real) }
        let target = URL(fileURLWithPath: String(cString: real))
        return Snapshot(target: target, bytes: try Self.content(of: target))
    }

    private static func content(of file: URL) throws(SettingsProblem) -> [UInt8] {
        var info = stat()
        guard stat(file.path, &info) == 0 else { throw .unreadable(lastError()) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw .unreadable(String(cString: strerror(EFTYPE))) }
        guard info.st_size <= largest else { throw .unreadable(String(cString: strerror(EFBIG))) }
        do {
            return [UInt8](try Data(contentsOf: file))
        } catch {
            throw .unreadable(error.localizedDescription)
        }
    }

    /// Puts `new` in place of what `old` read, in one step, after `copy` saved it
    /// and said where. A copy of a change that wasn't made doesn't stay.
    func write(_ new: [UInt8], over old: Snapshot, copy: ([UInt8]) throws -> URL) throws(SettingsProblem) {
        var replaced = false
        var saved: URL?
        defer { if !replaced, let saved { unlink(saved.path) } }
        guard try read() == old else { throw .changed }
        let folder = old.target.deletingLastPathComponent()
        if let bytes = old.bytes {
            // Replacing a file asks only its folder: one closed to changes is respected.
            let fd = open(old.target.path, O_WRONLY | O_CLOEXEC)
            guard fd >= 0 else { throw .readOnly }
            close(fd)
            guard access(folder.path, W_OK) == 0 else { throw .readOnly }
            do { saved = try copy(bytes) } catch { throw .copyFailed(error.localizedDescription) }
        } else {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw .writeFailed(error.localizedDescription)
            }
        }
        let draft = folder.appendingPathComponent(".mobclean-\(UUID().uuidString)")
        defer { if !replaced { unlink(draft.path) } }
        try Self.create(draft, new, like: old.bytes == nil ? nil : old.target)
        Self.beforeReplacing?()
        guard try read() == old else { throw .changed }
        // A file that just appeared isn't written over.
        guard renamex_np(draft.path, old.target.path, old.bytes == nil ? UInt32(RENAME_EXCL) : 0) == 0 else {
            throw errno == EEXIST ? .changed : .writeFailed(Self.lastError())
        }
        replaced = true
    }

    /// A new file with this content, and the permissions of another: private from its first byte.
    private static func create(_ file: URL, _ bytes: [UInt8], like model: URL?) throws(SettingsProblem) {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errno == EACCES || errno == EPERM || errno == EROFS ? .readOnly : .writeFailed(lastError()) }
        defer { close(fd) }
        var done = 0
        while done < bytes.count {
            let n = bytes[done...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw .writeFailed(lastError()) }
            done += n
        }
        if let model {
            var info = stat()
            guard stat(model.path, &info) == 0 else { throw .writeFailed(lastError()) }
            // Before the mode: changing the group can clear bits of it. The user can be
            // out of the file's group; then it is the only thing that changes.
            _ = fchown(fd, uid_t.max, info.st_gid)
            let from = open(model.path, O_RDONLY | O_CLOEXEC)
            guard from >= 0 else { throw .writeFailed(lastError()) }
            defer { close(from) }
            guard fcopyfile(from, fd, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)) == 0,
                  fchmod(fd, info.st_mode & 0o7777) == 0 else { throw .writeFailed(lastError()) }
        }
        guard fsync(fd) == 0 else { throw .writeFailed(lastError()) }
    }

    private static func lastError() -> String { String(cString: strerror(errno)) }
}

/// The copies saved before each change to an agent's settings: the newest five of each
/// agent, in mobclean's folder. They can hold keys, so only the user can read them.
struct SettingsCopies: Sendable {
    static let kept = 5
    var folder: URL

    /// Where the copy is. `dropOld` comes after the change it is for.
    func save(_ bytes: [UInt8], of agent: String, fileExtension: String, now: Date = Date()) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The names sort by date. The number keeps apart two of the same millisecond.
        let time = now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true).time(includingFractionalSeconds: true).year().month().day())
            .replacingOccurrences(of: ":", with: "-")
        var n = 0
        var copy: URL
        repeat {
            copy = folder.appendingPathComponent("\(agent)_\(time)_\(n).\(fileExtension)")
            n += 1
        } while files.fileExists(atPath: copy.path)
        guard files.createFile(atPath: copy.path, contents: Data(bytes), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: copy.path])
        }
        return copy
    }

    func dropOld(of agent: String) {
        let files = FileManager.default
        let all = ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("\(agent)_") }.sorted()
        for old in all.dropLast(Self.kept) { try? files.removeItem(at: folder.appendingPathComponent(old)) }
    }
}
