import Foundation
import Observation
import os

/// The removals and the restores agents ask for, from the moment one arrives to its result. It scans
/// again before the user sees anything, and runs the clean itself once the user approves.
///
/// For the approval screens:
/// - `requests` has them all, the newest last; `waiting` the ones to answer.
/// - `onWaiting` says when one is ready to be answered.
/// - `setTicked`, then `approve`, or `deny`. Only the app's own code can call them: no
///   message of the socket does.
///
/// The one other way to a removal is `Preferences.agentsRemoveWithoutAsking`, which only the
/// user turns on, for the safe items of a request, once this app's scan found them so.
@MainActor
@Observable
public final class AgentRequests {
    /// How long a request waits for the user, from its arrival.
    public nonisolated static let lifetime: TimeInterval = 10 * 60
    /// How many can be open at once, in all and for one agent.
    nonisolated static let maxOpen = 8
    nonisolated static let maxOpenPerAgent = 3
    /// How many that are over stay in `requests`.
    nonisolated static let keptFinished = 20

    public private(set) var requests: [AgentRequest] = []
    /// Told when a request is ready for the user to answer.
    @ObservationIgnored public var onWaiting: (@MainActor (AgentRequest) -> Void)?
    /// Told when one isn't waiting any more: answered, expired or canceled.
    @ObservationIgnored public var onNotWaiting: (@MainActor (String) -> Void)?
    /// Told when safe items went without asking, or were tried: the user hears about it.
    /// The request can still wait for the user, for its other items.
    @ObservationIgnored public var onRemovedWithoutAsking: (@MainActor (AgentRequest) -> Void)?
    /// Told when a clean ended, with the ids that went.
    @ObservationIgnored public var onCleaned: (@MainActor (Set<String>) -> Void)?
    /// Told when something is back, with the removal that was undone.
    @ObservationIgnored public var onBroughtBack: (@MainActor (HistoryRecord, BroughtBack) -> Void)?
    /// Told when one was denied or expired, and the history has it.
    @ObservationIgnored public var onRecorded: (@MainActor () -> Void)?

    /// Reads the connections again, which cancels the requests of an agent that lost its.
    @ObservationIgnored var beforeApproving: (@MainActor () -> Void)?

    /// Whether the user still has this agent connected.
    @ObservationIgnored var isConnected: @MainActor (String) -> Bool = { _ in true }

    @ObservationIgnored public var usage: UsageTracker?
    @ObservationIgnored private let scanner: any ScannerClient
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var expiries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var stops: [String: ProcessInterrupt] = [:]
    /// What each request was scanned with: its clean gets the same.
    @ObservationIgnored private var options: [String: ScanOptions] = [:]
    /// Not over yet: scans, cleans and records. Tests wait for them.
    @ObservationIgnored private var work: [UUID: Task<Void, Never>] = [:]

    public init(scanner: any ScannerClient, preferences: Preferences, now: @escaping () -> Date = { .now }) {
        self.scanner = scanner
        self.preferences = preferences
        self.now = now
        // From that moment on, also for what is already going: it ends with the item being
        // removed, and the user is asked about the others.
        preferences.onAskAgain = { [weak self] in
            guard let self else { return }
            for r in requests where r.isWithoutAsking { stopAfterCurrentItem(r.id) }
        }
    }

    public func request(_ id: String) -> AgentRequest? { requests.first { $0.id == id } }
    public var open: [AgentRequest] { requests.filter(\.isOpen) }
    /// The ones the user has to answer, the oldest first.
    public var waiting: [AgentRequest] { requests.filter { $0.state == .waiting } }
    /// Something is being removed or brought back: the app must not quit or update now.
    public var isWorking: Bool {
        requests.contains { r in
            if case .removing = r.state { return true }
            return r.state == .restoring
        }
    }

    // MARK: What the user decides

