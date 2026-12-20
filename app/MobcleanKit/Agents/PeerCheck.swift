import Foundation
import Security
import os

/// The process at the other end of a Unix socket, by its audit token: it names one run of
/// one program, where a pid can be used again.
struct PeerProcess: Hashable, Sendable {
    let token: Data
    let user: uid_t

    init?(socket fd: Int32) {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0, size == MemoryLayout<audit_token_t>.size else { return nil }
        self.token = withUnsafeBytes(of: &token) { Data($0) }
        // audit_token_to_euid, without linking libbsm for one field.
        user = token.val.1
    }
}

/// Says whether a process is the `mobclean mcp` of this app.
struct PeerCheck: Sendable {
    /// Why it isn't; nil when it is.
    var refusal: @Sendable (PeerProcess) -> String?

    /// The identifier `scripts/embed-cli.sh` signs the CLI with.
    static let helperIdentifier = "io.github.pierrevieira.mobclean.cli"

    /// The check of this app: the same Developer ID team in a release; in an ad-hoc
    /// build, the very code in `Contents/Helpers`.
    static func bundled(helper: URL) -> PeerCheck {
        // Worked out once: hashing the helper for every call would be wasted work.
        let known = OSAllocatedUnfairLock<String?>(initialState: nil)
        return PeerCheck { peer in
            do {
                let requirement = try known.withLock { text in
                    let found = try text ?? ownTeam().map(developerID) ?? codeHash(of: helper)
                    text = found
                    return found
                }
                return refusal(of: peer, requirement: requirement)
            } catch {
                return "what to ask of the peer isn't known: \(error)"
            }
        }
    }

    struct SigningError: Error, Hashable {
        var step: String
        var status: OSStatus
    }

    /// Checks the code a process is running, not a file it names.
    static func refusal(of peer: PeerProcess, requirement text: String) -> String? {
        guard peer.user == geteuid() else { return "it is another user's" }
        var requirement: SecRequirement?
        var status = SecRequirementCreateWithString(text as CFString, [], &requirement)
        // Without one, any valid signature would pass.
        guard status == errSecSuccess, let requirement else { return "the requirement can't be read (\(status))" }
        var code: SecCode?
        status = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: peer.token] as CFDictionary, [], &code)
        guard status == errSecSuccess, let code else { return "its code can't be found (\(status))" }
        status = SecCodeCheckValidity(code, [], requirement)
        return status == errSecSuccess ? nil : "its signature doesn't match (\(status))"
    }

    static func developerID(team: String) -> String {
        "identifier \"\(helperIdentifier)\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// The hashes of the program at `url`, one per architecture: it can run as either.
    static func codeHash(of url: URL) throws -> String {
        var hashes: [String] = []
        for architecture in ["arm64", "x86_64"] {
            var code: SecStaticCode?
            let attributes = [kSecCodeAttributeArchitecture: architecture] as CFDictionary
            guard SecStaticCodeCreateWithPathAndAttributes(url as CFURL, [], attributes, &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
                  let hash = try info(code)[kSecCodeInfoUnique] as? Data else { continue }
            hashes.append("cdhash H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\"")
        }
        guard !hashes.isEmpty else { throw SigningError(step: "hash of \(url.lastPathComponent)", status: errSecCSUnsigned) }
        return hashes.joined(separator: " or ")
    }

    /// The team this app is signed by, or nil when its signature names none, as in an
    /// ad-hoc build: then only the helper's own code passes.
    static func ownTeam() throws -> String? {
        var code: SecCode?
        var status = SecCodeCopySelf([], &code)
        guard status == errSecSuccess, let code else { throw SigningError(step: "self", status: status) }
        var file: SecStaticCode?
        status = SecCodeCopyStaticCode(code, [], &file)
        guard status == errSecSuccess, let file else { throw SigningError(step: "self on disk", status: status) }
        let info = try info(file)
        guard let team = info[kSecCodeInfoTeamIdentifier] as? String else { return nil }
        guard team.range(of: "^[A-Z0-9]{10}\\z", options: .regularExpression) != nil else { throw SigningError(step: "team", status: errSecCSUnsigned) }
        return team
    }

    private static func info(_ code: SecStaticCode) throws -> [CFString: Any] {
        var info: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard status == errSecSuccess, let info = info as? [CFString: Any] else { throw SigningError(step: "information", status: status) }
        return info
    }
}
