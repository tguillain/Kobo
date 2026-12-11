import AppKit
import SwiftUI

enum ProjectSheetTab: String, Hashable, CaseIterable {
    case rules
    case journal
    case sessions
    case workflow

    var title: String {
        switch self {
        case .rules: "Règles"
        case .journal: "Journal"
        case .sessions: "Sessions"
        case .workflow: "Workflow"
        }
    }
}

/// A project's page, opened from its icon on the canvas: the rules every session reads, the journal of what was done, and its sessions.
struct ProjectSheet: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let repositoryPath: String
    let onClose: () -> Void

    @State private var tab: ProjectSheetTab

    init(repositoryPath: String, initialTab: ProjectSheetTab = .journal, onClose: @escaping () -> Void) {
        self.repositoryPath = repositoryPath
        self.onClose = onClose
        _tab = State(initialValue: initialTab)
    }

    private var name: String {
        URL(fileURLWithPath: repositoryPath).lastPathComponent
    }

    var body: some View {
        let style = ProjectStyle(projectName: name)
        let sessions = store.sessions(ofRepository: repositoryPath).filter { !store.isArchived($0) }

        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                        .font(Theme.rounded(30, weight: .heavy))
                    Text(subtitle(sessionCount: sessions.count))
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                tabs(accent: style.color)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 30, height: 30)
                        .background(Theme.raised, in: .circle)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Fermer la fiche")
            }

            switch tab {
            case .rules:
                RulesTab(repositoryPath: repositoryPath, projectName: name, accent: style.color)
            case .journal:
                JournalTab(repositoryPath: repositoryPath, accent: style.color)
            case .sessions:
                SessionsTab(repositoryPath: repositoryPath, projectName: name, sessions: sessions, accent: style.color)
            case .workflow:
                WorkflowTab(repositoryPath: repositoryPath, accent: style.color)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(hex: 0x1C1C1F), in: .rect(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06))
        }
        .shadow(color: .black.opacity(0.45), radius: 40, y: 12)
    }

    private func subtitle(sessionCount: Int) -> String {
        var parts = [repositoryPath.replacingOccurrences(of: KoboPaths.home.path, with: "~")]
        parts.append(sessionCount == 1 ? "1 session" : "\(sessionCount) sessions")
        if let branch = GitInfo.branch(at: repositoryPath) {
            parts.append("branche \(branch)")
        }
        return parts.joined(separator: " · ")
    }

    private func tabs(accent: Color) -> some View {
        HStack(spacing: 2) {
            ForEach(ProjectSheetTab.allCases, id: \.self) { item in
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        tab = item
                    }
                } label: {
                    Text(item.title)
                        .font(.system(size: 14, weight: tab == item ? .semibold : .regular))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background {
                            if tab == item {
                                Capsule().fill(accent)
                            }
                        }
                        .foregroundStyle(tab == item ? .white : .primary.opacity(0.85))
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Theme.raised, in: .capsule)
    }
}

// MARK: Journal

/// « Où on en est »: the local AI's summary of the last sessions, or the last session's own words while the AI is missing.
private struct WhereWeAreCard: View {
    @Environment(SessionStore.self) private var store
    let repositoryPath: String
    let journal: ProjectJournal
    let accent: Color

    @State private var summary: String?
    @State private var isThinking = false
    @State private var failure: String?

    /// Changes whenever a session of the project says something new, so the summary is redone only then.
    private var key: String {
        journal.entries.prefix(6).map { "\($0.session.id)@\(Int($0.session.lastActivity.timeIntervalSince1970))" }.joined(separator: ",")
    }

