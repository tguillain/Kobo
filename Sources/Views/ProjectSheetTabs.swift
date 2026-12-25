import GitWorktrees
import SwiftUI

// MARK: Rules

/// The project's CLAUDE.md, read and written in place.
struct RulesTab: View {
    let repositoryPath: String

    @State private var text = ""
    @State private var saved = ""
    @State private var exists = false
    @State private var error: String?

    private var rules: ProjectRules {
        ProjectRules(repositoryPath: repositoryPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    SheetHeading("CLAUDE.md")
                    Text("Lu automatiquement par chaque session.")
                        .typography(12, 16)
                        .foregroundStyle(Theme.secondaryText)
                }
                if text != saved {
                    Button("Annuler") { text = saved }
                        .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
                    Button(exists ? "Enregistrer" : "Créer CLAUDE.md", action: save)
                        .buttonStyle(.kobo(.primary, height: Theme.smallButtonHeight))
                        .keyboardShortcut("s", modifiers: .command)
                        .help("Enregistrer (⌘S)")
                } else if exists {
                    Button("Ouvrir dans l'éditeur") {
                        NSWorkspace.shared.open(rules.url)
                    }
                    .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
                }
            }
            .frame(minHeight: 38)

            if !exists && text.isEmpty {
                VStack(spacing: 8) {
                    Text("Ce projet n'a pas encore de règles.")
                        .typography(15, 20, .semibold)
                    Text("CLAUDE.md dit à chaque session comment travailler ici : le style, les commandes de build et de test, ce qu'il ne faut pas toucher.")
                        .typography(13, 19)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                    Button("Écrire les règles") {
                        text = ProjectRules.starter(projectName: URL(fileURLWithPath: repositoryPath).lastPathComponent)
                    }
                    .buttonStyle(.kobo(.primary))
                    .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextEditor(text: $text)
                    .font(.system(size: 13, design: .monospaced))
                    .lineSpacing(4)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 12)
                    .background(Theme.code, in: .rect(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel("Règles du projet")
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .typography(12, 16)
                }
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

/// The project's sessions: its Git worktrees first, then every session, then the archived ones, folded.
struct SessionsTab: View {
    @Environment(SessionStore.self) private var store
    let repositoryPath: String

    @State private var worktrees: [String] = []
    @State private var showsArchived = false

    var body: some View {
        let sessions = store.sessions(ofRepository: repositoryPath).filter { !store.isArchived($0) }
        let archived = store.archivedSessions(in: repositoryPath)

        LazyVStack(alignment: .leading, spacing: 0) {
            if !worktrees.isEmpty {
                SheetHeading("Copies de travail")
                    .padding(.bottom, 6)
                ForEach(worktrees, id: \.self) { name in
                    let owner = sessions.first { $0.worktreeName == name }
                    WorktreeRow(
                        repositoryPath: repositoryPath,
                        name: name,
                        title: owner?.title ?? "Copie de travail \(name)",
                        sessionID: owner?.id,
                        onRemoved: { Task { await loadWorktrees() } }
                    )
                    .separated(name != worktrees.first)
                }
            }
            if !sessions.isEmpty {
                SheetHeading("Sessions")
                    .padding(.top, worktrees.isEmpty ? 0 : 14)
                    .padding(.bottom, 6)
                ForEach(sessions) { session in
                    SessionRow(session: session)
                        .separated(session.id != sessions.first?.id)
                }
            }
            if store.needsWorktree(in: repositoryPath) {
                Text("Une session tourne déjà : la prochaine travaillera dans sa propre copie de travail Git.")
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.leading, 56)
                    .padding(.vertical, 8)
            }
            if !archived.isEmpty {
                Button {
                    withAnimation(.snappy) { showsArchived.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(archived.count == 1 ? "1 session archivée" : "\(archived.count) sessions archivées")
                            .typography(15, 20, .bold)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.secondaryText)
                            .rotationEffect(.degrees(showsArchived ? 90 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.top, 14)
                .padding(.bottom, 6)
                if showsArchived {
                    ForEach(archived) { session in
                        SessionRow(session: session)
                            .separated(session.id != archived.first?.id)
                    }
                }
            }
        }
        .task { await loadWorktrees() }
    }

    private func loadWorktrees() async {
        worktrees = await Worktrees.names(in: repositoryPath)
    }
}

extension View {
    /// The line above a row of the page, except the first.
    fileprivate func separated(_ isSeparated: Bool) -> some View {
        overlay(alignment: .top) {
            if isSeparated {
                Hairline().padding(.leading, 56)
            }
        }
    }
}

private struct SessionRow: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: SessionSummary

    var body: some View {
        let state = store.state(of: session)
        let isArchived = store.isArchived(session)

        Button {
            openWindow.session(session.id)
        } label: {
            SheetRow(alignment: .center) {
                CompanionView(state: state, color: store.looks.color(of: session.repositoryPath).color, size: 40)
            } content: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title)
                        .typography(14, 20, .semibold)
                    Text(detail(state))
                        .typography(12, 16)
                        .foregroundStyle(Theme.secondaryText)
                }
                .lineLimit(1)
            } trailing: {
                if isArchived {
                    Button("Remettre sur la toile") {
                        withAnimation(.snappy) { store.unarchive(session) }
                    }
                    .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .buttonStyle(.plain)
        .sessionMenu(session)
    }

    private func detail(_ state: SessionState) -> String {
        let label = switch state {
        case .waiting: "T'attend"
        case .working: session.focus
        case .sleeping: "Fait sa sieste"
        }
        let place = session.worktreeName.map { "copie de travail \($0)" }
            ?? session.gitBranch.flatMap { $0 == "HEAD" ? nil : "branche \($0)" }
        return [label, session.lastActivity.shortFrench, place, session.isFromClaudeDesktop ? "Claude Desktop" : nil]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

// MARK: Workflow

/// The project's workflow at a glance, its last runs, and the door to its editor.
struct WorkflowTab: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let repositoryPath: String
    @State private var workflow: Workflow?

    private var history: [WorkflowRunRecord] {
        _ = store.workflowHistoryVersion
        return store.workflowHistory.records(in: repositoryPath).filter { record in
            record.id != store.latestRun(in: repositoryPath)?.id
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SheetHeading(workflow?.name ?? "Pas encore de workflow")
                Button(workflow == nil ? "Créer un workflow" : "Ouvrir l'éditeur") {
                    openWindow(value: WorkflowReference(repositoryPath: repositoryPath))
                }
                .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
            }
            if let workflow {
                FlowLayout(spacing: 8) {
                    ForEach(Array(workflow.orderedBlocks.enumerated()), id: \.element.id) { index, block in
                        HStack(spacing: 8) {
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Theme.secondaryText)
                            }
                            WorkflowKindIcon(kind: block.kind, size: 16)
                            Text(block.title)
                                .typography(13, 18)
                                .foregroundStyle(block.isDisabled ? Theme.secondaryText : Theme.text)
                                .strikethrough(block.isDisabled)
                        }
                    }
                }
                .padding(.top, 12)
                if let trigger = workflow.trigger, trigger.startMode != .manual {
                    Text("Part tout seul : \(trigger.startSummary.lowercased()), quand Kōbō est ouvert.")
                        .typography(12, 16)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.top, 12)
                }
                if let run = store.latestRun(in: repositoryPath) {
                    WorkflowRunRow(run: run)
                        .padding(.top, 14)
                } else {
                    Text("Lance-le depuis l'éditeur, ou lance une idée de ce projet : elle passera par ce workflow.")
                        .typography(12, 16)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.top, 12)
                }
                let history = history
                if !history.isEmpty {
                    SheetHeading("Dernières exécutions")
                        .padding(.top, 24)
                        .padding(.bottom, 6)
                    ForEach(history) { record in
                        WorkflowHistoryRow(record: record)
                            .separated(record.id != history.first?.id)
                    }
                }
            } else {
                Text("Un workflow décrit comment une idée devient du code livré : les étapes de Claude, ce que vérifie Kōbō, et quand il attend ton feu vert. L'éditeur propose des modèles pour démarrer.")
                    .typography(13, 19)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { workflow = WorkflowDocument.read(in: repositoryPath) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            workflow = WorkflowDocument.read(in: repositoryPath)
        }
    }
}
