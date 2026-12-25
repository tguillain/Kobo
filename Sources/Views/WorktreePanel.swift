import GitWorktrees
import SwiftUI

/// A session's own Git worktree and what to do with it once the work is done:
/// merge it into the repository's branch, then remove it, or throw it away.
@Observable
@MainActor
final class WorktreeModel {
    enum Confirmation: Identifiable {
        case merge
        case remove
        case discard

        var id: Self { self }
    }

    let repositoryPath: String
    let name: String
    /// The session working in the worktree: stopped before removal, asked to solve conflicts.
    let sessionID: String?
    /// What Git says of the copy; nil until it was read.
    private(set) var state: WorktreeState?
    /// Files Git ignores that would go with the folder, read when its removal is asked for.
    private var ignoredFiles: [String] = []
    private(set) var isWorking = false
    private(set) var notice: String?
    private(set) var conflicts: [String] = []
    var confirmation: Confirmation?

    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored var onRemoved: () -> Void = {}

    init(repositoryPath: String, name: String, sessionID: String?, store: SessionStore) {
        self.repositoryPath = repositoryPath
        self.name = name
        self.sessionID = sessionID
        self.store = store
    }

    /// Reads Git every few seconds while the worktree is on screen.
    func follow() async {
        while !Task.isCancelled {
            await reload()
            try? await Task.sleep(for: .seconds(4))
        }
    }

    private func reload() async {
        state = await Worktrees.state(repositoryPath: repositoryPath, name: name)
    }

    var status: WorktreeStatus? {
        state?.status
    }

    /// Asks for a confirmation that says all there is to lose.
    func ask(_ kind: Confirmation) {
        Task {
            if kind != .merge, let status {
                ignoredFiles = await Worktrees.ignoredFiles(in: status)
            }
            confirmation = kind
        }
    }

    private var live: LiveSession? {
        sessionID.flatMap { store.live[$0] }
    }

    var isBusy: Bool {
        live?.isBusy == true || isWorking
    }

    var detail: String {
        if let notice {
            return notice
        }
        return state?.summary ?? "Lecture de Git…"
    }

    var confirmationTitle: String {
        switch confirmation {
        case .merge: "Fusionner dans \(status?.baseBranch ?? "la branche") ?"
        case .remove: "Supprimer la copie \(name) ?"
        case .discard: "Supprimer la copie sans la fusionner ?"
        case nil: ""
        }
    }

    func confirmationMessage(_ kind: Confirmation) -> String {
        guard let status else {
            return ""
        }
        switch kind {
        case .merge:
            let commit = switch status.uncommittedFiles {
            case 0: ""
            case 1: "1 fichier n'est pas encore commité : il le sera d'abord dans la copie. "
            default: "\(status.uncommittedFiles) fichiers ne sont pas encore commités : ils le seront d'abord dans la copie. "
            }
            return "\(status.work.prefix(1).uppercased() + status.work.dropFirst()) dans la copie de travail \(name). \(commit)En cas de conflit, rien ne change."
        case .remove:
            return "Tout est déjà dans \(status.baseBranch) : seuls le dossier et la branche \(status.branch) disparaissent.\(ignoredWords)"
        case .discard:
            return "Ce qui n'est pas dans \(status.baseBranch) sera perdu : \(status.work).\(ignoredWords)"
        }
    }

    /// Git doesn't count the files it ignores, and nothing brings them back: a `.env`, a local database.
    private var ignoredWords: String {
        guard !ignoredFiles.isEmpty else {
            return ""
        }
        let shown = 8
        let rest = ignoredFiles.count - shown
        let more = rest <= 0 ? "" : rest == 1 ? "\net 1 autre" : "\net \(rest) autres"
        return "\n\nCe que Git ignore dans ce dossier sera perdu aussi :\n\(ignoredFiles.prefix(shown).joined(separator: "\n"))\(more)"
    }

    /// Does what was confirmed. `title` is used as the commit and merge message.
    func confirm(_ kind: Confirmation, title: String) {
        isWorking = true
        notice = nil
        Task {
            do {
                switch kind {
                case .merge: try await merge(title: title)
                case .remove: try await remove(discarding: false)
                case .discard: try await remove(discarding: true)
                }
            } catch WorktreeError.conflicts(let files) {
                conflicts = files
                notice = WorktreeError.conflicts(files).errorDescription
            } catch {
                notice = error.localizedDescription
            }
            isWorking = false
            await reload()
        }
    }

