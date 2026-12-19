import MobcleanKit
import SwiftUI

struct OverviewScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let safe = model.safeItems
        let summary = model.summary
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Overview").font(.title.bold())
                        if let at = model.report?.finishedAt {
                            (Text("Scanned ") + Text(at, format: .relative(presentation: .named)))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if !safe.isEmpty {
                        Button { model.requestCleanConfirmation(of: safe) } label: {
                            Text("Clean everything safe · \(ByteFormat.string(safe.reduce(0) { $0 + $1.bytes }))…")
                        }
                        .buttonStyle(.glassProminent).controlSize(.large)
                        .disabled(!model.canClean)
                        .accessibilityIdentifier("overview.clean")
                    }
                }
                if let disk = model.disk, let summary {
                    DiskBreakdown(disk: disk, remove: summary.removeBytes, review: summary.reviewBytes)
                }
                if let report = model.report {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                        ForEach(OverviewCard.cards(report)) { card in
                            Button { model.section = card.section } label: { CardView(card: card) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("overview.card.\(card.section.rawValue)")
                        }
                    }
                }
                TidyUp()
            }
            .padding(28)
        }
        .navigationTitle("Overview")
    }

    private struct CardView: View {
        let card: OverviewCard

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Label { card.section.title } icon: { Image(systemName: card.section.symbol).foregroundStyle(Color.accentColor) }
                    .fontWeight(.semibold)
                HStack(spacing: 14) {
                    VStack(alignment: .leading) {
                        Bytes(card.remove).font(.title3.bold()).foregroundStyle(Color.accentColor)
                        Text("safe").font(.caption2).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading) {
                        Bytes(card.review).font(.title3.bold()).foregroundStyle(.orange)
                        Text("review").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text("\(card.removeCount) safe to remove, \(card.reviewCount) to check")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.separator))
            .contentShape(.rect)
        }
    }
}

/// Finished branches, apart from the sizes: they take almost no space. Nothing when there
/// are none.
struct TidyUp: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.findsBranches, let s = model.branchSummary, s.toTidy > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tidy up").fontWeight(.semibold)
                Button { model.section = .branches } label: {
                    HStack(spacing: 14) {
                        Image(systemName: SidebarSection.branches.symbol).font(.title3).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Group {
                                if s.finished == 0 { Text("\(s.review) branches need a look") }
                                else if s.review == 0 { Text("\(s.finished) branches are finished") }
                                else { Text(verbatim: appString("\(s.finished) branches are finished") + ", " + appString("\(s.review) need a look")) }
                            }
                            .fontWeight(.semibold)
                            Text("Left in \(s.repositoriesToTidy) repositories after their tasks ended. They take almost no space.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Show branches").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                    }
                    .padding(16)
                    .background(.background, in: .rect(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(.separator))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("overview.tidyUp")
            }
        }
    }
}

/// The disk as a bar: everything else, safe to remove, for review.
struct DiskBreakdown: View {
    let disk: DiskSpace
    let remove: Int64
    let review: Int64

    var body: some View {
        let used = max(1, disk.total - disk.free)
        let other = max(0, used - remove - review)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(disk.name).fontWeight(.semibold)
                Spacer()
                Text("\(ByteFormat.whole(disk.free)) free of \(ByteFormat.whole(disk.total))").monospacedDigit()
            }
            GeometryReader { geo in
                let w = geo.size.width / CGFloat(max(1, disk.total))
                HStack(spacing: 0) {
                    Rectangle().fill(.gray).frame(width: CGFloat(other) * w)
                    Rectangle().fill(Color.accentColor).frame(width: CGFloat(remove) * w)
                    Rectangle().fill(.orange).frame(width: CGFloat(review) * w)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 14)
            .background(.quaternary)
            .clipShape(.capsule)
            .accessibilityElement()
            .accessibilityLabel(Text("Used: \(ByteFormat.string(other)) other, \(ByteFormat.string(remove)) safe to remove, \(ByteFormat.string(review)) for review"))
            HStack(spacing: 18) {
                legend(.gray, Text("Everything else \(ByteFormat.string(other))"))
                legend(.accentColor, Text("Safe to remove \(ByteFormat.string(remove))"))
                legend(.orange, Text("For your review \(ByteFormat.string(review))"))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 18))
    }

    private func legend(_ color: Color, _ text: Text) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
            text
        }
    }
}

