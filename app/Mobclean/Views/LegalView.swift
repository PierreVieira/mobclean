import MobcleanKit
import SwiftUI

/// The privacy policy and the terms of use, in a window of their own. A link to the
/// other text opens it here; any other link opens outside the app.
struct LegalView: View {
    @Environment(LegalModel.self) private var model
    @Environment(\.locale) private var locale
    @State private var attempt = 0

    private struct Request: Equatable {
        var text: LegalText
        var locale: Locale
        var attempt: Int
    }

    var body: some View {
        @Bindable var model = model
        Group {
            if let document = model.document {
                LegalDocumentView(document: document, isCopy: model.isCopy, focus: model.focus)
                    .id(document.text)
            } else if let error = model.error {
                ContentUnavailableView {
                    Label("This text couldn’t be opened", systemImage: "doc.questionmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { attempt += 1 }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // For the Window menu and VoiceOver; on screen, the picker and the text say it.
        .navigationTitle(model.text.title)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Text", selection: $model.text) {
                    ForEach(LegalText.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("legal.text")
            }
        }
        // The only place the texts are loaded: this window opening, showing the other
        // one, or changing language.
        .task(id: Request(text: model.text, locale: locale, attempt: attempt)) { await model.load() }
        .environment(\.openURL, OpenURLAction { model.follow($0) ? .handled : .systemAction })
    }
}

extension LegalText {
    /// In the app's language.
    var title: String {
        switch self {
        case .privacy: appString("Privacy Policy")
        case .terms: appString("Terms of Use")
        }
    }
}

private struct LegalDocumentView: View {
    let document: LegalDocument
    let isCopy: Bool
    let focus: LegalModel.Focus?

    private static let top = "top"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(document.title).font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("legal.title")
                        Text("Updated on \(document.updatedDate())").foregroundStyle(.secondary)
                        if isCopy {
                            Label("mobclean.app didn’t answer. This is the copy on your Mac.", systemImage: "wifi.slash")
                                .font(.callout).foregroundStyle(.secondary)
                                .accessibilityIdentifier("legal.isCopy")
                        }
                    }
                    .id(Self.top)
                    ForEach(Array(document.blocks.enumerated()), id: \.offset) { i, block in
                        LegalBlockView(block: block).id(block.anchor ?? "block-\(i)")
                    }
                }
                .textSelection(.enabled)
                .padding(.horizontal, 28).padding(.vertical, 24)
                .frame(maxWidth: 700, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: focus, initial: true) { scroll(proxy) }
            // The site's text took the copy's place: the section may have moved.
            .onChange(of: document.blocks) { scroll(proxy) }
        }
    }

    /// Goes to the section a link asked for, if it is in this text.
    private func scroll(_ proxy: ScrollViewProxy) {
        guard let focus, focus.text == document.text else { return }
        withAnimation { proxy.scrollTo(focus.anchor ?? Self.top, anchor: .top) }
    }
}

private struct LegalBlockView: View {
    let block: LegalDocument.Block

    var body: some View {
        switch block.type {
        case .section:
            Text(attributed(block.title)).font(.title2.bold()).padding(.top, 12)
                .accessibilityAddTraits(.isHeader)
        case .paragraph, .list:
            content
        case .callout:
            VStack(alignment: .leading, spacing: 10) {
                Text(attributed(block.title)).font(.headline)
                content
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.1), in: .rect(cornerRadius: 12))
        }
    }

    @ViewBuilder private var content: some View {
        if let content = block.content { Text(attributed(content)).lineSpacing(3) }
        if let items = block.items {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "•").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(attributed(item)).lineSpacing(3)
                    }
                }
            }
        }
    }

    private func attributed(_ spans: [LegalDocument.Span]?) -> AttributedString {
        (spans ?? []).reduce(into: AttributedString()) { text, span in
            var run = AttributedString(span.text)
            var intent: InlinePresentationIntent = []
            if span.bold == true { intent.insert(.stronglyEmphasized) }
            if span.code == true { intent.insert(.code) }
            if !intent.isEmpty { run.inlinePresentationIntent = intent }
            if let link = span.link { run.link = LegalLink.url(link) }
            text += run
        }
    }
}

/// Opens a legal text's window.
struct OpenLegalText {
    let model: LegalModel
    let openWindow: OpenWindowAction

    @MainActor
    func callAsFunction(_ text: LegalText) {
        model.open(text)
        openWindow(id: WindowID.legal)
    }
}

/// The texts in the Help menu. Like "Check for Updates…", their titles follow the language
/// the app launched in.
struct LegalCommands: Commands {
    let model: LegalModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .help) {
            let open = OpenLegalText(model: model, openWindow: openWindow)
            Button(String(localized: "Privacy Policy")) { open(.privacy) }
            Button(String(localized: "Terms of Use")) { open(.terms) }
        }
    }
}