    var body: some View {
        let ai = store.ai
        let fallback = journal.latestReply?.session.lastReply

        if journal.prompt != nil || fallback != nil {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(ai.isReady ? "Où on en est · résumé de l'IA locale" : "Où on en est · d'après la dernière session", systemImage: "sparkle")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(accent.mix(with: .white, by: 0.45))
                    Spacer()
                    if ai.isReady, !isThinking {
                        Button {
                            Task { await summarize(force: true) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("Refaire le résumé")
                    }
                }
                if ai.isReady, isThinking, summary == nil {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("L'IA locale relit les dernières sessions…")
                            .foregroundStyle(Theme.secondaryText)
                    }
                } else if ai.isReady, let summary {
                    Text(summary)
                        .font(.system(size: 15))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .opacity(isThinking ? 0.5 : 1)
                } else if let fallback {
                    Text(inlineMarkdown(fallback))
                        .font(.system(size: 15))
                        .lineSpacing(3)
                        .lineLimit(8)
                        .textSelection(.enabled)
                }
                if let note = failure ?? ai.statusText {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.mix(with: Theme.card, by: 0.8), in: .rect(cornerRadius: 20, style: .continuous))
            .task(id: "\(key)|\(ai.isReady)") {
                await summarize(force: false)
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

private struct JournalTab: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let repositoryPath: String
    let accent: Color

    var body: some View {
        let journal = ProjectJournal(store: store, repositoryPath: repositoryPath)
        let shares = Binding(
            get: { store.sharesJournal(of: repositoryPath) },
            set: { store.setSharesJournal($0, of: repositoryPath) }
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                WhereWeAreCard(repositoryPath: repositoryPath, journal: journal, accent: accent)

                HStack {
                    Toggle("Transmettre ce journal aux nouvelles sessions", isOn: shares)
                        .toggleStyle(.switch)
                        .tint(accent)
                    Spacer()
                    Text("Tenu par l'app, hors du dépôt")
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                }
                .help("Les sessions lancées depuis Kōbō reçoivent les derniers messages de Claude de ce projet en plus de CLAUDE.md")

                if journal.entries.isEmpty {
                    Text("Aucune session dans ce projet pour l'instant.")
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.top, 20)
                }

                ForEach(journal.days) { day in
                    Text(day.title.uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.top, 8)
                    ForEach(day.entries) { entry in
                        Button {
                            openWindow.session(entry.session.id)
                        } label: {
                            JournalEntryCard(entry: entry, accent: accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.bottom, 20)
        }
        .scrollIndicators(.never)
    }
}

private struct JournalEntryCard: View {
    let entry: ProjectJournal.Entry
    let accent: Color

    var body: some View {
        let session = entry.session
        HStack(alignment: .top, spacing: 14) {
            CompanionView(state: entry.state, color: accent, size: 40)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(session.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                if let reply = session.lastReply {
                    Text(inlineMarkdown(reply))
                        .font(.system(size: 14))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineSpacing(2)
                        .lineLimit(4)
                }
                if !session.changedFiles.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(session.changedFiles.suffix(6), id: \.self) { path in
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Theme.raised, in: .capsule)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card.mix(with: .white, by: 0.03), in: .rect(cornerRadius: 20, style: .continuous))
        .contentShape(.rect(cornerRadius: 20))
    }

    private var detail: String {
        let time = entry.session.lastActivity.formatted(.dateTime.hour().minute().locale(Locale(identifier: "fr_FR")))
        let state = switch entry.state {
        case .waiting: "t'attend"
        case .working: "travaille"
        case .sleeping: "terminée"
        }
        let place = entry.session.worktreeName.map { " · copie de travail \($0)" } ?? ""
        return "\(time) · \(state)\(place)"
    }
}

// MARK: Rules

private struct RulesTab: View {
    let repositoryPath: String
    let projectName: String
    let accent: Color

    @State private var text = ""
    @State private var saved = ""
    @State private var exists = false
    @State private var error: String?

    private var rules: ProjectRules {
        ProjectRules(repositoryPath: repositoryPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("CLAUDE.md", systemImage: "doc.text")
                    .font(.headline)
                Text("Lu automatiquement par chaque session.")
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                if exists {
                    Button("Ouvrir dans l'éditeur") {
                        NSWorkspace.shared.open(rules.url)
                    }
                    .buttonStyle(.borderless)
                }
            }

            if !exists && text.isEmpty {
                VStack(spacing: 14) {
                    Text("Ce projet n'a pas encore de règles.")
                        .font(.title3.weight(.semibold))
                    Text("CLAUDE.md dit à chaque session comment travailler ici : le style, les commandes de build et de test, ce qu'il ne faut pas toucher.")
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                    Button("Écrire les règles") {
                        text = ProjectRules.starter(projectName: projectName)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .buttonBorderShape(.capsule)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextEditor(text: $text)
                    .font(.system(size: 13.5, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(14)
                    .background(Theme.card.mix(with: .black, by: 0.2), in: .rect(cornerRadius: 16, style: .continuous))

                HStack {
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    if text != saved {
                        Button("Annuler") {
                            text = saved
                        }
                        Button(exists ? "Enregistrer" : "Créer CLAUDE.md") {
                            save()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                        .keyboardShortcut("s", modifiers: .command)
                    }
                }
                .buttonBorderShape(.capsule)
            }
        }
        .task(id: repositoryPath) {
            load()
        }
    }

    private func load() {
        exists = rules.exists
        saved = rules.read()
        text = saved
        error = nil
    }

    private func save() {
        do {
            try rules.write(text)
            saved = text
            exists = true
            error = nil
        } catch {
            self.error = "Impossible d'enregistrer : \(error.localizedDescription)"
        }
    }
}

// MARK: Sessions

// MARK: Workflow

/// The project's workflow at a glance, and the door to its editor.
private struct WorkflowTab: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let repositoryPath: String
    let accent: Color
    @State private var workflow: Workflow?

    private var history: [WorkflowRunRecord] {
        _ = store.workflowHistoryVersion
        return store.workflowHistory.records(in: repositoryPath).filter { record in
            record.id != store.latestRun(in: repositoryPath)?.id
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let workflow {
                Text(workflow.name)
                    .font(Theme.rounded(20, weight: .heavy))
                FlowLayout(spacing: 8) {
                    ForEach(Array(workflow.orderedBlocks.enumerated()), id: \.element.id) { index, block in
                        HStack(spacing: 7) {
                            if index > 0 {
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Theme.secondaryText)
                            }
                            WorkflowKindTile(kind: block.kind, size: 18)
                            Text(block.title)
                                .foregroundStyle(block.isDisabled ? Theme.secondaryText : .primary)
                                .strikethrough(block.isDisabled)
                        }
                        .font(.system(size: 13))
                    }
                }
                if let trigger = workflow.trigger, trigger.startMode != .manual {
                    Label("Part tout seul : \(trigger.startSummary.lowercased()), quand Kōbō est ouvert.", systemImage: "clock.arrow.circlepath")
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                }
                if let run = store.latestRun(in: repositoryPath) {
                    WorkflowRunBar(run: run)
                } else {
                    Text("Lance-le depuis l'éditeur, ou lance une idée de ce projet : elle passera par ce workflow.")
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                }
                let history = history
                if !history.isEmpty {
                    Text("DERNIÈRES EXÉCUTIONS")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.top, 4)
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(history) { WorkflowHistoryRow(record: $0) }
                        }
                    }
                    .frame(maxHeight: 320)
                }
            } else {
                Text("Pas encore de workflow")
                    .font(Theme.rounded(20, weight: .heavy))
                Text("Un workflow décrit comment une idée devient du code livré : les étapes de Claude, ce que vérifie Kōbō, et quand il attend ton feu vert. L'éditeur propose des modèles pour démarrer.")
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                openWindow(value: WorkflowReference(repositoryPath: repositoryPath))
            } label: {
                Text(workflow == nil ? "Créer un workflow" : "Ouvrir l'éditeur")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(accent, in: .capsule)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { workflow = WorkflowDocument.read(in: repositoryPath) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            workflow = WorkflowDocument.read(in: repositoryPath)
        }
    }
}

private struct SessionsTab: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let repositoryPath: String
    let projectName: String
    let sessions: [SessionSummary]
    let accent: Color

    @State private var worktrees: [WorktreeStatus] = []
    @State private var showsArchived = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(spacing: 8) {
                    if !worktrees.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("COPIES DE TRAVAIL")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.secondaryText)
                            ForEach(worktrees) { worktree in
                                let owner = sessions.first { $0.worktreeName == worktree.name }
                                WorktreePanel(
                                    repositoryPath: repositoryPath,
                                    name: worktree.name,
                                    title: owner?.title ?? "Copie de travail \(worktree.name)",
                                    sessionID: owner?.id,
                                    accent: accent,
                                    onRemoved: { Task { await loadWorktrees() } }
                                )
                                .background(Theme.card.mix(with: .white, by: 0.03), in: .rect(cornerRadius: 16, style: .continuous))
                            }
                            Text("SESSIONS")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.secondaryText)
                                .padding(.top, 10)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(sessions) { session in
                        Button {
                            openWindow.session(session.id)
                        } label: {
                            row(session)
                        }
                        .buttonStyle(.plain)
                        .sessionMenu(session)
                    }
                    archivedSection
                }
            }
            .scrollIndicators(.never)

            VStack(alignment: .leading, spacing: 6) {
                Button {
                    openWindow.session(store.newSession(in: repositoryPath))
                } label: {
                    Label("Nouvelle session dans \(projectName)", systemImage: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .buttonBorderShape(.capsule)
                Text(store.needsWorktree(in: repositoryPath)
                     ? "Une session tourne déjà : la nouvelle travaillera dans sa propre copie de travail Git."
                     : "Si une autre session tourne déjà, la nouvelle travaillera dans sa propre copie de travail Git.")
                    .font(.callout)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .task { await loadWorktrees() }
    }

    /// Sessions put away, folded by default, each one back on the canvas with a click.
    @ViewBuilder
    private var archivedSection: some View {
        let archived = store.archivedSessions(in: repositoryPath)
        if !archived.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.snappy) { showsArchived.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(archived.count == 1 ? "1 SESSION ARCHIVÉE" : "\(archived.count) SESSIONS ARCHIVÉES")
                        Image(systemName: showsArchived ? "chevron.up" : "chevron.down")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if showsArchived {
                    ForEach(archived) { session in
                        HStack(spacing: 10) {
                            Button {
                                openWindow.session(session.id)
                            } label: {
                                row(session)
                            }
                            .buttonStyle(.plain)
                            .sessionMenu(session)
                            Button("Remettre") {
                                withAnimation(.snappy) { store.unarchive(session) }
                            }
                            .help("Remettre « \(session.title) » sur la toile")
                        }
                        .opacity(0.75)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
        }
    }

    private func loadWorktrees() async {
        worktrees = await Worktrees.list(in: repositoryPath)
    }

    private func row(_ session: SessionSummary) -> some View {
        let state = store.state(of: session)
        let when = session.lastActivity.formatted(.relative(presentation: .named).locale(Locale(identifier: "fr_FR")))
        let place = session.worktreeName.map { "copie de travail · \($0)" }
            ?? session.gitBranch.flatMap { $0 == "HEAD" ? nil : "branche \($0)" }

        return HStack(spacing: 14) {
            CompanionView(state: state, color: accent, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text([label(for: state), when, place].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            Spacer()
            if session.isFromClaudeDesktop {
                Text("Claude Desktop")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            Image(systemName: "chevron.right")
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(14)
        .background(Theme.card.mix(with: .white, by: 0.03), in: .rect(cornerRadius: 16, style: .continuous))
        .contentShape(.rect(cornerRadius: 16))
    }

    private func label(for state: SessionState) -> String {
        switch state {
        case .waiting: "T'attend"
        case .working: "Travaille"
        case .sleeping: "Terminée"
        }
    }
}

func inlineMarkdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
}
