import Foundation

/// Settings with `"mcpServers": {"mobclean": {…}}`: strict JSON, as the agents read it.
struct JSONSettings: SettingsDocument {
    private struct Member {
        var name: String
        var key: Range<Int>
        var value: Node
    }

    private struct Node {
        var range: Range<Int>
        /// What is in an object or a list, on the way to our server only.
        var members: [Member]?
        var elements: [Node]?
    }

    private static let servers = "mcpServers"

    /// Where a value is on the way to our server. The rest of the file, which can be
    /// large, is only checked.
    private enum Level {
        case root, servers, own, field

        func inside(_ name: String) -> Level? {
            switch self {
            case .root: name == JSONSettings.servers ? .servers : nil
            case .servers: name == ServerEntry.name ? .own : nil
            case .own: .field
            case .field: nil
            }
        }
    }

    private let reader: ByteReader
    /// Nil when the file has nothing.
    private let root: Node?

    init(_ bytes: [UInt8]) throws {
        var r = try ByteReader(bytes)
        Self.skipSpace(&r)
        if r.next == nil {
            root = nil
        } else {
            let node = try Self.value(&r, depth: 0, level: .root)
            Self.skipSpace(&r)
            guard r.next == nil else { throw r.surprise() }
            guard node.members != nil else { throw r.error(.unexpected, at: node.range.lowerBound) }
            root = node
        }
        reader = r
        // Which one counts would be a guess.
        for (parent, name) in [(root, Self.servers), (serversMember?.value, ServerEntry.name)] {
            let all = (parent?.members ?? []).filter { $0.name == name }
            if all.count > 1 { throw r.error(.repeated(name), at: all[1].key.lowerBound) }
        }
        if let servers = serversMember, servers.value.members == nil { throw UneditableEntry(line: r.line(of: servers.key.lowerBound)) }
    }

    private var serversMember: Member? { root?.members?.first { $0.name == Self.servers } }
    private var own: Member? { serversMember?.value.members?.first { $0.name == ServerEntry.name } }

    var entry: FoundEntry? {
        own.map { own in
            let args = own.value.members?.first { $0.name == "args" }?.value.elements?.map { string($0.range) }
            return FoundEntry(command: commandNode(of: own).flatMap { string($0.range) },
                              arguments: args.flatMap { $0.contains(nil) ? nil : $0.compactMap(\.self) },
                              lines: lines(of: own))
        }
    }

    // MARK: - Changes

    func setting(_ new: ServerEntry) -> SettingsChange {
        let nl = reader.newline
        let first = root?.members?.first
        // One line for everything, as some programs write it: ours goes in the same way.
        let compact = first.map { reader.indent(before: $0.key.lowerBound) == nil } ?? false
        let outer = first.flatMap { reader.indent(before: $0.key.lowerBound) } ?? "  "
        let unit = outer.isEmpty ? "  " : outer

        if let own {
            let indent = reader.indent(before: own.key.lowerBound)
            let now = Self.block(new, unit: unit, compact: indent == nil)
            let text = now.joined(separator: nl + (indent ?? ""))
            return SettingsChange(edits: [.init(range: own.key.lowerBound..<own.value.range.upperBound, text: text)],
                                  lines: shown(from: lines(of: own), to: now, unit: unit))
        }
        let block = Self.block(new, unit: unit, compact: compact)
        if let servers = serversMember {
            let inside = servers.value.range.lowerBound + 1..<servers.value.range.upperBound - 1
            // First in the list, so no other line gets a comma.
            if let next = servers.value.members?.first {
                let indent = reader.indent(before: next.key.lowerBound)
                let block = Self.block(new, unit: unit, compact: indent == nil)
                let text = block.joined(separator: nl + (indent ?? ""))
                return SettingsChange(edits: [.init(range: next.key.lowerBound..<next.key.lowerBound,
                                                    text: text + "," + (indent.map { nl + $0 } ?? " "))],
                                      lines: shown(from: [], to: block, unit: unit))
            }
            let base = reader.indent(before: servers.key.lowerBound) ?? unit
            let text = compact ? block.joined() : nl + base + unit + block.joined(separator: nl + base + unit) + nl + base
            return SettingsChange(edits: [.init(range: inside, text: text)], lines: shown(from: [], to: block, unit: unit))
        }
        let whole = compact ? ["\"\(Self.servers)\": {" + block.joined() + "}"]
            : ["\"\(Self.servers)\": {"] + block.map { unit + $0 } + ["}"]
        let added = whole.map { SettingsLine(.added, $0) }
        if let first {
            let text = whole.joined(separator: nl + outer) + "," + (compact ? " " : nl + outer)
            return SettingsChange(edits: [.init(range: first.key.lowerBound..<first.key.lowerBound, text: text)], lines: added)
        }
        let inside = nl + outer + whole.joined(separator: nl + outer) + nl
        if let root { return SettingsChange(edits: [.init(range: root.range.lowerBound + 1..<root.range.upperBound - 1, text: inside)], lines: added) }
        let end = reader.bytes.count
        return SettingsChange(edits: [.init(range: end..<end, text: "{" + inside + "}" + nl)],
                              lines: (["{"] + whole.map { outer + $0 } + ["}"]).map { .init(.added, $0) })
    }

