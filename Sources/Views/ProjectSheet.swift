import SwiftUI

enum ProjectSheetTab: String, Hashable, CaseIterable {
    case journal
    case sessions
    case rules
    case workflow

    var title: String {
        switch self {
        case .journal: "Journal"
        case .sessions: "Sessions"
        case .rules: "Règles"
        case .workflow: "Workflow"
        }
    }
}

/// A project's page, beside the canvas: where it stands, the journal of what was done, its sessions, the rules
/// every session reads and its workflow.
struct ProjectSheet: View {
    @Environment(SessionStore.self) private var store
    let repositoryPath: String
    @Binding var tab: ProjectSheetTab
    let onClose: () -> Void

    /// The margins of everything on the page, and the height the tabs float over.
    static let margin: CGFloat = 40
    private static let tabsHeight: CGFloat = 72

    var body: some View {
        VStack(spacing: 0) {
            if tab == .rules {
                VStack(alignment: .leading, spacing: 28) {
                    ProjectHeader(repositoryPath: repositoryPath)
                    RulesTab(repositoryPath: repositoryPath)
                }
                .padding(.top, Self.tabsHeight)
                .padding(.horizontal, Self.margin)
                .padding(.bottom, 24)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        ProjectHeader(repositoryPath: repositoryPath)
                        switch tab {
                        case .journal: JournalTab(repositoryPath: repositoryPath)
                        case .sessions: SessionsTab(repositoryPath: repositoryPath)
                        case .workflow: WorkflowTab(repositoryPath: repositoryPath)
                        case .rules: EmptyView()
                        }
                    }
                    .padding(.top, Self.tabsHeight)
                    .padding(.horizontal, Self.margin)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.automatic)
                if tab == .journal {
                    JournalFooter(repositoryPath: repositoryPath)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) {
            SegmentedTabs(values: ProjectSheetTab.allCases, title: \.title, selection: $tab)
                .frame(maxWidth: 400)
                .padding(.horizontal, 60)
                .padding(.top, 12)
                .accessibilityLabel("Rubriques de la fiche")
        }
        .overlay(alignment: .topTrailing) {
            IconButton(title: "Fermer la fiche", symbol: "xmark", iconSize: 14, backdrop: .glass, help: "Fermer la fiche (Échap)", action: onClose)
                .keyboardShortcut(.cancelAction)
                .padding(12)
        }
        .foregroundStyle(Theme.text)
        .background(Theme.sheet)
        .clipShape(.rect(cornerRadius: Theme.panelRadius, style: .continuous))
        .panelRing(Theme.panelRadius)
        .shadow(color: .black.opacity(0.45), radius: 32, y: 24)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fiche \(URL(fileURLWithPath: repositoryPath).lastPathComponent)")
    }
}

