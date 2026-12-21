import Foundation

/// The messages of the agents' socket (docs/agent-socket.md): one JSON object per line.
/// None of them approves anything.
enum AgentMessage {
    static let version = 1
    /// The longest line the app reads, and writes.
    static let maxCall = 64 << 10
    static let maxReply = 1 << 20
    static let maxIDs = 200
    static let maxWait: Duration = .seconds(60)

    struct Hello: Codable, Hashable {
        var v = version
        var type = "hello"
        var nonce: String
    }

    static func encode(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .withoutEscapingSlashes
        // These types always encode: strings, numbers and dates.
        let data = (try? encoder.encode(value)) ?? Data("{}".utf8)
        return data + [0x0A]
    }
}

/// What a server asks, checked.
struct AgentCall: Hashable, Sendable {
    enum Operation: Hashable, Sendable {
        case clean(ids: [String])
        /// `restore` or `recreate`, by the id of a removal in the history.
        case bringBack(AgentRequest.Purpose, id: String)
        case status(requestID: String, wait: Duration)
    }

    var connection: String
    var operation: Operation

    /// Reads one line. `nonce` is the one this connection was greeted with.
    static func parse(_ line: Data, nonce: String) throws(AgentError) -> AgentCall {
        struct Raw: Decodable {
            var v: Int
            var nonce: String
            var op: String
            var connection: String
            var ids: [String]?
            var id: String?
            var request_id: String?
            var wait_ms: Int?
        }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: line) else { throw .badMessage("not a call") }
        guard raw.v == AgentMessage.version else { throw .badMessage("version \(raw.v) is not spoken here") }
        guard raw.nonce == nonce else { throw .badMessage("wrong nonce") }
        guard AgentConnection.isValid(id: raw.connection) else { throw .badMessage("bad connection") }
        switch raw.op {
        case "clean":
            let ids = raw.ids ?? []
            guard (1...AgentMessage.maxIDs).contains(ids.count), Set(ids).count == ids.count, ids.allSatisfy(isItemID) else {
                throw .badMessage("ids must be 1 to \(AgentMessage.maxIDs) different item ids")
            }
            return AgentCall(connection: raw.connection, operation: .clean(ids: ids))
        case "restore", "recreate":
            guard let id = raw.id, isItemID(id), let purpose = AgentRequest.Purpose(rawValue: raw.op) else {
                throw .badMessage("id must be the id of a removed item")
            }
            return AgentCall(connection: raw.connection, operation: .bringBack(purpose, id: id))
        case "status":
            guard let id = raw.request_id, id.utf8.count <= 68, id.hasPrefix("req-") else { throw .badMessage("bad request_id") }
            let wait = min(max(Duration.milliseconds(raw.wait_ms ?? 0), .zero), AgentMessage.maxWait)
            return AgentCall(connection: raw.connection, operation: .status(requestID: id, wait: wait))
        default:
            throw .badMessage("unknown op")
        }
    }

    private static func isItemID(_ id: String) -> Bool {
        id.utf8.count == 12 && id.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

/// Why a call was refused. Nothing is removed because of it. The text is for the
/// agent, in English.
struct AgentError: Error, Codable, Hashable, Sendable {
    var code: String
    var message: String

    static func badMessage(_ why: String) -> AgentError { .init(code: "bad_message", message: why) }
    static let tooLarge = AgentError(code: "too_large", message: "the message is too long")
    static func notConnected(_ id: String) -> AgentError {
        .init(code: "not_connected", message: "\(id) is not connected to mobclean: the user connects agents in Settings > Agents")
    }
    static let notReady = AgentError(code: "not_ready", message: "mobclean's setup isn't finished")
    static let unknownRequest = AgentError(code: "unknown_request", message: "mobclean has no such request for this connection: it forgets them when it quits. Look at history to see what was removed.")
    static let tooManyRequests = AgentError(code: "too_many_requests", message: "too many requests are open: wait until the user answers one of them")
}

/// The app's answer to one call.
struct AgentReply: Codable, Hashable, Sendable {
    struct Decision: Codable, Hashable, Sendable {
        var verdict: String
        var reason_code: String?
        var reason: String?
    }

    struct Item: Codable, Hashable, Sendable {
        var id: String
        var name: String
        var category: String
        var bytes: Int64
        var verdict: String?
        var reason_code: String?
        var reason: String?
        var outcome: String?
        var outcome_code: String?
        var outcome_text: String?
        var now: Decision?
        var back: Back?
    }

    /// What was restored or recreated.
    struct Back: Codable, Hashable, Sendable {
        var id: String
        var path: String
        var branch: String?
        var uncommitted: Int?
    }

    struct Problem: Codable, Hashable, Sendable {
        var code: String
        var message: String
        var path: String?
    }

    struct Request: Codable, Hashable, Sendable {
        var id: String
        var op: String
        var state: String
        var expires_at: Date
        var reason: String?
        var message: String?
        var items: [Item]
        var unknown_ids: [String]?
        var problems: [Problem]?
        var freed_bytes: Int64?
    }

    var v = AgentMessage.version
    var type = "reply"
    var error: AgentError?
    var request: Request?

    init(error: AgentError) { self.error = error }
    init(request: Request) { self.request = request }
}

extension AgentReply.Request {
    init(_ r: AgentRequest) {
        id = r.id
        op = r.purpose.rawValue
        expires_at = r.expiresAt
        unknown_ids = r.unknownIDs.isEmpty ? nil : r.unknownIDs
        problems = r.problems.isEmpty ? nil : r.problems.prefix(50).map { .init(code: $0.code, message: short($0.message), path: $0.path) }
        // Set before the end too, for what went without asking.
        let summary = r.outcome
        freed_bytes = summary?.result.freedBytes
        var isDone = false
        switch r.state {
        case .checking: state = "checking"
        case .waiting: state = "waiting"
        case .removing: state = "removing"
        case .restoring: state = "restoring"
        case .broughtBack: state = "done"
        case .notBroughtBack(let why):
            state = "failed"
            reason = why.reason.rawValue
            message = short(why.message)
        case .denied: state = "denied"
        case .expired: state = "expired"
        case .canceled: state = "canceled"
        case .refused(let why):
            state = "refused"
            reason = why.rawValue
        case .checkFailed(let text):
            state = "failed"
            reason = "scan_failed"
            message = short(text)
        case .done(let s):
            isDone = true
            // `result.error`: the CLI answered that it couldn't run.
            let error = s.error ?? s.result.error
            state = error == nil ? "done" : "failed"
            if let error {
                reason = "clean_failed"
                message = short(error)
            }
        }
        if r.purpose != .clean {
            items = r.record.map { [.init($0, r)] } ?? []
            return
        }
        items = r.items.map { item in
            var out = AgentReply.Item(id: item.id, name: short(item.name), category: item.category, bytes: item.bytes,
                                      verdict: item.verdict.rawValue, reason_code: item.reasonCode, reason: short(item.reason))
            guard let summary else { return out }
            switch summary.outcomes[item.id] {
            case .removed: out.outcome = "removed"
            case .failed(let error): (out.outcome, out.outcome_text) = ("failed", short(error))
            case .skipped(let why):
                (out.outcome, out.outcome_text) = ("skipped", short(why))
                let skip = summary.result.skipped.first { $0.id == item.id }
                out.outcome_code = skip?.reasonCode
                if let verdict = skip?.itemVerdict {
                    out.now = .init(verdict: verdict.rawValue, reason_code: skip?.itemReasonCode, reason: skip?.itemReason.map(short))
                }
            case nil where !isDone: break
            case nil:
                out.outcome = !AgentRequest.canBeOffered(item) ? "kept" : summary.items.contains { $0.id == item.id } ? "not_reached" : "not_approved"
            }
            return out
        }
    }
}

private extension AgentReply.Item {
    /// The item to bring back, as the history has it, and as it is once back.
    init(_ record: HistoryRecord, _ r: AgentRequest) {
        self.init(id: record.itemID, name: short(record.name), category: record.category, bytes: record.bytes)
        switch r.state {
        case .broughtBack(let b):
            outcome = r.purpose == .restore ? "restored" : "recreated"
            outcome_text = b.warning.map(short)
            back = .init(id: b.id, path: b.path, branch: b.branch, uncommitted: b.uncommitted > 0 ? b.uncommitted : nil)
        case .notBroughtBack(let why): (outcome, outcome_text) = ("failed", short(why.message))
        default: break
        }
    }
}

/// Names and messages come from the disk: one absurdly long must not break a reply.
private func short(_ s: String) -> String { s.count <= 500 ? s : s.prefix(499) + "…" }
