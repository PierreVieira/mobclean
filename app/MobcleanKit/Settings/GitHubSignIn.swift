import Foundation
import Security

/// Posts a form and returns the body. A protocol so tests stand in for GitHub.
public protocol HTTPClient: Sendable {
    func postForm(_ url: URL, _ form: [String: String]) async throws -> Data
}

public struct URLSessionHTTPClient: HTTPClient {
    public init() {}

    public func postForm(_ url: URL, _ form: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = form.keys.sorted().map { URLQueryItem(name: $0, value: form[$0]) }
        request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        return data
    }
}

/// Where the GitHub token is kept.
public protocol TokenStore: Sendable {
    func read() -> String?
    func save(_ token: String) throws
    func delete()
}

/// The token in the login Keychain, readable by this app only.
public struct KeychainTokenStore: TokenStore {
    public let service: String
    public let account: String

    public init(service: String = "io.github.pierrevieira.mobclean", account: String = "github") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ token: String) throws {
        delete()
        var q = query
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw GitHubSignInError.keychain(status) }
    }

    public func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// A token store in memory, for tests and previews.
public final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(_ token: String? = nil) { self.token = token }
    public func read() -> String? { lock.withLock { token } }
    public func save(_ token: String) throws { lock.withLock { self.token = token } }
    public func delete() { lock.withLock { token = nil } }
}

public enum GitHubSignInError: Error, Hashable, Sendable, LocalizedError {
    /// This build has no GitHub app to sign in with.
    case notConfigured
    case denied
    case expired
    case keychain(OSStatus)
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: kitString("Signing in with GitHub isn’t available in this build.")
        case .denied: kitString("The sign-in was cancelled on GitHub.")
        case .expired: kitString("The code expired. Start again to get a new one.")
        case .keychain(let s): kitString("The token couldn’t be saved in the Keychain (\(Int(s))).")
        case .unexpected(let m): m
        }
    }
}

/// The code the user enters on github.com.
public struct DeviceCode: Hashable, Sendable, Decodable {
    public var deviceCode: String
    public var userCode: String
    public var verificationURI: URL
    public var interval: Int
    public var expiresIn: Int

    enum CodingKeys: String, CodingKey {
        case interval
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
    }
}

/// GitHub's device flow: show a code, the user enters it on github.com, the app gets
/// a token. It is for a GitHub App with read access to pull requests only.
public struct GitHubDeviceFlow: Sendable {
    public var clientID: String
    public var http: any HTTPClient
    /// Waits between two polls; tests pass one that doesn't wait.
    public var sleep: @Sendable (Duration) async throws -> Void

    public init(clientID: String, http: any HTTPClient = URLSessionHTTPClient(),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.clientID = clientID
        self.http = http
        self.sleep = sleep
    }

    /// The client id this build carries in its Info.plist, if any.
    public static var bundledClientID: String? {
        let id = Bundle.main.object(forInfoDictionaryKey: "MobcleanGitHubClientID") as? String
        return id?.isEmpty == false ? id : nil
    }

    public func start() async throws -> DeviceCode {
        guard !clientID.isEmpty else { throw GitHubSignInError.notConfigured }
        let data = try await http.postForm(URL(string: "https://github.com/login/device/code")!, ["client_id": clientID])
        do {
            return try JSONDecoder().decode(DeviceCode.self, from: data)
        } catch {
            throw GitHubSignInError.unexpected(String(decoding: data, as: UTF8.self))
        }
    }

    /// Polls until the user entered the code, or it failed.
    public func token(for code: DeviceCode) async throws -> String {
        struct Answer: Decodable {
            var accessToken: String?
            var error: String?
            var interval: Int?
            enum CodingKeys: String, CodingKey {
                case error, interval
                case accessToken = "access_token"
            }
        }
        var interval = max(1, code.interval)
        while true {
            try await sleep(.seconds(interval))
            let data = try await http.postForm(URL(string: "https://github.com/login/oauth/access_token")!, [
                "client_id": clientID, "device_code": code.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ])
            let answer = try JSONDecoder().decode(Answer.self, from: data)
            if let token = answer.accessToken, !token.isEmpty { return token }
            switch answer.error {
            case "authorization_pending": continue
            case "slow_down": interval = answer.interval ?? interval + 5
            case "expired_token": throw GitHubSignInError.expired
            case "access_denied": throw GitHubSignInError.denied
            default: throw GitHubSignInError.unexpected(answer.error ?? String(decoding: data, as: UTF8.self))
            }
        }
    }
}
