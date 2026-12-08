import SwiftUI

@Observable
@MainActor
final class TranscriptModel {
    private(set) var items: [ChatItem] = []
    private(set) var isLoaded = false

    @ObservationIgnored private let reader: TranscriptReader
    private static let refreshInterval: Duration = .seconds(1)

    init(fileURL: URL) {
        reader = TranscriptReader(url: fileURL)
    }

    func follow() async {
        while !Task.isCancelled {
            if let updated = await reader.update() {
                items = updated
            }
            isLoaded = true
            try? await Task.sleep(for: Self.refreshInterval)
        }
    }
}

struct SessionWindow: View {
    @Environment(SessionStore.self) private var store
    let sessionID: String

    var body: some View {
        if let session = store.session(id: sessionID) {
            SessionContent(session: session)
                .navigationTitle(session.title)
        } else if store.hasScanned {
            ContentUnavailableView("Session introuvable", systemImage: "questionmark.bubble", description: Text("Son fichier a peut-être été supprimé."))
        } else {
            ProgressView()
        }
    }
}

private struct SessionContent: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary

    @State private var transcript: TranscriptModel?

    var body: some View {
        let style = ProjectStyle(projectName: session.projectName)
        let state = store.state(of: session)

        VStack(spacing: 0) {
            header(style: style, state: state)
            Divider()
            conversation(style: style)
            composer(style: style)
        }
        .background(Color(hex: 0x1B1B1E))
        .task(id: session.id) {
            let model = TranscriptModel(fileURL: session.fileURL)
            transcript = model
            await model.follow()
        }
    }

    private func header(style: ProjectStyle, state: SessionState) -> some View {
        HStack(spacing: 14) {
            CompanionView(state: state, color: style.color, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .font(Theme.rounded(16))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    ProjectTile(name: session.projectName, size: 16)
                    Text([session.projectName, session.gitBranch.flatMap { $0 == "HEAD" ? nil : $0 }].compactMap { $0 }.joined(separator: " · "))
                }
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            Text(stateLabel(state))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.raised, in: .capsule)
                .foregroundStyle(state == .sleeping ? Theme.secondaryText : style.color.mix(with: .white, by: 0.4))
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func conversation(style: ProjectStyle) -> some View {
        if let transcript, transcript.isLoaded {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(transcript.items) { item in
                        ChatItemView(item: item, accent: style.color)
                    }
                }
                .frame(maxWidth: 720)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func composer(style: ProjectStyle) -> some View {
        HStack(spacing: 10) {
            Text("Répondre depuis Kōbō arrive dans la V1. Pour l'instant, la session se suit ici en direct.")
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .bold))
                .frame(width: 32, height: 32)
                .background(style.color.opacity(0.35), in: .circle)
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityHidden(true)
        }
        .font(.callout)
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(Theme.raised, in: .rect(cornerRadius: 22, style: .continuous))
        .frame(maxWidth: 720)
        .padding(.horizontal, 32)
        .padding(.vertical, 16)
    }

    private func stateLabel(_ state: SessionState) -> String {
        switch state {
        case .waiting: "T'attend"
        case .working: "Travaille…"
        case .sleeping: "Fait sa sieste"
        }
    }
}

private struct ChatItemView: View {
    let item: ChatItem
    let accent: Color

    var body: some View {
        switch item.kind {
        case .user(let text, let imageCount):
            VStack(alignment: .trailing, spacing: 6) {
                if imageCount > 0 {
                    Label(imageCount == 1 ? "1 image" : "\(imageCount) images", systemImage: "photo")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
                Text(text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                    .background(accent.mix(with: Theme.card, by: 0.6), in: UnevenRoundedRectangle(
                        topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous
                    ))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 80)

        case .assistant(let text):
            Text(markdown(text))
                .textSelection(.enabled)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .tools(let tools):
            FlowLayout(spacing: 6) {
                ForEach(Array(tools.enumerated()), id: \.offset) { _, tool in
                    HStack(spacing: 5) {
                        Text(tool.name).fontWeight(.semibold)
                        if let detail = tool.detail {
                            Text(detail).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.raised, in: .capsule)
                }
            }
        }
    }

    private func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
