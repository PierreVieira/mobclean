import Foundation

/// A line of what mobclean writes to an agent's settings, as the user sees it before.
public struct SettingsLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case same, added, removed }
    public var kind: Kind
    public var text: String

    init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }

    /// What changes from some lines to others: the ones they start and end with stay.
    static func changes(from old: [String], to new: [String]) -> [SettingsLine] {
        var head = 0
        while head < min(old.count, new.count), old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < min(old.count, new.count) - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        return old.prefix(head).map { .init(.same, $0) }
            + old[head..<(old.count - tail)].map { .init(.removed, $0) }
            + new[head..<(new.count - tail)].map { .init(.added, $0) }
            + old.suffix(tail).map { .init(.same, $0) }
    }
}

/// Why a settings file can't be read, and where.
public struct SettingsSyntaxError: Error, Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        case expectedComma, trailingComma, comment, unfinishedText, endsEarly, notUTF8, unexpected, tooDeep
        case repeated(String)
    }

    /// Counted from 1.
    public var line: Int
    public var reason: Reason
}

/// The settings are fine, but `mobclean` is in them in a way the app doesn't edit.
struct UneditableEntry: Error, Hashable { var line: Int }

/// What an agent's settings start for mobclean.
struct ServerEntry: Hashable, Sendable {
    /// The name of the server in every agent's settings.
    static let name = "mobclean"
    var command: String
    var arguments: [String]
}

/// The `mobclean` server a settings file has.
struct FoundEntry: Hashable {
    /// Nil when it isn't text, or isn't there: a remote server, say.
    var command: String?
    var arguments: [String]?
    /// As it is in the file, without the indentation it starts with.
    var lines: [String]
}

/// Pieces of a text to replace, by byte.
struct SettingsChange: Hashable {
    struct Edit: Hashable {
        var range: Range<Int>
        var text: String
    }

    var edits: [Edit]
    var lines: [SettingsLine] = []

    func applied(to bytes: [UInt8]) -> [UInt8] {
        var out = bytes
        for e in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) { out.replaceSubrange(e.range, with: Array(e.text.utf8)) }
        return out
    }
}

/// An agent's settings, read to change only the `mobclean` server: every other byte stays.
protocol SettingsDocument {
    init(_ bytes: [UInt8]) throws
    var entry: FoundEntry? { get }
    /// Adds the server, or puts it in place of the one that is there.
    func setting(_ new: ServerEntry) -> SettingsChange
    /// Points the server to another command. What else it has stays.
    func moving(to command: String) -> SettingsChange?
    func removing() -> SettingsChange?
}

/// Reading a text byte by byte.
struct ByteReader {
    let bytes: [UInt8]
    var at = 0
    static let deepest = 200

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        guard String(validating: bytes, as: UTF8.self) != nil else { throw SettingsSyntaxError(line: 1, reason: .notUTF8) }
        // A byte order mark stays where it is.
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { at = 3 }
    }

    var next: UInt8? { at < bytes.count ? bytes[at] : nil }

    func has(_ text: StaticString) -> Bool {
        let n = text.utf8CodeUnitCount
        guard at + n <= bytes.count else { return false }
        return (0..<n).allSatisfy { bytes[at + $0] == text.utf8Start[$0] }
    }

    mutating func take(_ c: Character) -> Bool {
        guard next == c.asciiValue else { return false }
        at += 1
        return true
    }

    func line(of offset: Int) -> Int { 1 + bytes[..<min(offset, bytes.count)].count { $0 == 0x0A } }
    func error(_ reason: SettingsSyntaxError.Reason, at offset: Int? = nil) -> SettingsSyntaxError {
        SettingsSyntaxError(line: line(of: offset ?? at), reason: reason)
    }

    /// What isn't what should come next.
    func surprise() -> SettingsSyntaxError {
        next == nil ? error(.endsEarly) : has("//") || has("/*") ? error(.comment) : error(.unexpected)
    }

    func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    /// The spaces before `offset`, when nothing else is before it in its line.
    func indent(before offset: Int) -> String? {
        var i = offset
        while i > 0, bytes[i - 1] == 0x20 || bytes[i - 1] == 0x09 { i -= 1 }
        return i > 0 && bytes[i - 1] == 0x0A ? text(i..<offset) : nil
    }

    /// What this text ends its lines with.
    var newline: String {
        guard let i = bytes.firstIndex(of: 0x0A), i > 0 else { return "\n" }
        return bytes[i - 1] == 0x0D ? "\r\n" : "\n"
    }

    /// The lines of a piece, without line endings and without `indent`.
    func lines(_ range: Range<Int>, indent: String = "") -> [String] {
        Self.lines(text(range), indent: indent)
    }

    static func lines(_ text: String, indent: String = "") -> [String] {
        text.split(omittingEmptySubsequences: false) { $0.isNewline }
            .map { $0.hasPrefix(indent) ? String($0.dropFirst(indent.count)) : String($0) }
    }
}
