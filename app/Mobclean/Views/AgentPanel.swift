import MobcleanKit
import SwiftUI

/// The menu bar panel when agents ask for something: one request, or the list of them.
struct AgentPanel: View {
    let review: AgentReview

    var body: some View {
        switch review.panel {
        case .own: EmptyView()
        case .request(let id):
            if let r = review.requests.request(id) { RequestContent(review: review, request: r) }
        case .list(let ids):
            ListContent(review: review, requests: ids.compactMap(review.requests.request))
        }
        AgentFooter()
    }
}

// MARK: - One request

private struct RequestContent: View {
    let review: AgentReview
    let request: AgentRequest

    var body: some View {
        switch request.state {
        case .checking:
            Header(request: request)
                .containerID("agent.panel.checking")
            AgentChecking(request: request)
            DenyButton(review: review, ids: [request.id], title: "Don’t Allow")
        case .waiting:
            if let record = request.record {
                WaitingToBringBack(review: review, request: request, record: record)
            } else {
                Waiting(review: review, request: request)
            }
        case .restoring: AgentRestoring(request: request).containerID("agent.panel.restoring")
        case .removing(let p): Removing(review: review, request: request, progress: p)
        default: Over(review: review, request: request)
        }
    }
}

private struct Header: View {
    let request: AgentRequest