    func moving(to command: String) -> SettingsChange? {
        guard let own, let node = commandNode(of: own) else { return nil }
        let edit = SettingsChange.Edit(range: node.range, text: Self.quoted(command))
        let start = own.key.lowerBound
        let shifted = SettingsChange(edits: [.init(range: node.range.lowerBound - start..<node.range.upperBound - start, text: edit.text)])
        let after = String(decoding: shifted.applied(to: Array(reader.bytes[start..<own.value.range.upperBound])), as: UTF8.self)
        let indent = reader.indent(before: start) ?? ""
        return SettingsChange(edits: [edit], lines: shown(from: lines(of: own), to: ByteReader.lines(after, indent: indent), unit: "  "))
    }

    func removing() -> SettingsChange? {
        guard let servers = serversMember?.value, let all = servers.members, let i = all.firstIndex(where: { $0.name == ServerEntry.name }) else { return nil }
        let range: Range<Int> = if i + 1 < all.count {
            all[i].key.lowerBound..<all[i + 1].key.lowerBound
        } else if i > 0 {
            all[i - 1].value.range.upperBound..<all[i].value.range.upperBound
        } else {
            servers.range.lowerBound + 1..<servers.range.upperBound - 1
        }
        return SettingsChange(edits: [.init(range: range, text: "")])
    }

    // MARK: - Text

    private static func block(_ e: ServerEntry, unit: String, compact: Bool) -> [String] {
        let args = "[" + e.arguments.map(quoted).joined(separator: ", ") + "]"
        if compact { return ["\"\(ServerEntry.name)\": {\"command\": \(quoted(e.command)), \"args\": \(args)}"] }
        return ["\"\(ServerEntry.name)\": {", unit + "\"command\": \(quoted(e.command)),", unit + "\"args\": \(args)", "}"]
    }