    private func merge(title: String) async throws {
        guard let status else {
            return
        }
        try await Worktrees.merge(status, title: title)
        conflicts = []
        let count = status.commitsAhead + (status.uncommittedFiles > 0 ? 1 : 0)
        notice = "Fusionnée dans \(status.baseBranch) (\(count == 1 ? "1 commit" : "\(count) commits")). La copie peut être supprimée."
    }

    private func remove(discarding: Bool) async throws {
        guard let status else {
            return
        }
        live?.stop()
        try await Worktrees.remove(status, discardingWork: discarding)
        notice = WorktreeState.missing.summary
        state = .missing
        onRemoved()
    }

    func askToResolve() {
        guard let sessionID, let status else {
            return
        }
        let files = conflicts.joined(separator: ", ")
        let text = "Je veux fusionner ta copie de travail dans \(status.baseBranch), mais il y a des conflits sur \(files). Intègre \(status.baseBranch) dans ta branche (git merge \(status.baseBranch)), résous les conflits, vérifie que tout marche, puis commite."
        store.liveSession(for: sessionID, projectPath: status.path).send(text, resume: true)
        conflicts = []
        notice = "Demandé à Claude. Fusionne quand il a fini."
    }

    func dismissNotice() {
        notice = nil
    }
}

extension View {
    /// Asks before merging or removing a worktree, saying how much work is at stake.
    func worktreeConfirmation(_ model: WorktreeModel, title: String) -> some View {
        confirmationDialog(model.confirmationTitle, isPresented: Binding(
            get: { model.confirmation != nil },
            set: { if !$0 { model.confirmation = nil } }
        ), presenting: model.confirmation) { kind in
            switch kind {
            case .merge:
                Button("Fusionner") { model.confirm(.merge, title: title) }
            case .remove:
                Button("Supprimer la copie", role: .destructive) { model.confirm(.remove, title: title) }
            case .discard:
                Button("Supprimer quand même", role: .destructive) { model.confirm(.discard, title: title) }
            }
            Button("Annuler", role: .cancel) {}
        } message: { kind in
            Text(model.confirmationMessage(kind))
        }
    }
}

/// What can be done with a worktree besides merging it.
struct WorktreeActions: View {
    let model: WorktreeModel

    var body: some View {
        if let status = model.status {
            Button("Afficher dans le Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: status.path)])
            }
            Divider()
            Button("Supprimer la copie…") { model.ask(.remove) }
                .disabled(model.isBusy || status.hasWork)
            Button("Supprimer sans fusionner…", role: .destructive) { model.ask(.discard) }
                .disabled(model.isBusy || !status.hasWork)
        }
    }
}

/// A worktree in the sessions of a project's page.
struct WorktreeRow: View {
    @Environment(SessionStore.self) private var store
    let repositoryPath: String
    let name: String
    let title: String
    let sessionID: String?
    let onRemoved: () -> Void

    @State private var model: WorktreeModel?

    var body: some View {
        SheetRow(alignment: .center) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 17))
                .foregroundStyle(Theme.secondaryText)
                .frame(maxHeight: .infinity)
        } content: {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .typography(14, 20, .semibold)
                    .lineLimit(1)
                Text(model?.detail ?? "Lecture de Git…")
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        } trailing: {
            if let model {
                actions(model)
                    .worktreeConfirmation(model, title: title)
            }
        }
        .task(id: name) {
            let model = WorktreeModel(repositoryPath: repositoryPath, name: name, sessionID: sessionID, store: store)
            model.onRemoved = onRemoved
            self.model = model
            await model.follow()
        }
    }

    @ViewBuilder
    private func actions(_ model: WorktreeModel) -> some View {
        HStack(spacing: 8) {
            if model.isWorking {
                ProgressView()
                    .controlSize(.small)
            }
            if let status = model.status {
                if !model.conflicts.isEmpty, sessionID != nil {
                    Button("Demander à Claude de résoudre", action: model.askToResolve)
                        .help("Claude intègre \(status.baseBranch) dans sa copie et règle les conflits ; tu fusionnes ensuite")
                }
                if status.hasWork {
                    Button("Fusionner dans \(status.baseBranch)…") { model.ask(.merge) }
                        .help(model.isBusy ? "Attends que Claude ait fini" : "Ramener ce travail dans \(status.baseBranch)")
                } else {
                    Button("Supprimer la copie…") { model.ask(.remove) }
                        .help("Tout est dans \(status.baseBranch) : la copie ne sert plus")
                }
                Menu {
                    WorktreeActions(model: model)
                } label: {
                    IconLabel(symbol: "ellipsis", size: Theme.smallButtonHeight, iconSize: 13, backdrop: .filled)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Autres actions sur la copie de travail")
            }
        }
        .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
        .disabled(model.isBusy)
    }
}