    var body: some View {
        HStack(spacing: 12) {
            AgentMark(agent: request.agent)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: request.purpose == .clean ? appString("\(request.agent.displayName) wants to clean") : AgentText.title(request)).font(.title3.bold())
                TimelineView(.periodic(from: .now, by: 10)) { t in
                    Text(verbatim: AgentText.connection(request) + " · " + AgentText.expires(request, at: t.date))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct Waiting: View {
    @Environment(\.reviewRequest) private var openReview
    let review: AgentReview
    let request: AgentRequest

    var body: some View {
        let safe = request.safeItems, quick = request.quickItems, toReview = request.reviewItems
        Header(request: request)
            .containerID("agent.panel.waiting")
            .settles(request, on: .panel, review)
        WentAlone(request: request)
        if !safe.isEmpty {
            Card(spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: appString("\(safe.count) items are safe")).fontWeight(.semibold)
                    Spacer()
                    let bytes = safe.reduce(0) { $0 + $1.bytes }
                    if bytes > 0 { Bytes(bytes).font(.title2.bold()).foregroundStyle(Color.accentColor) }
                }
                Text(verbatim: AgentText.kinds(safe)).font(.caption).foregroundStyle(.secondary)
                // What the button below removes, by name.
                ForEach(quick) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: item.name.onOneLine).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if !item.isBranch { Bytes(item.bytes).foregroundStyle(.secondary) }
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        if !toReview.isEmpty {
            Notice(tint: .orange, symbol: "exclamationmark.triangle") {
                Text(verbatim: appString("\(toReview.count) items need you.")).bold().foregroundStyle(.orange)
                    + Text(verbatim: " " + (toReview.count == 1 ? AgentText.warning(toReview[0])?.head ?? toReview[0].name.onOneLine + "." : ""))
                    + Text(verbatim: " ") + Text("They stay unless you tick them.")
            }
        }
        FetchNotice(request: request)
        Button { openReview(request.id) } label: {
            Text(verbatim: appString("Review \(request.askedCount) Items…")).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent).controlSize(.large)
        .accessibilityIdentifier("agent.panel.review")
        if !quick.isEmpty {
            Button { review.approve(request, items: quick, on: .panel) } label: {
                Text(verbatim: appString("Remove Only the \(quick.count) Safe Items")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass).controlSize(.large)
            .disabled(!review.isSettled(request.id, on: .panel))
            .accessibilityIdentifier("agent.panel.removeSafe")
        }
        DenyButton(review: review, ids: [request.id], title: "Don’t Allow")
        Text("mobclean can’t verify which app is using this connection: another program on this Mac could ask in its name.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Something to bring back: the whole of it is in the sheet, where it is approved.
private struct WaitingToBringBack: View {
    @Environment(\.reviewRequest) private var openReview
    let review: AgentReview
    let request: AgentRequest
    let record: HistoryRecord

    var body: some View {
        Header(request: request)
            .containerID("agent.panel.waiting")
        Card(spacing: 4) {
            Text(verbatim: record.name.onOneLine).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            Text(verbatim: AgentText.removed(record)).font(.caption).foregroundStyle(.secondary)
        }
        Button { openReview(request.id) } label: { Text("Review…").frame(maxWidth: .infinity) }
            .buttonStyle(.glassProminent).controlSize(.large)
            .accessibilityIdentifier("agent.panel.review")
        DenyButton(review: review, ids: [request.id], title: "Don’t Allow")
        Text("mobclean can’t verify which app is using this connection: another program on this Mac could ask in its name.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

private struct Removing: View {
    @Environment(\.reviewRequest) private var openReview
    let review: AgentReview
    let request: AgentRequest
    let progress: CleanProgress

    var body: some View {
        HStack(spacing: 14) {
            Ring(fraction: Double(progress.doneCount) / Double(max(1, progress.items.count)),
                 label: "\(progress.doneCount)/\(progress.items.count)")
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: progress.stopRequested ? appString("Stopping…")
                    : appString("Removing \(progress.items.count) items for \(request.agent.displayName)…")).font(.title3.bold())
                if request.isWithoutAsking {
                    Text("Without asking, as you chose in Settings.").font(.caption).foregroundStyle(.secondary)
                }
                if let current = progress.current {
                    Text(verbatim: current.name.onOneLine).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .containerID("agent.panel.removing")
        ProgressView(value: progress.fraction).accessibilityLabel(Text("Cleaning progress"))
        HStack {
            Button { openReview(request.id) } label: { Text("Show Details").frame(maxWidth: .infinity) }
            Button("Stop After This Item") { review.requests.stopAfterCurrentItem(request.id) }
                .disabled(progress.stopRequested)
        }
        .buttonStyle(.glass)
    }
}

/// How a request ended.
private struct Over: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openMain) private var openMain
    @Environment(\.reviewRequest) private var openReview
    let review: AgentReview
    let request: AgentRequest

    var body: some View {
        if let ending = AgentText.ending(request) {
            HStack(alignment: .top, spacing: 12) {
                AgentMark(agent: request.agent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ending.title).font(.title3.bold())
                    Text(verbatim: ending.text).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .containerID("agent.panel.over")
        }
        HStack {
            Spacer()
            switch request.state {
            case .done, .refused, .notBroughtBack:
                Button("Show Details") { openReview(request.id) }.buttonStyle(.glass)
                    .accessibilityIdentifier("agent.panel.details")
            case .canceled where request.purpose == .clean:
                Button("Open Overview") { openMain(.overview); review.dismiss(request.id) }.buttonStyle(.glass)
            case .denied, .expired, .broughtBack:
                Button("Show in History") {
                    model.showHistory(.agents)
                    openMain(.history)
                    review.dismiss(request.id)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("agent.panel.history")
            default: EmptyView()
            }
            Button("OK") { review.dismiss(request.id) }.buttonStyle(.glassProminent)
                .accessibilityIdentifier("agent.panel.ok")
        }
    }
}

// MARK: - Several requests

private struct ListContent: View {
    @Environment(\.reviewRequest) private var openReview
    let review: AgentReview
    let requests: [AgentRequest]

    var body: some View {
        // Removing already: the user said yes to it.
        let unanswered = requests.filter { $0.state == .checking || $0.state == .waiting }
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: unanswered.isEmpty ? appString("\(requests.count) requests of agents")
                : appString("\(unanswered.count) requests are waiting for you")).font(.title3.bold())
            Text("Each request is approved on its own.").font(.caption).foregroundStyle(.secondary)
        }
        .containerID("agent.panel.list")
        VStack(spacing: 0) {
            ForEach(requests) { r in
                HStack(spacing: 10) {
                    AgentMark(agent: r.agent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: r.agent.displayName).fontWeight(.semibold)
                        ForEach(Array(lines(r).enumerated()), id: \.offset) { Text(verbatim: $0.element) }
                            .font(.caption).foregroundStyle(.secondary)
                        if r.state == .waiting || r.state == .checking {
                            TimelineView(.periodic(from: .now, by: 10)) { t in
                                Text(verbatim: AgentText.expires(r, at: t.date)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    if hasDetails(r) {
                        Button(r.isOpen ? "Review…" : "Show…") { openReview(r.id) }
                            .buttonStyle(.glass)
                            .accessibilityLabel(Text(verbatim: appString("Review the request of \(r.agent.displayName)")))
                            .accessibilityIdentifier("agent.panel.review.\(r.agent.id)")
                    } else {
                        Button("OK") { review.dismiss(r.id) }.buttonStyle(.glass)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                if r.id != requests.last?.id { Divider() }
            }
        }
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        if !unanswered.isEmpty { DenyButton(review: review, ids: unanswered.map(\.id), title: "Don’t Allow Any") }
    }

    /// The others are told whole by their line.
    private func hasDetails(_ r: AgentRequest) -> Bool {
        switch r.state {
        case .denied, .expired, .canceled: false
        default: true
        }
    }

    private func lines(_ r: AgentRequest) -> [String] {
        switch r.state {
        case .checking: return [r.purpose == .clean ? appString("Checking \(r.ids.count) items…") : appString("Reading the history…")]
        case .waiting:
            if let record = r.record { return [record.name.onOneLine, AgentText.removed(record)] }
            let bytes = r.offered.reduce(0) { $0 + $1.bytes }
            let size = bytes > 0 ? " · " + ByteFormat.string(bytes) : ""
            return [appString("Remove \(r.offered.count) items") + size]
        case .restoring: return [appString("Bringing it back…")]
        case .removing(let p): return [appString("\(p.doneCount) of \(p.items.count) done")]
        default: return [AgentText.ending(r)?.title ?? ""]
        }
    }
}

// MARK: - Pieces

/// Safe items of this request that went before the user was asked about the others.
struct WentAlone: View {
    let request: AgentRequest

    var body: some View {
        if let text = AgentText.wentAlone(request) {
            let isWhole = request.withoutAsking.map { $0.removedCount == $0.items.count } ?? true
            Notice(tint: isWhole ? .green : .orange, symbol: isWhole ? "checkmark" : "exclamationmark.triangle") { Text(verbatim: text) }
                .containerID("agent.wentAlone")
        }
    }
}

private struct DenyButton: View {
    let review: AgentReview
    let ids: [String]
    let title: LocalizedStringKey

    var body: some View {
        Button { review.deny(ids) } label: { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.link)
            .accessibilityIdentifier("agent.panel.deny")
    }
}

private struct AgentFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.showSettings) private var showSettings
    @AppStorage(SettingsPane.key) private var pane = SettingsPane.general

    var body: some View {
        Divider()
        HStack {
            if let disk = model.disk {
                Text(verbatim: appString("\(ByteFormat.whole(disk.free)) free of \(ByteFormat.whole(disk.total))"))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Agent Settings…") {
                pane = .agents
                showSettings()
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("agent.panel.settings")
        }
        .font(.caption)
    }
}

/// Requests the open panel doesn't show: below everything else, so nothing moves under
/// the pointer when one arrives.
struct OtherRequestsRow: View {
    let review: AgentReview

    var body: some View {
        Button { review.showRequestsInPanel() } label: {
            HStack {
                Image(systemName: "bell.badge").foregroundStyle(.orange).accessibilityHidden(true)
                Text(verbatim: AgentText.waiting(review.notInPanel)).fontWeight(.semibold).lineLimit(1)
                Spacer()
                Text("Show")
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .padding(12)
            .contentShape(.rect)
            .background(.orange.opacity(0.14), in: .rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agent.panel.others")
    }
}

/// The main window's way to the requests, for when the menu bar icon is off.
struct AgentSidebarCard: View {
    @Environment(AgentReview.self) private var review: AgentReview?
    @Environment(AppModel.self) private var model

    var body: some View {
        if let review, let first = review.shown.first(where: \.isOpen) ?? review.shown.first {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: AgentText.waiting(review.shown)).fontWeight(.semibold)
                Button(first.isOpen ? "Review…" : "Show…") { review.review(first.id) }.buttonStyle(.glass)
                    .accessibilityIdentifier("agent.sidebar.review")
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.orange.opacity(0.14), in: .rect(cornerRadius: 12))
            .containerID("agent.sidebar")
        }
    }
}

/// Opens a request in the main window.
struct ReviewRequestAction {
    let run: @MainActor (String) -> Void
    @MainActor func callAsFunction(_ id: String) { run(id) }
}

extension EnvironmentValues {
    @Entry var reviewRequest = ReviewRequestAction { _ in }
}