    private static func quoted(_ s: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // A string always encodes.
        return (try? encoder.encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    private func lines(of own: Member) -> [String] {
        reader.lines(own.key.lowerBound..<own.value.range.upperBound, indent: reader.indent(before: own.key.lowerBound) ?? "")
    }

    /// The change with the name it goes under.
    private func shown(from old: [String], to new: [String], unit: String) -> [SettingsLine] {
        [.init(.same, "\"\(Self.servers)\": {")]
            + SettingsLine.changes(from: old, to: new).map { .init($0.kind, unit + $0.text) }
            + [.init(.same, "}")]
    }

    private func commandNode(of own: Member) -> Node? {
        let all = own.value.members?.filter { $0.name == "command" } ?? []
        guard all.count == 1, string(all[0].value.range) != nil else { return nil }
        return all[0].value
    }

    private func string(_ range: Range<Int>) -> String? { Self.string(reader, range) }

    private static func string(_ r: ByteReader, _ range: Range<Int>) -> String? {
        guard r.bytes[range.lowerBound] == 0x22 else { return nil }
        // Nothing escaped, as in most: it is what is between the quotes.
        if !r.bytes[range].contains(0x5C) { return r.text(range.lowerBound + 1..<range.upperBound - 1) }
        return try? JSONDecoder().decode(String.self, from: Data(r.bytes[range]))
    }

    // MARK: - Reading

    private static func skipSpace(_ r: inout ByteReader) {
        while let c = r.next, c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 { r.at += 1 }
    }

    private static func value(_ r: inout ByteReader, depth: Int, level: Level?) throws -> Node {
        guard depth < ByteReader.deepest else { throw r.error(.tooDeep) }
        let start = r.at
        switch r.next {
        case UInt8(ascii: "{"):
            var members: [Member] = []
            try items(&r, end: "}") { r in
                let key = r.at
                guard r.next == 0x22 else { throw r.surprise() }
                try skipString(&r)
                let keyRange = key..<r.at
                let name = level == nil ? nil : string(r, keyRange)
                skipSpace(&r)
                guard r.take(":") else { throw r.surprise() }
                skipSpace(&r)
                let v = try value(&r, depth: depth + 1, level: name.flatMap { level?.inside($0) })
                if let name { members.append(Member(name: name, key: keyRange, value: v)) }
            }
            return Node(range: start..<r.at, members: members)
        case UInt8(ascii: "["):
            var elements: [Node] = []
            try items(&r, end: "]") { r in
                let v = try value(&r, depth: depth + 1, level: nil)
                if level == .field { elements.append(v) }
            }
            return Node(range: start..<r.at, elements: elements)
        case 0x22:
            try skipString(&r)
        default:
            if r.has("true") || r.has("null") { r.at += 4 } else if r.has("false") { r.at += 5 } else { try skipNumber(&r) }
        }
        return Node(range: start..<r.at)
    }

    /// What is between two brackets, with its commas.
    private static func items(_ r: inout ByteReader, end: Character, _ item: (inout ByteReader) throws -> Void) throws {
        r.at += 1
        skipSpace(&r)
        if r.take(end) { return }
        while true {
            try item(&r)
            skipSpace(&r)
            if r.take(end) { return }
            let comma = r.at
            guard r.take(",") else { throw r.next == nil || r.next == UInt8(ascii: "/") ? r.surprise() : r.error(.expectedComma) }
            skipSpace(&r)
            if r.next == end.asciiValue { throw r.error(.trailingComma, at: comma) }
        }
    }

    private static func skipString(_ r: inout ByteReader) throws {
        let start = r.at
        r.at += 1
        while let c = r.next {
            r.at += 1
            switch c {
            case 0x22: return
            case 0x5C:
                guard let e = r.next else { throw r.error(.unfinishedText, at: start) }
                r.at += 1
                if e == UInt8(ascii: "u") {
                    for _ in 0..<4 {
                        guard let h = r.next, isHex(h) else { throw r.surprise() }
                        r.at += 1
                    }
                } else if !"\"\\/bfnrt".utf8.contains(e) {
                    throw r.error(.unexpected)
                }
            case 0x0A, 0x0D: throw r.error(.unfinishedText, at: start)
            case ..<0x20: throw r.error(.unexpected)
            default: break
            }
        }
        throw r.error(.unfinishedText, at: start)
    }

    private static func isHex(_ c: UInt8) -> Bool { Character(UnicodeScalar(c)).isHexDigit }

    private static func skipNumber(_ r: inout ByteReader) throws {
        func digits() -> Int {
            let from = r.at
            while let c = r.next, c >= 0x30, c <= 0x39 { r.at += 1 }
            return r.at - from
        }
        _ = r.take("-")
        let zero = r.next == 0x30
        let whole = digits()
        guard whole > 0, !zero || whole == 1 else { throw r.surprise() }
        if r.take("."), digits() == 0 { throw r.surprise() }
        if r.take("e") || r.take("E") {
            if !r.take("+") { _ = r.take("-") }
            if digits() == 0 { throw r.surprise() }
        }
    }
}
