import Foundation

/// Settings with a `[mcp_servers.mobclean]` table, as Codex has them. Only that table's
/// text is ever written: the rest, comments included, stays as it is.
struct TOMLSettings: SettingsDocument {
    private indirect enum Value {
        case string(String)
        case list([Value])
        case table
        case other
    }

    private struct Table {
        var path: [String]
        var isList: Bool
        /// From its header to its last key, with their line endings.
        var range: Range<Int>
    }

    private struct Pair {
        /// With the names of the table it is in.
        var path: [String]
        var table: Int?
        var start: Int
        var range: Range<Int>
        var value: Value
    }

    private static let servers = "mcp_servers"
    private static let own = [servers, ServerEntry.name]

    private let reader: ByteReader
    /// Our table and the ones under it, in the file's order.
    private let sections: [Range<Int>]
    private let command: (text: String, range: Range<Int>)?
    private let arguments: [String]?

    init(_ bytes: [UInt8]) throws {
        var r = try ByteReader(bytes)
        let (tables, pairs) = try Self.read(&r)
        reader = r
        var ours = Set<Int>()
        for (i, t) in tables.enumerated() where t.path.starts(with: Self.own) || t.path == [Self.servers] && t.isList {
            guard !t.isList else { throw UneditableEntry(line: r.line(of: t.range.lowerBound)) }
            ours.insert(i)
        }
        // `mcp_servers = {…}`, or `mobclean = {…}` under another header.
        for p in pairs where p.path == [Self.servers] || p.path.starts(with: Self.own) {
            guard let table = p.table, ours.contains(table) else { throw UneditableEntry(line: r.line(of: p.start)) }
        }
        sections = ours.sorted().map { tables[$0].range }
        let direct = pairs.filter { p in p.table.map { tables[$0].path == Self.own } ?? false }
        command = direct.first { $0.path == Self.own + ["command"] }.flatMap { p in
            if case .string(let s) = p.value { (s, p.range) } else { nil }
        }
        arguments = direct.first { $0.path == Self.own + ["args"] }.flatMap { p in
            guard case .list(let all) = p.value else { return nil }
            let texts = all.compactMap { v -> String? in if case .string(let s) = v { s } else { nil } }
            return texts.count == all.count ? texts : nil
        }
    }

    var entry: FoundEntry? {
        sections.isEmpty ? nil : FoundEntry(command: command?.text, arguments: arguments, lines: lines(sections.map(reader.text).joined()))
    }

    // MARK: - Changes

    func setting(_ new: ServerEntry) -> SettingsChange {
        let nl = reader.newline
        let block = ["[\(Self.servers).\(ServerEntry.name)]", "command = \(Self.quoted(new.command))",
                     "args = [" + new.arguments.map(Self.quoted).joined(separator: ", ") + "]"]
        let text = block.joined(separator: nl) + nl
        if let first = sections.first {
            return SettingsChange(edits: [.init(range: first, text: text)] + sections.dropFirst().map { .init(range: $0, text: "") },
                                  lines: SettingsLine.changes(from: entry?.lines ?? [], to: block))
        }
        let bytes = reader.bytes
        let end = bytes.count
        let blank = bytes.allSatisfy { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 || $0 >= 0xEF }
        let gap = blank ? "" : (bytes.last == 0x0A ? "" : nl) + nl
        return SettingsChange(edits: [.init(range: end..<end, text: gap + text)], lines: block.map { .init(.added, $0) })
    }

    func moving(to path: String) -> SettingsChange? {
        guard let command, let entry else { return nil }
        let edit = SettingsChange.Edit(range: command.range, text: Self.quoted(path))
        let parts = sections.map { s -> String in
            guard s.contains(command.range.lowerBound) else { return reader.text(s) }
            return reader.text(s.lowerBound..<command.range.lowerBound) + edit.text + reader.text(command.range.upperBound..<s.upperBound)
        }
        return SettingsChange(edits: [edit], lines: SettingsLine.changes(from: entry.lines, to: lines(parts.joined())))
    }

    func removing() -> SettingsChange? {
        guard !sections.isEmpty else { return nil }
        return SettingsChange(edits: sections.map { s in
            // The empty line `setting` put before it goes too.
            var start = s.lowerBound
            let before = Array(reader.bytes[..<start].suffix(4))
            if before.suffix(4) == [0x0D, 0x0A, 0x0D, 0x0A] { start -= 2 } else if before.suffix(2) == [0x0A, 0x0A] { start -= 1 }
            return .init(range: start..<s.upperBound, text: "")
        })
    }

    private func lines(_ text: String) -> [String] {
        var all = ByteReader.lines(text)
        if all.last == "" { all.removeLast() }
        return all
    }

