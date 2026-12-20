import Foundation
import Observation

/// What agents can ask this app, put together: the connections, the socket and the
/// requests. One for the app's life.
@MainActor
@Observable
public final class AgentService {
    public enum Status: Hashable, Sendable {
        case off
        case listening
        /// Another copy of mobclean takes the requests; this one does when it quits.
        case anotherCopy
        case failed(String)
    }

    public let store: AgentStore
    public let requests: AgentRequests
    public private(set) var status: Status = .off

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let retry: Duration
    @ObservationIgnored private var socket: AgentSocket?
    @ObservationIgnored private var watchesFolders = false
    @ObservationIgnored private var starting: Task<Void, Never>?

    /// `helper` is the CLI inside the app: the only program that can ask.
    public convenience init(scanner: any ScannerClient, preferences: Preferences, helper: URL, directory: URL = MobcleanFolder.url()) {
        self.init(scanner: scanner, preferences: preferences, directory: directory, check: .bundled(helper: helper))
    }

    init(scanner: any ScannerClient, preferences: Preferences, directory: URL, check: PeerCheck, retry: Duration = .seconds(15)) {
        self.preferences = preferences
        self.retry = retry
        store = AgentStore(directory: directory)
        requests = AgentRequests(scanner: scanner, preferences: preferences)
        store.onDisconnect = { [weak requests] in requests?.cancel(agent: $0) }
        requests.beforeApproving = { [weak store] in store?.reload() }
        socket = AgentSocket(directory: directory, check: check) { [weak self] call in
            await self?.answer(call) ?? AgentReply(error: .notReady)
        }
    }

    /// Takes requests from now on, and tells servers the project folders.
    public func start() {
        guard starting == nil, let socket else { return }
        starting = Task { [weak self, retry] in
            while !Task.isCancelled {
                do {
                    try socket.start()
                    self?.status = .listening
                    self?.shareFolders()
                    return
                } catch {
                    let status: Status = error as? AgentSocket.SocketError == .inUse ? .anotherCopy : .failed(String(describing: error))
                    if self?.status != status {
                        self?.status = status
                        AgentSocket.log.error("agents can't ask this copy of mobclean: \(String(describing: error), privacy: .public)")
                    }
                }
                try? await Task.sleep(for: retry)
            }
        }
    }

    public func stop() {
        starting?.cancel()
        starting = nil
        socket?.stop()
        status = .off
    }

    /// A scan that names no folder uses the app's: written now, and when they change. Only
    /// the copy that answers agents writes them.
    private func shareFolders() {
        guard status == .listening else { return }
        if !watchesFolders {
            watchesFolders = true
            withObservationTracking {
                _ = (preferences.projectFolders, preferences.scanOptions.devicePrefixes)
            } onChange: { [weak self] in
                Task { @MainActor in
                    self?.watchesFolders = false
                    self?.shareFolders()
                }
            }
        }
        let (folders, prefixes) = (preferences.projectFolders, preferences.scanOptions.devicePrefixes)
        // A damaged file is left alone; `store.isUnreadable` says so.
        try? store.setScan(folders: folders, devicePrefixes: prefixes)
    }

    /// Every call is checked against the connections as they are now.
    func answer(_ call: AgentCall) async -> AgentReply {
        guard preferences.onboarded else { return AgentReply(error: .notReady) }
        store.reload()
        guard let agent = store.connection(call.connection) else { return AgentReply(error: .notConnected(call.connection)) }
        switch call.operation {
        case .clean(let ids):
            do {
                return AgentReply(request: .init(try requests.submit(ids: ids, from: agent)))
            } catch {
                return AgentReply(error: error)
            }
        case .status(let id, let wait):
            guard let r = await requests.settled(id, agent: agent.id, wait: wait) else { return AgentReply(error: .unknownRequest) }
            return AgentReply(request: .init(r))
        }
    }
}