    /// Ticks or unticks an item of a request that is waiting.
    public func setTicked(_ on: Bool, item: String, in id: String) {
        change(id) { r in
            guard r.state == .waiting, r.offered.contains(where: { $0.id == item }) else { return }
            if on { r.ticked.insert(item) } else { r.ticked.remove(item) }
        }
    }

    /// The user approved the ticked items, as `request(id)` shows them: they are removed
    /// now. False, and nothing is, when it isn't waiting any more or nothing is ticked.
    /// `only` approves these of the ticked items and leaves the others.
    @discardableResult
    public func approve(_ id: String, only: Set<String>? = nil) -> Bool {
        expireOverdue()
        beforeApproving?()
        guard let r = request(id), r.state == .waiting, r.purpose == .clean, let options = options[id] else { return false }
        let items = r.tickedItems.filter { only?.contains($0.id) ?? true }
        let approved = items.compactMap(ApprovedItem.init)
        guard !items.isEmpty, approved.count == items.count else { return false }
        let stop = ProcessInterrupt()
        stops[id] = stop
        expiries.removeValue(forKey: id)?.cancel()
        change(id) {
            $0.ticked = Set(items.map(\.id))
            $0.state = .removing(CleanProgress(items: items))
        }
        let answer = RequestAnswer(agent: r.agent.id, requestID: id, asked: r.offered.count)
        run { await $0.clean(id, items, approved, answer, options, stop) }
        return true
    }

    /// The user approved bringing back what `request(id)` shows. It always takes this: no
    /// setting lets it go without asking. False, and nothing is done, when it isn't waiting.
    @discardableResult
    public func approveBringingBack(_ id: String) -> Bool {
        expireOverdue()
        beforeApproving?()
        guard let r = request(id), r.state == .waiting, r.purpose != .clean, let record = r.record else { return false }
        expiries.removeValue(forKey: id)?.cancel()
        change(id) { $0.state = .restoring }
        run { await $0.bringBack(r, record) }
        return true
    }

    /// The user didn't allow it. Nothing is removed, and the history says so.
    public func deny(_ id: String) {
        expireOverdue()
        if request(id)?.isWithoutAsking == true {
            // It ends with the item being removed, and is denied then.
            change(id) { $0.isDenied = true }
            stopAfterCurrentItem(id)
            return
        }
        close(id, as: .denied, recording: .denied)
    }

    /// Stops a clean once the item being removed is done.
    public func stopAfterCurrentItem(_ id: String) {
        change(id) { r in
            guard case .removing(var p) = r.state else { return }
            p.stopRequested = true
            r.state = .removing(p)
        }
        stops[id]?.request()
    }

    /// Puts a request that is over away: no screen shows it any more. It stays here, as
    /// its agent can still ask how it ended.
    public func dismiss(_ id: String) {
        change(id) { if !$0.isOpen { $0.isDismissed = true } }
    }

    /// The agent was disconnected: what it asked and isn't approved yet is canceled. What
    /// is going without asking was approved by nobody either: it ends with the item being
    /// removed, and is canceled then.
    func cancel(agent: String) {
        for r in requests where r.agent.id == agent {
            if r.isWithoutAsking, case .removing = r.state {
                change(r.id) { $0.isCanceled = true }
                stopAfterCurrentItem(r.id)
            } else {
                close(r.id, as: .canceled)
            }
        }
    }

    // MARK: What agents ask

