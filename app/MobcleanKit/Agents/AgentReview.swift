import Foundation
import Observation

/// What the screens show of agents' requests, and how the user answers them.
///
/// It keeps two promises for the views. What a screen shows isn't swapped for something
/// else while the user is at it: a request that arrives waits behind a row of its own.
/// And what is approved is what was on screen, for long enough to be seen: a click or a
/// key press meant for something else does nothing.
@MainActor
@Observable
public final class AgentReview {
    /// What the menu bar panel is about.
    public enum Panel: Hashable, Sendable {
        /// The user's own scans and cleans.
        case own
        case request(String)
        case list([String])
    }

    /// Where a request can be approved.
    public enum Surface: Hashable, Sendable { case panel, sheet }

    /// How long something to approve has to be on screen first.
    public nonisolated static let settleTime: Duration = .seconds(1)

    public let requests: AgentRequests
    /// The request in the main window's sheet. Only the user opens one, and it stays until
    /// the user closes it, whatever happens to it.
    public private(set) var reviewing: String?

    /// The panel's content since it opened; nil while it is closed.
    private var pinned: Panel?
    /// The request each surface has shown for long enough.
    private var settled: [Surface: String] = [:]
    /// The user's own clean has something to say in the panel, which comes first.
    @ObservationIgnored private let ownCleanShows: @MainActor () -> Bool
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    public init(requests: AgentRequests, ownCleanShows: @escaping @MainActor () -> Bool = { false },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.requests = requests
        self.ownCleanShows = ownCleanShows
        self.sleep = sleep
    }

    /// The requests to show, the oldest first: open, or over and not seen yet.
    public var shown: [AgentRequest] { requests.requests.filter { !$0.isDismissed } }

    // MARK: The menu bar panel

    public var panel: Panel { pinned ?? (ownCleanShows() ? .own : ofRequests) }

    private var ofRequests: Panel {
        let ids = shown.map(\.id)
        return ids.isEmpty ? .own : ids.count == 1 ? .request(ids[0]) : .list(ids)
    }

    /// The requests the open panel doesn't show.
    public var notInPanel: [AgentRequest] {
        let there: [String] = switch panel {
        case .own: []
        case .request(let id): [id]
        case .list(let ids): ids
        }
        return shown.filter { !there.contains($0.id) }
    }

    public func panelOpened() {
        settled[.panel] = nil
        pinned = panel
    }

    /// An answer the user gave or saw in the panel is put away with it.
    public func panelClosed() {
        let there: [String] = switch pinned {
        case .request(let id): [id]
        case .list(let ids): ids
        default: []
        }
        for id in there where requests.request(id)?.state == .denied { requests.dismiss(id) }
        settled[.panel] = nil
        pinned = nil
    }

    /// The user asked for the requests the panel isn't showing.
    public func showRequestsInPanel() {
        let next = ofRequests
        // The same content stays on screen, and its wait isn't started again.
        guard next != pinned else { return }
        settled[.panel] = nil
        pinned = next
    }

    /// The user has seen how a request ended.
    public func dismiss(_ id: String) {
        requests.dismiss(id)
        guard let was = pinned else { return }
        switch was {
        case .own: break
        case .request: showRequestsInPanel()
        case .list(let ids):
            let left = ids.filter { i in shown.contains { $0.id == i } }
            if left.isEmpty { showRequestsInPanel() } else { pinned = .list(left) }
        }
    }

    // MARK: The sheet

    public func review(_ id: String) {
        guard requests.request(id) != nil else { return }
        // The same sheet stays on screen, and its wait isn't started again.
        if reviewing != id { settled[.sheet] = nil }
        reviewing = id
    }

    /// Leaves the sheet without answering. A request that is over is put away with it.
    public func closeReview() {
        guard let id = reviewing else { return }
        settled[.sheet] = nil
        reviewing = nil
        if requests.request(id)?.isOpen == false { dismiss(id) }
    }

    // MARK: Answering

    /// The surface shows this request's items from now on, until the task is cancelled. It
    /// can be approved there once they were on screen for `settleTime`.
    public func settle(_ id: String, on surface: Surface) async {
        settled[surface] = nil
        do { try await sleep(Self.settleTime) } catch { return }
        if !Task.isCancelled { settled[surface] = id }
    }

    /// The surface shows something else now, or nothing.
    public func left(_ surface: Surface) { settled[surface] = nil }

    /// Whether the surface showed it for long enough to be answered.
    public func isSettled(_ id: String, on surface: Surface) -> Bool { settled[surface] == id }

    /// The user approved `items` of the request as `seen`, which is what the surface shows.
    /// False, and nothing is removed, when it changed since or only just appeared.
    @discardableResult
    public func approve(_ seen: AgentRequest, items: [Item], on surface: Surface) -> Bool {
        let picked = Set(items.map(\.id))
        guard !picked.isEmpty, isSettled(seen.id, on: surface), requests.request(seen.id) == seen,
              picked.isSubset(of: seen.ticked) else { return false }
        settled[surface] = nil
        return requests.approve(seen.id, only: picked)
    }

    /// The user approved bringing back what the sheet shows. Like `approve`, only as `seen` and
    /// after a moment on screen.
    @discardableResult
    public func approveBringingBack(_ seen: AgentRequest) -> Bool {
        guard isSettled(seen.id, on: .sheet), requests.request(seen.id) == seen else { return false }
        settled[.sheet] = nil
        return requests.approveBringingBack(seen.id)
    }

    /// The user denied these. One already being removed goes on.
    public func deny(_ ids: [String]) {
        for id in ids { requests.deny(id) }
    }
}