    static func quoted(_ s: String) -> String {
        "\"" + s.unicodeScalars.map { c in
            switch c {
            case "\"": "\\\""
            case "\\": "\\\\"
            case _ where c.value < 0x20 || c.value == 0x7F: String(format: "\\u%04X", c.value)
            default: String(c)
            }
        }.joined() + "\""
    }

    // MARK: - Reading

    private static func read(_ r: inout ByteReader) throws -> ([Table], [Pair]) {
        var tables: [Table] = [], pairs: [Pair] = []
        var seen = Set<[String]>(), keys = Set<[String]>()
        while true {
            skipSpace(&r)
            guard r.next != nil else { return (tables, pairs) }
            let start = r.at
            if r.next == UInt8(ascii: "[") {
                r.at += 1
                let isList = r.take("[")
                skipSpace(&r)
                let path = try key(&r)
                guard r.take("]"), !isList || r.take("]") else { throw r.surprise() }
                try endLine(&r)
                if isList {
                    // Each one starts its own tables.
                    seen = seen.filter { !$0.starts(with: path) }
                } else if !seen.insert(path).inserted {
                    throw r.error(.repeated(path.joined(separator: ".")), at: start)
                }
                keys = []
                tables.append(Table(path: path, isList: isList, range: start..<r.at))
            } else if r.next != UInt8(ascii: "#"), r.next != 0x0A, r.next != 0x0D {
                let path = try key(&r)
                guard r.take("=") else { throw r.surprise() }
                skipSpace(&r)
                let from = r.at
                let v = try value(&r, depth: 0)
                let range = from..<r.at
                guard keys.insert(path).inserted else { throw r.error(.repeated(path.joined(separator: ".")), at: start) }
                try endLine(&r)
                if let last = tables.indices.last { tables[last].range = tables[last].range.lowerBound..<r.at }
                pairs.append(Pair(path: (tables.last?.path ?? []) + path, table: tables.indices.last, start: start, range: range, value: v))
            } else {
                try endLine(&r)
            }
        }
    }

    private static func skipSpace(_ r: inout ByteReader) {
        while r.next == 0x20 || r.next == 0x09 { r.at += 1 }
    }

    /// A comment, and the end of the line or of the file.
    private static func endLine(_ r: inout ByteReader) throws {
        skipSpace(&r)
        if r.next == UInt8(ascii: "#") { while let c = r.next, c != 0x0A { _ = c; r.at += 1 } }
        if r.next == nil || r.take("\n") { return }
        guard r.next == 0x0D, r.at + 1 < r.bytes.count, r.bytes[r.at + 1] == 0x0A else { throw r.error(.unexpected) }
        r.at += 2
    }

    private static func key(_ r: inout ByteReader) throws -> [String] {
        var path: [String] = []
        repeat {
            skipSpace(&r)
            if r.next == 0x22 || r.next == 0x27 {
                guard !r.has("\"\"\""), !r.has("'''") else { throw r.error(.unexpected) }
                path.append(try string(&r))
            } else {
                let start = r.at
                while let c = r.next, isBare(c) { r.at += 1 }
                guard r.at > start else { throw r.surprise() }
                path.append(r.text(start..<r.at))
            }
            skipSpace(&r)
        } while r.take(".")
        return path
    }