    /// Takes a request and starts checking it. Asking again for the same items while the
    /// first request is open gives that one: an agent whose call timed out may do it.
    func submit(_ purpose: AgentRequest.Purpose = .clean, ids: [String], from agent: AgentConnection) throws(AgentError) -> AgentRequest {
        expireOverdue()
        if let same = open.first(where: { $0.agent.id == agent.id && $0.purpose == purpose && Set($0.ids) == Set(ids) }) { return same }
        guard open.count < Self.maxOpen, open.count(where: { $0.agent.id == agent.id }) < Self.maxOpenPerAgent else { throw .tooManyRequests }
        let id = "req-" + (0..<16).map { _ in String("0123456789abcdefghijklmnopqrstuvwxyz".randomElement()!) }.joined()
        let at = now()
        let expires = Self.expiry(from: at)
        let r = AgentRequest(id: id, agent: agent, purpose: purpose, ids: ids, receivedAt: at, expiresAt: expires)
        requests.append(r)
        forgetOld()
        if purpose == .clean {
            // A scan of its own, with a git fetch: what the agent saw can be older.
            var opts = preferences.scanOptions
            opts.noFetch = false
            options[id] = opts
            checks[id] = run { [opts] in await $0.check(id, opts) }
        } else {
            checks[id] = run { await $0.lookUp(id) }
        }
        expiries[id] = Task { [weak self] in
            while let self, self.request(id)?.isOpen == true {
                // In steps: a Mac that slept wakes up past the end.
                let left = (self.request(id)?.expiresAt ?? expires).timeIntervalSince(self.now())
                try? await Task.sleep(for: .seconds(min(30, max(0.05, left))))
                if Task.isCancelled { return }
                self.expireOverdue()
            }
        }
        return r
    }

    /// An agent's request, when it ends or `wait` goes by. Nil when it has none by this id.
    func settled(_ id: String, agent: String, wait: Duration) async -> AgentRequest? {
        let end = ContinuousClock.now + wait
        while true {
            expireOverdue()
            guard let r = request(id), r.agent.id == agent else { return nil }
            guard r.isOpen, ContinuousClock.now < end, !Task.isCancelled else { return r }
            try? await Task.sleep(for: min(.milliseconds(200), end - .now))
        }
    }

    // MARK: How it goes

