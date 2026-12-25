import SwiftUI

/// « Demande à ton IA locale… »: a question about the projects, answered on this Mac above the bar.
/// Companions whose card is out of view wait on it; a click goes to them.
struct AskBar: View {
    @Environment(SessionStore.self) private var store
    let onOpenProject: (String) -> Void

    @State private var question = ""
    @State private var asked: String?
    @State private var answer: String?
    @State private var failure: String?
    @State private var isThinking = false
    @State private var namedProjects: [String] = []
    @State private var task: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 10) {
            if let asked {
                answerCard(question: asked)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            bar
                .background(alignment: .topTrailing) {
                    if asked == nil {
                        OffscreenCompanions()
                            .padding(.trailing, 16)
                    }
                }
        }
        .frame(width: 520)
        .background {
            Button("Demander à l'IA locale") { isFocused = true }
                .keyboardShortcut("k", modifiers: .command)
                .hidden()
        }
    }

    private var bar: some View {
        let ai = store.ai
        return HStack(spacing: 12) {
            Icon(Icon.spark, size: 14)
                .frame(width: 18)
                .accessibilityHidden(true)
            TextField(
                "Demander à l'IA locale",
                text: $question,
                prompt: Text(ai.isReady ? "Demande à ton IA locale… « où j'en étais sur \(store.projects.first?.name ?? "ce projet") ? »" : (ai.statusText ?? ""))
                    .foregroundStyle(Theme.secondaryText)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .focused($isFocused)
            .disabled(!ai.isReady)
            .onSubmit(send)
            .onExitCommand(perform: close)
            Text("⌘K")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
        }
        .padding(.leading, 16)
        .padding(.trailing, 18)
        .frame(height: 44)
        .contentShape(.capsule)
        .onTapGesture { isFocused = true }
        .glassBar(in: .capsule)
    }

    private func answerCard(question: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(question)
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
                    .padding(.top, 6)
                Spacer(minLength: 8)
                IconButton(title: "Fermer", symbol: "xmark", size: 28, iconSize: 12, help: "Fermer (Échap)", action: close)
                    .padding(.trailing, -6)
            }
            if isThinking {
                HStack(spacing: 8) {
                    TypingDots()
                    Text("L'IA locale réfléchit…")
                        .typography(13, 18)
                }
                .foregroundStyle(Theme.secondaryText)
            } else if let answer {
                ScrollView {
                    Text(answer)
                        .typography(14, 21)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .typography(13, 18)
            }
            if !isThinking, !namedProjects.isEmpty {
                HStack(spacing: 8) {
                    ForEach(namedProjects, id: \.self) { path in
                        Button("Ouvrir la fiche \(URL(fileURLWithPath: path).lastPathComponent)") {
                            close()
                            onOpenProject(path)
                        }
                        .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sheet, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
        .panelRing(Theme.cardRadius)
        .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
    }

    private func send() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, store.ai.isReady, !isThinking else {
            return
        }
        let context = AskContext(question: text, store: store)
        question = ""
        withAnimation(.snappy) {
            asked = text
            answer = nil
            failure = nil
            namedProjects = context.namedProjects
            isThinking = true
        }
        task = Task {
            do {
                let reply = try await store.ai.ask(text, context: context)
                withAnimation(.snappy) { answer = reply }
            } catch {
                withAnimation(.snappy) { failure = error.localizedDescription }
            }
            isThinking = false
        }
    }

    /// Closes the answer and forgets the conversation; a new question starts afresh.
    private func close() {
        task?.cancel()
        store.ai.endConversation()
        withAnimation(.snappy) {
            asked = nil
            answer = nil
            failure = nil
            isThinking = false
            namedProjects = []
        }
        question = ""
        isFocused = false
    }
}

/// The companions of sessions that wait for the user somewhere out of view, standing on the edge of the bar.
private struct OffscreenCompanions: View {
    @Environment(SessionStore.self) private var store
    private static let size: CGFloat = 36
    private static let shown = 4

    var body: some View {
        let sessions = store.layout.sessionsOutOfView
            .compactMap(store.session)
            .filter { store.state(of: $0) == .waiting }

        HStack(spacing: 8) {
            ForEach(sessions.prefix(Self.shown)) { session in
                Button {
                    withAnimation(.smooth(duration: 0.5)) {
                        store.layout.center(on: session.id)
                    }
                } label: {
                    CompanionView(state: .waiting, color: store.looks.color(of: session.repositoryPath).color, size: Self.size)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Aller à « \(session.title) », qui t'attend hors de la vue")
                .help("\(session.projectName), « \(session.title) » t'attend. Clic : y aller")
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // One point behind the bar, so nothing shows between its edge and their feet.
        .offset(y: 1 - CompanionView.height(Self.size, .waiting))
        .animation(Theme.motion, value: sessions.map(\.id))
    }
}
