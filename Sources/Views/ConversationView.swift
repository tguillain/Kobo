import SwiftUI

/// The conversation of a session: what the user said in bubbles, Claude's words, and one quiet line for its tools.
struct ConversationView: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary
    let items: [ChatItem]
    let pendingMessage: PendingMessage?
    let onShowFile: (String) -> Void

    var body: some View {
        let live = store.live[session.id]
        let isBusy = live?.isBusy == true
        let firstUser = items.first { if case .user = $0.kind { true } else { false } }?.id

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(items) { item in
                    if case .nextStep = item.kind {
                    } else {
                        ChatItemView(item: item, onShowFile: onShowFile)
                            // Each turn after the first starts a little lower.
                            .padding(.top, isUser(item) && item.id != firstUser ? 20 : 0)
                    }
                }
                if let pendingMessage {
                    ChatItemView(item: ChatItem(id: -1, kind: .user(text: pendingMessage.text, images: pendingMessage.images)), onShowFile: onShowFile)
                        .opacity(0.7)
                        .padding(.top, items.isEmpty ? 0 : 20)
                }
                if !isBusy, pendingMessage == nil, let changes = TurnChanges.last(in: items) {
                    TurnReviewLine(changes: changes, projectPath: session.projectPath, sessionID: session.id, onShowFile: onShowFile)
                }
                if items.isEmpty, pendingMessage == nil, !isBusy {
                    Text("Écris ta première demande pour \(session.projectName).")
                        .typography(14, 22)
                        .foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                }
                if isBusy, live?.permissions.isEmpty == true {
                    HStack(spacing: 8) {
                        TypingDots()
                        Text(session.state(at: store.now) == .working ? session.focus : "Travaille…")
                            .typography(13, 18)
                            .lineLimit(1)
                    }
                    .foregroundStyle(Theme.secondaryText)
                }
                if let error = live?.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .typography(13, 18)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 60)
            .padding(.top, 24)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        // It would go on under the title bar and show behind the header.
        .clipped()
        .overlay(alignment: .top) {
            // Text goes out softly under the title bar rather than being cut.
            LinearGradient(colors: [Theme.window, Theme.window.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 16)
                .allowsHitTesting(false)
        }
    }

    private func isUser(_ item: ChatItem) -> Bool {
        if case .user = item.kind { true } else { false }
    }
}

private struct ChatItemView: View {
    let item: ChatItem
    let onShowFile: (String) -> Void

    var body: some View {
        switch item.kind {
        case .nextStep:
            EmptyView()
        case .user(let text, let images):
            VStack(alignment: .trailing, spacing: 6) {
                if !images.isEmpty {
                    SentImages(images: images)
                }
                Text(text)
                    .typography(14, 21)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.raised, in: .rect(cornerRadius: 20, style: .continuous))
            }
            .frame(maxWidth: 580, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 60)

        case .assistant(let text):
            Text(Self.paragraphs(text))
                .typography(14, 22)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .tools(let tools):
            ToolLine(tools: tools, onShowFile: onShowFile)
        }
    }

    /// Claude's words in one selectable text, with 14 points instead of a whole line between paragraphs.
    private static func paragraphs(_ text: String) -> AttributedString {
        var result = inlineMarkdown(text.trimmingCharacters(in: .newlines))
        var search = result.startIndex
        while let gap = result[search...].range(of: "\n\n") {
            let blank = result.index(gap.lowerBound, offsetByCharacters: 1)
            result[blank..<gap.upperBound].lineHeight = .exact(points: 14)
            search = gap.upperBound
        }
        return result
    }
}

/// « A écrit 2 fichiers et lancé les tests »: what Claude did between two messages, each tool in detail once unfolded.
private struct ToolLine: View {
    let tools: [ToolUse]
    let onShowFile: (String) -> Void
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { isOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text(ToolPhrase.summary(of: tools))
                        .typography(13, 18)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .foregroundStyle(Theme.secondaryText)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Déplié" : "Replié")
            .help(isOpen ? "Replier" : "Voir chaque outil")
            if isOpen {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(tools.enumerated()), id: \.offset) { _, tool in
                        detail(tool)
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Theme.separator.frame(width: 1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func detail(_ tool: ToolUse) -> some View {
        if let path = tool.filePath {
            Button { onShowFile(path) } label: { words(of: tool) }
                .buttonStyle(.plain)
                .help("Voir \(path)")
        } else {
            words(of: tool)
                .textSelection(.enabled)
        }
    }

    private func words(of tool: ToolUse) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(tool.name)
                .foregroundStyle(Theme.secondaryText)
                .frame(minWidth: 44, alignment: .leading)
            if let detail = tool.command ?? tool.detail {
                Text(detail)
                    .fontDesign(tool.command == nil ? .default : .monospaced)
                    .foregroundStyle(Theme.bodyText)
                    .lineLimit(tool.command == nil ? 1 : 6)
            }
            if tool.filePath.map({ PreviewKind(path: $0).isVisual }) == true {
                Image(systemName: "eye")
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityLabel("Voir l'aperçu")
            }
        }
        .typography(12, 18)
        .contentShape(.rect)
    }
}

/// The pictures sent with a message, as thumbnails above its bubble; a click opens one in Preview.
private struct SentImages: View {
    let images: [Data]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.offset) { index, data in
                if let image = NSImage(data: data) {
                    Button {
                        open(data, index: index)
                    } label: {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: images.count == 1 ? 220 : 120, height: images.count == 1 ? 150 : 90)
                            .clipShape(.rect(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Ouvrir l'image")
                }
            }
        }
    }

    private func open(_ data: Data, index: Int) {
        let type = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "png" : "jpg"
        let url = FileManager.default.temporaryDirectory.appending(path: "kobo-image-\(data.hashValue)-\(index).\(type)")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url)
        }
        NSWorkspace.shared.open(url)
    }
}
