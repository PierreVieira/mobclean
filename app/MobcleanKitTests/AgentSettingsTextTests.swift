import Foundation
import Testing
@testable import MobcleanKit

private let new = ServerEntry(command: "/Applications/mobclean.app/Contents/Helpers/mobclean", arguments: ["mcp", "--agent", "x"])

private func json(_ text: String) throws -> JSONSettings { try JSONSettings(Array(text.utf8)) }
private func toml(_ text: String) throws -> TOMLSettings { try TOMLSettings(Array(text.utf8)) }
private func apply(_ change: SettingsChange?, _ text: String) -> String {
    String(decoding: change?.applied(to: Array(text.utf8)) ?? [], as: UTF8.self)
}

private func syntaxError(_ read: () throws -> Any) -> SettingsSyntaxError? {
    do { _ = try read(); return nil } catch { return error as? SettingsSyntaxError }
}

@Suite("Agents' settings in JSON")
struct JSONSettingsTests {
    @Test func addsFirstAndLeavesEveryOtherByte() throws {
        let text = """
        {
          "z": 1.50e3,   "a": "é \\u00e9",
          "mcpServers": {
            "docs": {"command": "npx", "env": {"KEY": "secret"}}
          },
          "projects": {"/p": {"mcpServers": {"mobclean": {}}}}
        }

        """
        let change = try json(text).setting(new)
        let after = apply(change, text)
        #expect(after == """
        {
          "z": 1.50e3,   "a": "é \\u00e9",
          "mcpServers": {
            "mobclean": {
              "command": "/Applications/mobclean.app/Contents/Helpers/mobclean",
              "args": ["mcp", "--agent", "x"]
            },
            "docs": {"command": "npx", "env": {"KEY": "secret"}}
          },
          "projects": {"/p": {"mcpServers": {"mobclean": {}}}}
        }

        """)
        // Only our lines are shown, none of the user's.
        #expect(change.lines.map(\.kind) == [.same, .added, .added, .added, .added, .same])
        #expect(!change.lines.contains { $0.text.contains("secret") })
        #expect(try json(after).entry?.command == new.command)
        #expect(try apply(json(after).removing(), after) == text)
    }

    /// Each one, connected and disconnected, is what it was.
    @Test(arguments: ["{\n\t\"mcpServers\": {\n\t\t\"a\": {}\n\t}\n}", #"{"mcpServers": {"a": {}}}"#, "{\r\n  \"mcpServers\": {\r\n    \"a\": {}\r\n  }\r\n}\r\n",
                      #"{"mcpServers":{}}"#, "\u{FEFF}{\n  \"mcpServers\": {\n    \"a\": {}\n  }\n}\n"])
    func roundTrips(text: String) throws {
        let after = try apply(json(text).setting(new), text)
        #expect(try json(after).entry?.arguments == new.arguments)
        #expect(after.contains("\r\n") == text.contains("\r\n"))
        #expect(!text.contains("\r\n") || !after.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect((try? JSONSerialization.jsonObject(with: Data(after.utf8))) != nil)
        #expect(try apply(json(after).removing(), after) == text)
    }

    @Test(arguments: ["", " \n", "{}", "{ }\n", "{\n}\n", "{\n  \"a\": 1\n}", #"{"a": 1}"#, "{\n  \"mcpServers\": {}\n}", "{\n  \"mcpServers\": {\n  }\n}"])
    func addsTheListWhenThereIsNone(text: String) throws {
        let change = try json(text).setting(new)
        let after = apply(change, text)
        let all = try #require(try JSONSerialization.jsonObject(with: Data(after.utf8)) as? [String: Any])
        #expect(((all["mcpServers"] as? [String: Any])?["mobclean"] as? [String: Any])?["command"] as? String == new.command)
        #expect((all["a"] != nil) == text.contains("a\""))
        #expect(change.lines.contains { $0.kind == .added && $0.text.contains(new.command) })
        // Taken out, no server is left and the rest stays.
        let removed = try apply(json(after).removing(), after)
        #expect(try json(removed).entry == nil)
    }

    /// What is shown is what is written, whatever way the file is in.
    @Test func showsTheLinesItWrites() throws {
        let written = try json("").setting(new)
        #expect(written.lines.map(\.text).joined(separator: "\n") + "\n" == written.edits[0].text)
        #expect(written.lines.allSatisfy { $0.kind == .added })
        let mixed = "{\n  \"mcpServers\": {\"a\": {}}\n}"
        let change = try json(mixed).setting(new)
        let added = change.lines.filter { $0.kind == .added }
        #expect(added.count == 1 && change.edits[0].text == added[0].text.trimmingCharacters(in: .whitespaces) + ", ")
        #expect(try json(apply(change, mixed)).entry?.command == new.command)
    }

    @Test func removesFromTheMiddleAndTheEnd() throws {
        #expect(apply(try json(#"{"mcpServers": {"a": 1, "mobclean": {}, "b": 2}}"#).removing(), #"{"mcpServers": {"a": 1, "mobclean": {}, "b": 2}}"#)
            == #"{"mcpServers": {"a": 1, "b": 2}}"#)
        #expect(apply(try json(#"{"mcpServers": {"a": 1, "mobclean": {}}}"#).removing(), #"{"mcpServers": {"a": 1, "mobclean": {}}}"#)
            == #"{"mcpServers": {"a": 1}}"#)
        #expect(try json("{}").removing() == nil)
    }

    @Test func replacesAndShowsWhatGoes() throws {
        let text = "{\n  \"mcpServers\": {\n    \"mobclean\": {\n      \"url\": \"https://x\"\n    }\n  }\n}"
        let change = try json(text).setting(new)
        #expect(change.lines.filter { $0.kind == .removed }.map(\.text) == ["      \"url\": \"https://x\""].map { String($0.dropFirst(2)) })
        #expect(try json(apply(change, text)).entry?.command == new.command)
        let short = #"{"mcpServers": {"mobclean": "off"}}"#
        #expect(try json(short).entry == FoundEntry(command: nil, arguments: nil, lines: [#""mobclean": "off""#]))
        #expect(try json(apply(json(short).setting(new), short)).entry?.command == new.command)
    }

    @Test func movingKeepsWhatElseTheEntryHas() throws {
        let text = "{\n  \"mcpServers\": {\n    \"mobclean\": {\n      \"args\": [\"mcp\"],\n      \"command\": \"/old\",\n      \"timeoutSeconds\": 90\n    }\n  }\n}"
        let change = try #require(try json(text).moving(to: "/new \"q\""))
        #expect(apply(change, text) == text.replacingOccurrences(of: "\"/old\"", with: #""/new \"q\"""#))
        #expect(change.lines.filter { $0.kind != .same }.map(\.kind) == [.removed, .added])
        #expect(try json("{}").moving(to: "/x") == nil)
        #expect(try json(#"{"mcpServers": {"mobclean": {"command": 1}}}"#).moving(to: "/x") == nil)
    }

    @Test(arguments: [("{\n\"a\": 1\n\"b\": 2}", 3, SettingsSyntaxError.Reason.expectedComma),
                      ("{\"a\": 1,\n}", 1, .trailingComma), ("{ // no\n}", 1, .comment), ("{\n/* no */}", 2, .comment),
                      ("{\"a\": \"x\n\"}", 1, .unfinishedText), ("{\"a\": \"x", 1, .unfinishedText), ("{\"a\": [1, 2", 1, .endsEarly),
                      ("{\"a\": 01}", 1, .unexpected), ("{\"a\": 1.}", 1, .unexpected), ("{\"a\": 1e}", 1, .unexpected), ("{a: 1}", 1, .unexpected),
                      ("{\"a\" 1}", 1, .unexpected), ("{\"a\": \"\\x\"}", 1, .unexpected), ("{\"a\": \"\\u12G4\"}", 1, .unexpected),
                      ("[]", 1, .unexpected), ("{} {}", 1, .unexpected), ("{\"a\": \"\u{1}\"}", 1, .unexpected),
                      ("{\"mcpServers\": {},\n\"mcpServers\": {}}", 2, .repeated("mcpServers")),
                      ("{\"mcpServers\": {\"mobclean\": {},\n\"mobclean\": {}}}", 2, .repeated("mobclean"))])
    func saysWhereTheErrorIs(text: String, line: Int, reason: SettingsSyntaxError.Reason) {
        #expect(syntaxError { try json(text) } == SettingsSyntaxError(line: line, reason: reason))
    }

    @Test func refusesWhatItCantReadOrEdit() {
        #expect(syntaxError { try JSONSettings([0x7B, 0xFF, 0x7D]) }?.reason == .notUTF8)
        #expect(syntaxError { try json(String(repeating: "[", count: 5000)) }?.reason == .tooDeep)
        #expect(throws: UneditableEntry(line: 2)) { try json("{\n\"mcpServers\": []}") }
    }
}

@Suite("Agents' settings in TOML")
struct TOMLSettingsTests {
    static let full = """
    # mine
    model = "gpt-5" # the best
    when = 1979-05-27 07:32:00
    nums = [ 1_000, 0xFF,
      -1.5e3, # why not
    ]
    text = \"\"\"
    [mcp_servers.mobclean]
    ""quoted\"" \\
      joined\"\"\"
    path = 'C:\\x'
    "odd key".b = { a = 1, "c" = [true, inf] }

    [mcp_servers.docs]
    command = "npx"
    env = { KEY = "secret" }

    [[hooks]]
    a = 1
    [hooks.sub]
    [[hooks]]
    [hooks.sub]
    # the end

    """

    @Test func addsItsTableAtTheEndAndTakesItOut() throws {
        let text = Self.full
        let change = try toml(text).setting(new)
        let after = apply(change, text)
        #expect(after == text + """

        [mcp_servers.mobclean]
        command = "/Applications/mobclean.app/Contents/Helpers/mobclean"
        args = ["mcp", "--agent", "x"]

        """)
        #expect(change.lines.allSatisfy { $0.kind == .added } && change.lines.count == 3)
        let entry = try #require(try toml(after).entry)
        #expect(entry.command == new.command && entry.arguments == new.arguments && entry.lines.count == 3)
        #expect(try apply(toml(after).removing(), after) == text)
    }

    @Test(arguments: ["", "a = 1", "a = 1\r\n", "[t]\n", "\n"])
    func addsToAnyEnd(text: String) throws {
        let after = try apply(toml(text).setting(new), text)
        #expect(after.hasPrefix(text))
        #expect(try toml(after).entry?.command == new.command)
        #expect(!text.contains("\r\n") || !after.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect(try apply(toml(after).removing(), after).trimmingCharacters(in: .newlines) == text.trimmingCharacters(in: .newlines))
    }

    static let used = """
    [a]
    x = 1

    [mcp_servers.mobclean] # ours
    command = "/old/mobclean.app/Contents/Helpers/mobclean" # here
    args = [
      "mcp", '--agent', "codex",
    ]

    [mcp_servers.mobclean.tools.scan]
    approval_mode = "auto"

    # about b
    [b]
    y = 2
    """

    @Test func editsOnlyItsTables() throws {
        let found = try toml(Self.used)
        #expect(found.entry?.command == "/old/mobclean.app/Contents/Helpers/mobclean")
        #expect(found.entry?.arguments == ["mcp", "--agent", "codex"])
        let moved = try #require(found.moving(to: "/new"))
        #expect(apply(moved, Self.used) == Self.used.replacingOccurrences(of: "\"/old/mobclean.app/Contents/Helpers/mobclean\"", with: "\"/new\""))
        #expect(moved.lines.filter { $0.kind == .added }.map(\.text) == ["command = \"/new\" # here"])
        #expect(apply(found.removing(), Self.used) == "[a]\nx = 1\n\n# about b\n[b]\ny = 2")
        let replaced = found.setting(new)
        #expect(replaced.lines.contains { $0.kind == .removed && $0.text == "approval_mode = \"auto\"" })
        let after = apply(replaced, Self.used)
        #expect(try toml(after).entry?.lines.count == 3)
        #expect(after.hasSuffix("# about b\n[b]\ny = 2"))
    }

    @Test func readsAnEntryThatStartsNothing() throws {
        let found = try toml("[mcp_servers.mobclean]\nurl = \"https://x\"\nargs = [1]\n")
        #expect(found.entry?.command == nil && found.entry?.arguments == nil)
        #expect(found.moving(to: "/x") == nil)
        #expect(try toml("a = 1").removing() == nil)
        #expect(try toml("[\"mcp_servers\".'mobclean']\ncommand = 'x'").entry?.command == "x")
    }

    /// Valid, and written in a way that appending a table would break.
    @Test(arguments: [("mcp_servers = {}", 1), ("[mcp_servers]\nmobclean = { command = \"x\" }", 2), ("\nmcp_servers.mobclean.command = \"x\"", 2),
                      ("[[mcp_servers]]\n", 1), ("[[mcp_servers.mobclean]]\n", 1)])
    func leavesOtherFormsAlone(text: String, line: Int) {
        #expect(throws: UneditableEntry(line: line)) { try toml(text) }
    }

    @Test(arguments: [("a = 1\nb = \n", 2, SettingsSyntaxError.Reason.unexpected), ("a = [1 2]", 1, .expectedComma), ("a = [1,", 1, .endsEarly),
                      ("a = \"x\nb = 1", 1, .unfinishedText), ("a = '''x", 1, .unfinishedText), ("a = \"\\q\"", 1, .unexpected), ("a = \"\\uD800\"", 1, .unexpected),
                      ("a = yes", 1, .unexpected), ("a = 01", 1, .unexpected), ("a = 1 b = 2", 1, .unexpected), ("[a\nb = 1", 1, .unexpected), ("[a]\n[a]", 2, .repeated("a")),
                      ("a = 1\na = 2", 2, .repeated("a")), ("a 1", 1, .unexpected), ("a = \"\\", 1, .unfinishedText), ("a = {b 1}", 1, .unexpected),
                      ("a = \"\u{1}\"", 1, .unexpected), ("\"\"\"a\"\"\" = 1", 1, .unexpected), ("a = 1\rb = 2", 1, .unexpected)])
    func saysWhereTheErrorIs(text: String, line: Int, reason: SettingsSyntaxError.Reason) {
        #expect(syntaxError { try toml(text) } == SettingsSyntaxError(line: line, reason: reason))
    }

    @Test func readsEveryKindOfText() throws {
        func command(_ value: String) throws -> String? { try toml("[mcp_servers.mobclean]\ncommand = \(value)\n").entry?.command }
        #expect(try command(#""a\t\"\\\u00e9\U0001F600""#) == "a\t\"\\é😀")
        #expect(try command("\"\"\"\na\"\"b \\\n   c\"\"\"\"\"") == "a\"\"b c\"\"")
        #expect(try command("'''\r\na'b'''") == "a'b")
        #expect(try command("''") == "")
        let odd = "a\"b\\c\nd\u{7F}é"
        #expect(try command(TOMLSettings.quoted(odd)) == odd)
        #expect(syntaxError { try toml("a = " + String(repeating: "[", count: 5000)) }?.reason == .tooDeep)
    }
}