/// "Your Mac is clean": nothing to remove or review.
struct EmptyScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle").font(.system(size: 56)).foregroundStyle(.green)
            VStack(spacing: 6) {
                Text("Your Mac is clean").font(.largeTitle.bold())
                Group {
                    if let at = model.report?.finishedAt {
                        (model.findsBranches && (model.branchSummary?.toTidy ?? 0) > 0
                            ? Text("Nothing that takes space is left by finished tasks or old toolchains. Scanned ")
                            : Text("Nothing left by finished tasks or old toolchains. Scanned ")) + Text(at, format: .relative(presentation: .named)) + Text(".")
                    }
                }
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            }
            .containerID("empty.title")
            if let disk = model.disk {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(disk.name).fontWeight(.semibold)
                        Spacer()
                        Text("\(ByteFormat.whole(disk.free)) free of \(ByteFormat.whole(disk.total))").monospacedDigit()
                    }
                    ProgressView(value: disk.usedFraction).tint(.secondary)
                    Grid(alignment: .leading) {
                        GridRow {
                            Text("Freed with mobclean")
                            Text("Kept, in use")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        GridRow {
                            Bytes(model.freedWithMobclean).foregroundStyle(Color.accentColor)
                            Text("\(model.summary?.keepCount ?? 0) items")
                        }
                        .font(.headline)
                    }
                }
                .padding(16)
                .frame(maxWidth: 520)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 18))
            }
            TidyUp().frame(maxWidth: 520)
            HStack {
                Button("Scan Again") { model.startScan() }.buttonStyle(.glass)
                NavigationLink(value: KeptWhyRoute()) { Text("See What’s Kept and Why") }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("empty.keptWhy")
            }
            Text("Your next finished task will show up here once its pull request merges.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Overview")
    }
}

/// Every KEEP item, grouped by why it is kept.
struct KeptWhyScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let kept = (model.report?.items ?? []).filter { $0.verdict == .keep && !$0.isBranch }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What’s kept and why").font(.title.bold())
                    Text("\(kept.count) items, \(ByteFormat.string(kept.reduce(0) { $0 + $1.bytes })). mobclean never removes these: each is in use, still needed, or yours. Grouped by the reason.")
                        .foregroundStyle(.secondary)
                }
                .containerID("kept.title")
                ForEach(KeptGroup.groups(of: kept), id: \.group) { g in
                    GroupBox {
                        VStack(spacing: 0) {
                            ForEach(g.items) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).fontWeight(.semibold)
                                        Text(ReasonText.short(item))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Bytes(item.bytes)
                                }
                                .padding(.vertical, 8)
                                if item.id != g.items.last?.id { Divider() }
                            }
                        }
                    } label: {
                        HStack {
                            Label { g.group.title } icon: { Image(systemName: g.group.symbol) }
                            Spacer()
                            Text("\(g.items.count) · \(ByteFormat.string(g.bytes))").foregroundStyle(.secondary).fontWeight(.regular)
                        }
                        .fontWeight(.semibold)
                    }
                    .containerID("kept.group.\(g.group.rawValue)")
                }
                Text("Think one of these should go? Remove it yourself in Finder, or change how mobclean decides in Settings › Projects.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(28)
        }
        .navigationTitle("What’s kept and why")
    }
}

extension KeptGroup {
    var title: Text {
        switch self {
        case .inUse: Text("In use right now")
        case .taskOpen: Text("Its task is still open")
        case .projectNeedsIt: Text("A project still needs it")
        case .yours: Text("Yours, not tied to a task")
        }
    }

    var symbol: String {
        switch self {
        case .inUse: "play.circle"
        case .taskOpen: "arrow.triangle.branch"
        case .projectNeedsIt: "shippingbox"
        case .yours: "person"
        }
    }
}

struct NothingLeftByAgents: View {
    var body: some View {
        ContentUnavailableView {
            Label("Nothing left by agents", systemImage: "sparkles")
        } description: {
            Text("mobclean looks for large leftovers of AI agents outside your projects, such as Antigravity’s browser recordings and old backups. None were found in the last scan.")
        }
        .navigationTitle(Text(SidebarSection.agent.titleResource))
    }
}