    private func check(_ id: String, _ opts: ScanOptions) async {
        do {
            let scanned = try await scanner.scan(options: opts) { [weak self] p in
                Task { @MainActor in self?.change(id) { if $0.state == .checking, !p.isBehind($0.checkProgress) { $0.checkProgress = p } } }
            }
            guard !Task.isCancelled else { return }
            let report = AppModel.applyingChoices(scanned, tieDevicesToTasks: preferences.tieDevicesToTasks, gitHub: preferences.gitHub)
            expireOverdue()
            change(id) { r in
                guard r.state == .checking else { return }
                r.checkProgress = nil
                r.problems = report.problems
                let found = Dictionary(report.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                r.items = r.ids.compactMap { found[$0] }
                r.unknownIDs = r.ids.filter { found[$0] == nil }
                r.ticked = Self.tickedAtFirst(r)
                r.state = !r.unknownIDs.isEmpty ? .refused(.unknownIDs) : r.offered.isEmpty ? .refused(.nothingToRemove) : .waiting
            }
        } catch {
            guard !Task.isCancelled else { return }
            let message = AppModel.message(error)
            change(id) { if $0.state == .checking { $0.state = .checkFailed(message) } }
        }
        checks[id] = nil
        guard let r = request(id) else { return }
        if r.state != .waiting { return ended(id) }
        if startWithoutAsking(id) { return }
        // Looking at the connections again can have canceled it.
        if let r = request(id), r.state == .waiting { onWaiting?(r) }
    }

    /// Finds what to bring back in the history, which is all the user is shown about it.
    private func lookUp(_ id: String) async {
        guard let asked = request(id) else { return }
        do {
            let records = try await scanner.history()
            guard !Task.isCancelled else { return }
            expireOverdue()
            change(id) { r in
                guard r.state == .checking else { return }
                switch Self.removal(asked.ids[0], for: asked.purpose, in: records) {
                case .success(let record):
                    r.record = record
                    r.state = .waiting
                case .failure(let why):
                    if why == .unknownIDs { r.unknownIDs = r.ids }
                    r.state = .refused(why)
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            let message = AppModel.message(error)
            change(id) { if $0.state == .checking { $0.state = .checkFailed(message) } }
        }
        checks[id] = nil
        guard let r = request(id) else { return }
        if r.state == .waiting { onWaiting?(r) } else { ended(id) }
    }

    /// The removal to undo for this id, the newest there is. `records` have the newest first.
    /// The one chosen here is the one brought back: the CLI is told its saved commit.
    static func removal(_ id: String, for purpose: AgentRequest.Purpose, in records: [HistoryRecord]) -> Result<HistoryRecord, AgentRequest.Refusal> {
        let removed = records.filter { $0.event == .removed && $0.itemID == id }
        guard !removed.isEmpty else { return .failure(.unknownIDs) }
        let possible = removed.filter { r in
            switch purpose {
            case .clean: false
            case .restore: r.category == SidebarSection.worktreeCategory || (r.isBranch && r.restorable != false)
            case .recreate: r.device != nil
            }
        }
        guard let newest = possible.first else { return .failure(.notRestorable) }
        if let open = possible.first(where: { !HistoryGroup.wasBroughtBack($0, in: records) }) { return .success(open) }
        // A branch may be gone again, deleted by hand: History offers it then too, and the CLI
        // refuses one that is there.
        return newest.isBranch ? .success(newest) : .failure(.alreadyBack)
    }

    /// Restores or recreates what the user approved: that very removal, where it was. A
    /// folder, a branch or a device in the way makes the CLI refuse, and nothing changes.
    private func bringBack(_ r: AgentRequest, _ record: HistoryRecord) async {
        let state: AgentRequest.State
        do {
            state = .broughtBack(try await broughtBack(r, record))
        } catch let why as AgentRequest.NotBroughtBack {
            state = .notBroughtBack(why)
        } catch {
            state = .notBroughtBack(.init(reason: r.purpose == .restore ? .restoreFailed : .recreateFailed, message: AppModel.message(error)))
        }
        change(r.id) { $0.state = state }
        let worked = if case .broughtBack = state { true } else { false }
        usage?.track(.broughtBack(r.purpose == .restore ? .restore : .recreate, by: .agent, worked: worked))
        ended(r.id)
        if case .broughtBack(let back) = state { onBroughtBack?(record, back) }
    }

    private func broughtBack(_ r: AgentRequest, _ record: HistoryRecord) async throws -> BroughtBack {
        let records: [HistoryRecord]
        do {
            records = try await scanner.history()
        } catch {
            throw AgentRequest.NotBroughtBack(reason: .historyUnreadable, message: AppModel.message(error))
        }
        // A saved commit names one removal, whatever was removed since. Without one the CLI
        // takes the newest by id, which must still be the one the user saw.
        let isThere = if let ref = record.backupRef {
            records.contains { $0.event == .removed && $0.backupRef == ref }
        } else {
            records.first { $0.event == .removed && $0.itemID == record.itemID }?.id == record.id
        }
        guard isThere else {
            throw AgentRequest.NotBroughtBack(reason: .historyChanged, message: kitString("The history changed after you approved it."))
        }
        let answer = RequestAnswer(agent: r.agent.id, requestID: r.id, asked: 1)
        if r.purpose == .recreate { return BroughtBack(try await scanner.recreate(id: record.itemID, answering: answer)) }
        return BroughtBack(try await scanner.restore(id: record.backupRef ?? record.itemID, path: nil, branch: nil, answering: answer))
    }

    /// What the user approved.
    private func clean(_ id: String, _ items: [Item], _ approved: [ApprovedItem], _ answer: RequestAnswer, _ scanned: ScanOptions, _ stop: ProcessInterrupt) async {
        guard let summary = await remove(id, items, approved, answer, scanned, stop, mayStart: { true }) else { return }
        // What was skipped is reported, never tried again: it isn't what was approved.
        change(id) { $0.state = .done(summary) }
        ended(id)
        onCleaned?(Set(summary.result.removed.map(\.id)))
    }

    /// Removes the safe items of a request that was just checked, when the user's setting
    /// lets them go without asking. False when nothing goes: the user has to answer.
    private func startWithoutAsking(_ id: String) -> Bool {
        guard preferences.agentsRemoveWithoutAsking else { return false }
        beforeApproving?()
        guard let r = request(id), r.state == .waiting, let options = options[id] else { return false }
        let items = r.goesWithoutAsking
        let approved = items.compactMap(ApprovedItem.init)
        guard !items.isEmpty, approved.count == items.count else { return false }
        let stop = ProcessInterrupt()
        stops[id] = stop
        change(id) {
            $0.isWithoutAsking = true
            $0.state = .removing(CleanProgress(items: items))
        }
        let answer = RequestAnswer(agent: r.agent.id, requestID: id, asked: nil)
        run { await $0.cleanWithoutAsking(id, items, approved, answer, options, stop) }
        return true
    }

    /// Still what the user wants, right before it starts: other work can come first.
    private func mayGoWithoutAsking(_ id: String, _ stop: ProcessInterrupt) -> Bool {
        beforeApproving?()
        guard let r = request(id), r.isWithoutAsking else { return false }
        return preferences.agentsRemoveWithoutAsking && !stop.isRequested && isConnected(r.agent.id) && now() < r.expiresAt
    }

    private func cleanWithoutAsking(_ id: String, _ items: [Item], _ approved: [ApprovedItem], _ answer: RequestAnswer, _ scanned: ScanOptions, _ stop: ProcessInterrupt) async {
        let summary = await remove(id, items, approved, answer, scanned, stop) { [weak self] in
            await self?.mayGoWithoutAsking(id, stop) ?? false
        }
        // What wasn't tried is asked about, like the rest.
        let tried = summary?.tried
        // The time it took isn't the user's: they get all of it to answer.
        let expires = tried == nil ? nil : Self.expiry(from: now())
        change(id) { r in
            if let expires { r.expiresAt = expires }
            r.withoutAsking = tried
            r.isWithoutAsking = false
            r.ticked = Self.tickedAtFirst(r)
            if let tried, r.offered.isEmpty { r.state = .done(tried) } else { r.state = .waiting }
        }
        stops[id] = nil
        beforeApproving?()
        if let r = request(id) {
            if !isConnected(r.agent.id) || r.isCanceled { close(id, as: .canceled) }
            if r.isDenied { close(id, as: .denied, recording: .denied) }
        }
        expireOverdue()
        if let tried {
            onCleaned?(Set(tried.result.removed.map(\.id)))
            if let r = request(id) { onRemovedWithoutAsking?(r) }
        }
        guard let r = request(id) else { return }
        if r.state == .waiting { onWaiting?(r) } else { ended(id) }
    }

    /// Whole seconds, as the agent is told.
    private static func expiry(from now: Date) -> Date {
        Date(timeIntervalSince1970: (now.timeIntervalSince1970 + lifetime).rounded(.down))
    }

    private static func tickedAtFirst(_ r: AgentRequest) -> Set<String> { Set(r.offered.filter { $0.verdict == .remove }.map(\.id)) }

    /// Runs the clean. Nil when `mayStart` said no: nothing was tried.
    private func remove(_ id: String, _ items: [Item], _ approved: [ApprovedItem], _ answer: RequestAnswer, _ scanned: ScanOptions,
                        _ stop: ProcessInterrupt, mayStart: @escaping @Sendable () async -> Bool) async -> CleanSummary? {
        // The same scan as before, with its git fetch: the user can take minutes to answer.
        var opts = scanned
        opts.noBranches = !items.hasBranches
        opts.keepBranches = preferences.scanOptions.keepBranches
        opts.alwaysKeep = preferences.scanOptions.alwaysKeep
        // Kept as they come: the hops to the main actor can be late when the clean dies.
        let events = OSAllocatedUnfairLock<[ScanProgress]>(initialState: [])
        // Set once this clean returned: a step of it that hops over later is not about
        // a clean that came after. Its events about items are told apart by their ids.
        let over = OSAllocatedUnfairLock(initialState: false)
        defer { over.withLock { $0 = true } }
        do {
            let result = try await scanner.clean(approved: approved, answering: answer, options: opts, stop: stop, mayStart: mayStart) { [weak self] e in
                events.withLock { $0.append(e) }
                Task { @MainActor in
                    if e.id == nil, over.withLock({ $0 }) { return }
                    self?.change(id) { r in
                        // A late one of an earlier clean isn't about these items.
                        guard case .removing(var p) = r.state, p.receive(e) else { return }
                        r.state = .removing(p)
                    }
                }
            }
            let summary = CleanSummary(items: items, result: result)
            usage?.track(.cleanFinished(summary, by: .agent))
            return summary
        } catch ScannerError.notStarted {
            return nil
        } catch {
            var progress = CleanProgress(items: items)
            for e in events.withLock({ $0 }) { _ = progress.receive(e) }
            let summary = CleanSummary(interrupted: progress, by: error)
            usage?.track(.cleanFinished(summary, by: .agent))
            return summary
        }
    }

    /// Ends a request nobody approved.
    private func close(_ id: String, as state: AgentRequest.State, recording event: HistoryRecord.Event? = nil) {
        guard let r = request(id), r.state == .checking || r.state == .waiting else { return }
        change(id) {
            $0.state = state
            $0.checkProgress = nil
        }
        checks.removeValue(forKey: id)?.cancel()
        ended(id)
        guard let event else { return }
        usage?.track(.agentRequestDeclined(r.purpose, expired: event == .expired))
        let items = r.ids.filter { !r.wentWithoutAsking($0) }.map { id in
            r.purpose == .clean ? RequestedItem(id: id, item: r.items.first { $0.id == id }) : RequestedItem(id: id, record: r.record)
        }
        let action = r.purpose == .clean ? nil : r.purpose.rawValue
        run { model in
            do {
                try await model.scanner.record(RequestRecord(event: event, id: id, agent: r.agent.id, action: action, items: items))
                model.onRecorded?()
            } catch {
                AgentSocket.log.error("a request that ended is not in the history: \(AppModel.message(error), privacy: .public)")
            }
        }
    }

    func expireOverdue() {
        let at = now()
        for r in requests where at >= r.expiresAt { close(r.id, as: .expired, recording: .expired) }
    }

    private func ended(_ id: String) {
        expiries.removeValue(forKey: id)?.cancel()
        stops[id] = nil
        options[id] = nil
        forgetOld()
    }

    /// The oldest finished requests go first: those the user has seen, then the others.
    private func forgetOld() {
        var extra = requests.count { !$0.isOpen } - Self.keptFinished
        for seen in [true, false] {
            requests.removeAll { r in
                guard extra > 0, !r.isOpen, r.isDismissed == seen else { return false }
                extra -= 1
                return true
            }
        }
    }

    private func change(_ id: String, _ edit: (inout AgentRequest) -> Void) {
        guard let i = requests.firstIndex(where: { $0.id == id }) else { return }
        var r = requests[i]
        edit(&r)
        guard r != requests[i] else { return }
        let was = requests[i].state
        requests[i] = r
        if was == .waiting, r.state != .waiting { onNotWaiting?(id) }
    }

    @discardableResult
    private func run(_ body: @escaping @MainActor (AgentRequests) async -> Void) -> Task<Void, Never> {
        let key = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await body(self)
            self.work[key] = nil
        }
        work[key] = task
        return task
    }

    /// Waits for the scans, cleans and records under way.
    func idle() async {
        while let task = work.values.first { await task.value }
    }
}