/// The top of the page: the project's icon, where it is, where it stands and what can be started from here.
private struct ProjectHeader: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let repositoryPath: String

    @State private var showsLook = false

    var body: some View {
        let journal = ProjectJournal(store: store, repositoryPath: repositoryPath)

        HStack(alignment: .top, spacing: 28) {
            ProjectTile(path: repositoryPath, size: 168)
                .popover(isPresented: $showsLook, arrowEdge: .bottom) {
                    ProjectLookPicker(path: repositoryPath)
                }
            StandingSummary(repositoryPath: repositoryPath, journal: journal) { summary, credit in
                VStack(alignment: .leading, spacing: 0) {
                    Text(URL(fileURLWithPath: repositoryPath).lastPathComponent)
                        .typography(28, 34, .bold, design: .rounded)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Text(place)
                        .typography(13, 18)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    summary
                        .padding(.top, 10)
                    Spacer(minLength: 14)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            actions(isShort: false)
                            Spacer(minLength: 0)
                            credit
                        }
                        HStack(spacing: 8) {
                            actions(isShort: true)
                            Spacer(minLength: 0)
                            credit
                        }
                    }
                }
                .frame(minHeight: 168)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var place: String {
        let path = repositoryPath.replacingOccurrences(of: KoboPaths.home.path, with: "~")
        return GitInfo.branch(at: repositoryPath).map { "\(path), branche \($0)" } ?? path
    }

    @ViewBuilder
    private func actions(isShort: Bool) -> some View {
        let sleeping = store.sessions(ofRepository: repositoryPath).filter { !store.isArchived($0) && store.state(of: $0) == .sleeping }

        Button {
            openWindow.session(store.newSession(in: repositoryPath))
        } label: {
            Label(isShort ? "Session" : "Nouvelle session", systemImage: "plus")
                .fixedSize()
        }
        .accessibilityLabel("Nouvelle session")
        .buttonStyle(.kobo(.primary))
        .help(store.needsWorktree(in: repositoryPath)
              ? "Une session tourne déjà : la nouvelle travaillera dans sa propre copie de travail Git"
              : "Lancer une session Claude dans ce projet")
        Button {
            withAnimation(.snappy) {
                _ = store.ideas.add(in: repositoryPath)
            }
        } label: {
            Label { Text(isShort ? "Idée" : "Nouvelle idée") } icon: { Icon(Icon.note, size: 14) }
                .fixedSize()
        }
        .accessibilityLabel("Nouvelle idée")
        .buttonStyle(.kobo(.secondary))
        .help("Écrire une idée sous le projet, sur la toile")
        Menu {
            ProjectActions(path: repositoryPath, sleeping: sleeping, onChooseLook: { showsLook = true }, includesCreation: false)
        } label: {
            IconLabel(symbol: "ellipsis", backdrop: .filled)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Autres actions")
        .help("Autres actions")
    }
}

/// Where the project stands: the local AI's summary of the last sessions, or the last session's own words while the AI
/// is missing. Hands over the text and who wrote it, which sit in two places of the header.
private struct StandingSummary<Content: View>: View {
    @Environment(SessionStore.self) private var store
    let repositoryPath: String
    let journal: ProjectJournal
    @ViewBuilder let content: (AnyView, AnyView) -> Content

    @State private var summary: String?
    @State private var isThinking = false
    @State private var failure: String?

    /// Changes whenever a session of the project says something new, so the summary is redone only then.
    private var key: String {
        journal.entries.prefix(6).map { "\($0.session.id)@\(Int($0.session.lastActivity.timeIntervalSince1970))" }.joined(separator: ",")
    }

    var body: some View {
        content(AnyView(text), AnyView(credit))
            .task(id: "\(key)|\(store.ai.isReady)") {
                await summarize(force: false)
            }
    }

    private var fallback: String? {
        journal.latestReply?.session.lastReply
    }

    private var words: AttributedString? {
        if store.ai.isReady {
            if let summary {
                return AttributedString(summary)
            }
            if isThinking {
                return AttributedString("L'IA locale relit les dernières sessions…")
            }
        }
        return fallback.map(inlineMarkdown)
    }

    @ViewBuilder
    private var text: some View {
        if let words {
            Text(words)
                .typography(15, 22)
                .lineLimit(5)
                .textSelection(.enabled)
                .opacity(isThinking ? 0.5 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("Aucune session dans ce projet pour l'instant.")
                .typography(15, 22)
                .foregroundStyle(Theme.secondaryText)
        }
    }

    @ViewBuilder
    private var credit: some View {
        if words != nil {
            let isFromAI = store.ai.isReady && (summary != nil || isThinking)
            ViewThatFits(in: .horizontal) {
                Text(isFromAI ? "Résumé par l'IA locale" : "D'après la dernière session")
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
                Color.clear
                    .frame(width: 0, height: 0)
            }
            .help(failure ?? store.ai.statusText ?? "Écrit sur ce Mac, à partir des dernières sessions")
            if store.ai.isReady {
                if isThinking {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 28, height: 28)
                } else {
                    IconButton(title: "Refaire le résumé", symbol: "arrow.clockwise", size: 28, iconSize: 13, color: Theme.secondaryText) {
                        Task { await summarize(force: true) }
                    }
                }
            }
        }
    }

    private func summarize(force: Bool) async {
        let ai = store.ai
        let key = key
        if !force, let cached = ai.cachedSummary(of: repositoryPath, key: key) {
            summary = cached
            return
        }
        guard ai.isReady, let text = journal.prompt else {
            return
        }
        isThinking = true
        failure = nil
        do {
            summary = try await ai.summarize(
                journal: text,
                projectName: URL(fileURLWithPath: repositoryPath).lastPathComponent,
                repositoryPath: repositoryPath,
                key: key
            )
        } catch {
            failure = error.localizedDescription
        }
        isThinking = false
    }
}

// MARK: Journal

/// The heading of a part of the page.
struct SheetHeading: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .typography(15, 20, .bold)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row of the page: a companion or an icon in a 40-point column, then what it is about.
struct SheetRow<Icon: View, Content: View, Trailing: View>: View {
    var alignment: VerticalAlignment = .top
    @ViewBuilder let icon: Icon
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    static var inset: CGFloat { 56 }

    var body: some View {
        HStack(alignment: alignment, spacing: 16) {
            icon
                .frame(width: 40, height: 34, alignment: .bottom)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, 14)
        .contentShape(.rect)
    }
}

private struct JournalTab: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let repositoryPath: String

    var body: some View {
        let journal = ProjectJournal(store: store, repositoryPath: repositoryPath)
        let color = store.looks.color(of: repositoryPath).color

        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(journal.days) { day in
                SheetHeading(day.title)
                    .padding(.top, day.id == journal.days.first?.id ? 0 : 14)
                    .padding(.bottom, 6)
                ForEach(day.entries) { entry in
                    Button {
                        openWindow.session(entry.session.id)
                    } label: {
                        JournalEntryRow(entry: entry, color: color)
                    }
                    .buttonStyle(.plain)
                    .sessionMenu(entry.session)
                    .overlay(alignment: .top) {
                        if entry.id != day.entries.first?.id {
                            Hairline().padding(.leading, 56)
                        }
                    }
                }
            }
        }
    }
}

