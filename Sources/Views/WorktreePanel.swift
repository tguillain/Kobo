import AppKit
import SwiftUI

/// A session's own Git worktree and what to do with it once the work is done:
/// merge it into the repository's branch, then remove it — or throw it away.
struct WorktreePanel: View {
    @Environment(SessionStore.self) private var store
    let repositoryPath: String
    let name: String
    /// Used as the commit and merge message.
    let title: String
    /// The session working in the worktree: stopped before removal, asked to solve conflicts.
    let sessionID: String?
    let accent: Color
    var onRemoved: () -> Void = {}

    @State private var status: WorktreeStatus?
    @State private var hasLoaded = false
    @State private var isWorking = false
    @State private var notice: String?
    @State private var conflicts: [String] = []
    @State private var confirmation: Confirmation?
    @State private var reload = 0

    private enum Confirmation: Identifiable {
        case merge
        case remove
        case discard

        var id: Self { self }
    }

    private var live: LiveSession? {
        sessionID.flatMap { store.live[$0] }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 30, height: 30)
                .background(accent.opacity(0.14), in: .rect(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Copie de travail \(name)")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(conflicts.isEmpty ? Theme.secondaryText : .orange)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if isWorking {
                ProgressView()
                    .controlSize(.small)
            }
            actions
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .task(id: reload) {
            while !Task.isCancelled {
                status = await Worktrees.status(repositoryPath: repositoryPath, name: name)
                hasLoaded = true
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .confirmationDialog(confirmationTitle, isPresented: Binding(
            get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { kind in
            switch kind {
            case .merge:
                Button("Fusionner") { perform(merge) }
            case .remove:
                Button("Supprimer la copie", role: .destructive) { perform { try await remove(discarding: false) } }
            case .discard:
                Button("Supprimer quand même", role: .destructive) { perform { try await remove(discarding: true) } }
            }
            Button("Annuler", role: .cancel) {}
        } message: { kind in
            Text(confirmationMessage(kind))
        }
    }

    private var detail: String {
        if let notice {
            return notice
        }
        guard let status else {
            return hasLoaded ? "Copie supprimée" : "Lecture de Git…"
        }
        return status.summary
    }

    @ViewBuilder
    private var actions: some View {
        if let status {
            let isBusy = live?.isBusy == true || isWorking
            if !conflicts.isEmpty, sessionID != nil {
                Button("Demander à Claude de résoudre", action: askToResolve)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(isBusy)
                    .help("Claude intègre \(status.baseBranch) dans sa copie et règle les conflits ; tu fusionnes ensuite")
            }
            if status.hasWork {
                Button("Fusionner dans \(status.baseBranch)") { confirmation = .merge }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .buttonBorderShape(.capsule)
                    .disabled(isBusy)
                    .help(isBusy ? "Attends que Claude ait fini" : "Ramener ce travail dans \(status.baseBranch)")
            } else {
                Button("Supprimer la copie") { confirmation = .remove }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(isBusy)
                    .help("Tout est dans \(status.baseBranch) : la copie ne sert plus")
            }
            Menu {
                Button("Afficher dans le Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: status.path)])
                }
                Divider()
                Button("Supprimer sans fusionner…", role: .destructive) { confirmation = .discard }
                    .disabled(isBusy || !status.hasWork)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
        }
    }

    private var confirmationTitle: String {
        switch confirmation {
        case .merge: "Fusionner la copie \(name) dans \(status?.baseBranch ?? "la branche") ?"
        case .remove: "Supprimer la copie \(name) ?"
        case .discard: "Supprimer la copie sans la fusionner ?"
        case nil: ""
        }
    }

    private func confirmationMessage(_ kind: Confirmation) -> String {
        guard let status else {
            return ""
        }
        switch kind {
        case .merge:
            if status.uncommittedFiles > 0 {
                return "Les fichiers modifiés seront d'abord commités dans la copie, puis tout sera fusionné dans \(status.baseBranch). En cas de conflit, rien ne change."
            }
            return "Ses commits seront fusionnés dans \(status.baseBranch). En cas de conflit, rien ne change."
        case .remove:
            return "Tout est déjà dans \(status.baseBranch) : seuls le dossier et la branche \(status.branch) disparaissent."
        case .discard:
            return "Ce qui n'est pas dans \(status.baseBranch) sera perdu : \(status.summary.lowercased())."
        }
    }

    private func perform(_ work: @escaping () async throws -> Void) {
        isWorking = true
        notice = nil
        Task {
            do {
                try await work()
            } catch WorktreeError.conflicts(let files) {
                conflicts = files
                notice = WorktreeError.conflicts(files).errorDescription
            } catch {
                notice = error.localizedDescription
            }
            isWorking = false
            reload += 1
        }
    }

    private func merge() async throws {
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
        notice = "Copie supprimée"
        self.status = nil
        onRemoved()
    }

    private func askToResolve() {
        guard let sessionID, let status else {
            return
        }
        let files = conflicts.joined(separator: ", ")
        let text = "Je veux fusionner ta copie de travail dans \(status.baseBranch), mais il y a des conflits sur \(files). Intègre \(status.baseBranch) dans ta branche (git merge \(status.baseBranch)), résous les conflits, vérifie que tout marche, puis commite."
        store.liveSession(for: sessionID, projectPath: status.path).send(text, resume: true)
        conflicts = []
        notice = "Demandé à Claude. Fusionne quand il a fini."
    }
}