    private static func isBare(_ c: UInt8) -> Bool {
        (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x2D || c == 0x5F
    }

    private static func value(_ r: inout ByteReader, depth: Int) throws -> Value {
        guard depth < ByteReader.deepest else { throw r.error(.tooDeep) }
        switch r.next {
        case 0x22, 0x27: return .string(try string(&r))
        case UInt8(ascii: "["):
            var all: [Value] = []
            try items(&r, end: "]") { r in all.append(try value(&r, depth: depth + 1)) }
            return .list(all)
        case UInt8(ascii: "{"):
            try items(&r, end: "}") { r in
                _ = try key(&r)
                guard r.take("=") else { throw r.surprise() }
                skipSpace(&r)
                _ = try value(&r, depth: depth + 1)
            }
            return .table
        default:
            try scalar(&r)
            return .other
        }
    }

    private static func items(_ r: inout ByteReader, end: Character, _ item: (inout ByteReader) throws -> Void) throws {
        r.at += 1
        while true {
            try skipLines(&r)
            if r.take(end) { return }
            try item(&r)
            try skipLines(&r)
            if r.take(end) { return }
            guard r.take(",") else { throw r.next == nil ? r.error(.endsEarly) : r.error(.expectedComma) }
        }
    }

    private static func skipLines(_ r: inout ByteReader) throws {
        while true {
            skipSpace(&r)
            guard r.next == UInt8(ascii: "#") || r.next == 0x0A || r.next == 0x0D else { return }
            try endLine(&r)
        }
    }

    private static let day = #"\d{4}-\d{2}-\d{2}"#
    private static let isDay = whole(day)
    private static let isScalar: NSRegularExpression = {
        let time = #"\d{2}:\d{2}(:\d{2}(\.\d+)?)?"#, zone = #"([Zz]|[+-]\d{2}:\d{2})?"#, digits = #"\d(_?\d)*"#
        return whole(["true|false", "[+-]?(inf|nan)", "[+-]?(0|[1-9](_?\\d)*)(\\.\(digits))?([eE][+-]?\(digits))?",
                      "0x[0-9A-Fa-f](_?[0-9A-Fa-f])*", "0o[0-7](_?[0-7])*", "0b[01](_?[01])*",
                      "\(day)([Tt ]\(time)\(zone))?", time].joined(separator: "|"))
    }()

    private static func whole(_ pattern: String) -> NSRegularExpression {
        // A pattern of this file: a mistake in it fails the first test that reads a file.
        try! NSRegularExpression(pattern: "^(\(pattern))$")
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Numbers, dates and true or false.
    private static func scalar(_ r: inout ByteReader) throws {
        let start = r.at
        while let c = r.next, isBare(c) || c == 0x2B || c == 0x2E || c == 0x3A { r.at += 1 }
        // A date and its time can have a space between them.
        if r.next == 0x20, r.at - start == 10, matches(isDay, r.text(start..<r.at)),
           r.at + 1 < r.bytes.count, (0x30...0x39).contains(r.bytes[r.at + 1]) {
            r.at += 1
            while let c = r.next, isBare(c) || c == 0x2B || c == 0x2E || c == 0x3A { r.at += 1 }
        }
        guard matches(isScalar, r.text(start..<r.at)) else {
            if r.at == start { throw r.surprise() }
            throw r.error(.unexpected, at: start)
        }
    }

    /// The four kinds of text.
    private static func string(_ r: inout ByteReader) throws -> String {
        let start = r.at
        let quote = r.bytes[r.at], isBasic = quote == 0x22
        let isLong = r.has("\"\"\"") || r.has("'''")
        r.at += isLong ? 3 : 1
        if isLong { if !r.take("\n"), r.has("\r\n") { r.at += 2 } }
        var out: [UInt8] = []
        while let c = r.next {
            if c == quote {
                var n = 0
                while r.at + n < r.bytes.count, r.bytes[r.at + n] == quote { n += 1 }
                if !isLong {
                    r.at += 1
                    return String(decoding: out, as: UTF8.self)
                }
                // Up to two quotes can come right before the three that end it.
                let taken = min(n, 5)
                r.at += taken
                if n >= 3 { return String(decoding: out + [UInt8](repeating: quote, count: taken - 3), as: UTF8.self) }
                out += [UInt8](repeating: quote, count: taken)
            } else if c == 0x5C, isBasic {
                r.at += 1
                try escape(&r, into: &out, isLong: isLong, start: start)
            } else if c == 0x0A || c == 0x0D, !isLong {
                throw r.error(.unfinishedText, at: start)
            } else if c < 0x20, c != 0x09, c != 0x0A, c != 0x0D {
                throw r.error(.unexpected)
            } else {
                out.append(c)
                r.at += 1
            }
        }
        throw r.error(.unfinishedText, at: start)
    }

    private static func escape(_ r: inout ByteReader, into out: inout [UInt8], isLong: Bool, start: Int) throws {
        guard let c = r.next else { throw r.error(.unfinishedText, at: start) }
        let simple: [Character: UInt8] = ["b": 8, "t": 9, "n": 10, "f": 12, "r": 13, "e": 27, "\"": 34, "\\": 92]
        let codes: [Character: Int] = ["x": 2, "u": 4, "U": 8]
        let name = Character(UnicodeScalar(c))
        if let byte = simple[name] {
            out.append(byte)
            r.at += 1
        } else if let n = codes[name] {
            let from = r.at + 1
            guard from + n <= r.bytes.count, let code = UInt32(r.text(from..<from + n), radix: 16), let scalar = UnicodeScalar(code) else { throw r.error(.unexpected) }
            out += Array(String(scalar).utf8)
            r.at = from + n
        } else {
            // At the end of a line, a backslash joins it to the next text.
            let from = r.at
            while let s = r.next, s == 0x20 || s == 0x09 || s == 0x0A || s == 0x0D { r.at += 1 }
            guard isLong, r.bytes[from..<r.at].contains(0x0A) else { throw r.error(.unexpected, at: from) }
        }
    }
}