private struct JournalEntryRow: View {
    let entry: ProjectJournal.Entry
    let color: Color

    var body: some View {
        let session = entry.session
        SheetRow {
            CompanionView(state: entry.state, color: color, size: 40)
        } content: {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title)
                    .typography(14, 20, .semibold)
                    .lineLimit(1)
                if let words {
                    Text(words)
                        .typography(13, 19)
                        .foregroundStyle(Theme.bodyText)
                        .lineLimit(2)
                }
                if let files {
                    Text(files)
                        .typography(12, 16)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.trailing, 48)
        } trailing: {
            Text(session.lastActivity.formatted(.dateTime.hour().minute().locale(Locale(identifier: "fr_FR"))))
                .typography(13, 20)
                .monospacedDigit()
                .foregroundStyle(Theme.secondaryText)
        }
        .help(entry.session.worktreeName.map { "Copie de travail \($0)" } ?? "")
        .accessibilityElement(children: .combine)
        .accessibilityValue(state)
    }

    private var words: AttributedString? {
        if entry.state == .working {
            return AttributedString(entry.session.focus)
        }
        // The first paragraph says what was done; the rest is one click away.
        let opening = entry.session.lastReply?.split(separator: "\n\n", maxSplits: 1).first.map(String.init)
        return opening.map { inlineMarkdown($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private var files: String? {
        guard entry.state != .working else {
            return entry.session.worktreeName.map { "Copie de travail \($0)" }
        }
        let names = entry.session.changedFiles.suffix(6).map { URL(fileURLWithPath: $0).lastPathComponent }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private var state: String {
        switch entry.state {
        case .waiting: "t'attend"
        case .working: "travaille"
        case .sleeping: "fait sa sieste"
        }
    }
}

private struct JournalFooter: View {
    @Environment(SessionStore.self) private var store
    let repositoryPath: String

    var body: some View {
        HStack(spacing: 12) {
            Text("Transmettre ce journal aux nouvelles sessions")
                .typography(13, 18)
                .accessibilityHidden(true)
            Text("Tenu par l'app, hors du dépôt")
                .typography(12, 18)
                .foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 0)
            Toggle("Transmettre ce journal aux nouvelles sessions", isOn: Binding(
                get: { store.sharesJournal(of: repositoryPath) },
                set: { store.setSharesJournal($0, of: repositoryPath) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.regular)
            .tint(store.looks.color(of: repositoryPath).color)
        }
        .lineLimit(1)
        .padding(.horizontal, ProjectSheet.margin)
        .frame(height: 60)
        .overlay(alignment: .top) { Hairline() }
        .help("Les sessions lancées depuis Kōbō reçoivent les derniers messages de Claude de ce projet en plus de CLAUDE.md")
    }
}

func inlineMarkdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
}
