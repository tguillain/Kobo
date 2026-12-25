import Foundation

/// A Git worktree Claude Code made for a session under `<repository>/.claude/worktrees/<name>`,
/// and how far its branch is from the branch checked out in the repository.
public struct WorktreeStatus: Sendable, Hashable, Identifiable {
    public let name: String
    public let path: String
    public let repositoryPath: String
    public let branch: String
    /// The branch checked out in the repository, where the work is merged.
    public let baseBranch: String
    /// Commits on the worktree's branch that the base branch doesn't have.
    public let commitsAhead: Int
    /// Files changed in the worktree and not committed yet.
    public let uncommittedFiles: Int
    /// Files that differ from the base branch, committed or not.
    public let changedFiles: Int

    public var id: String { path }

    public var hasWork: Bool {
        commitsAhead > 0 || uncommittedFiles > 0
    }

    /// "3 commits et 2 fichiers modifiés": what the base branch doesn't have.
    public var work: String {
        let commits = commitsAhead == 0 ? "aucun commit" : commitsAhead == 1 ? "1 commit" : "\(commitsAhead) commits"
        let files = changedFiles == 0 ? "aucun fichier modifié" : changedFiles == 1 ? "1 fichier modifié" : "\(changedFiles) fichiers modifiés"
        return "\(commits) et \(files)"
    }

    /// The same as a sentence, or that everything is already in the base branch.
    public var summary: String {
        hasWork ? "\(work.prefix(1).uppercased() + work.dropFirst()), pas encore dans \(baseBranch)" : "Tout est déjà dans \(baseBranch)"
    }
}

/// What Git says of a worktree's folder.
public enum WorktreeState: Sendable, Equatable {
    case ready(WorktreeStatus)
    /// The folder is there, but on no branch: a rebase is under way, or a single commit was checked out.
    case detached(GitOperation?)
    /// The folder is there, but Git can't read it.
    case unreadable
    case missing

    public var status: WorktreeStatus? {
        if case .ready(let status) = self { status } else { nil }
    }

    public var summary: String {
        switch self {
        case .ready(let status): status.summary
        case .detached(let operation?): "\(operation.sentence) dans la copie : elle pourra être fusionnée ensuite"
        case .detached(nil): "La copie n'est sur aucune branche : rien à fusionner pour l'instant"
        case .unreadable: "Git n'arrive pas à lire cette copie"
        case .missing: "Copie supprimée"
        }
    }
}

/// Something Git started and that somebody still has to finish or give up.
public enum GitOperation: Sendable, Equatable {
    case merge
    case rebase
    case cherryPick
    case revert

    public var sentence: String {
        switch self {
        case .merge: "Une fusion est en cours"
        case .rebase: "Un rebase est en cours"
        case .cherryPick: "Un cherry-pick est en cours"
        case .revert: "Une annulation de commit est en cours"
        }
    }
}

public enum WorktreeError: LocalizedError, Equatable {
    case git(String)
    /// The merge stopped on these files; it was undone, so the base branch is as before.
    case conflicts([String])
    case noBaseBranch
    /// Somebody's own merge or rebase isn't finished, in the repository or in the worktree: nothing was touched.
    case unfinished(GitOperation, place: String)

    public var errorDescription: String? {
        switch self {
        case .git(let message):
            message
        case .conflicts(let files):
            "Conflit sur \(files.count == 1 ? "1 fichier" : "\(files.count) fichiers") (\(files.prefix(3).joined(separator: ", "))). La fusion a été annulée : rien n'a changé."
        case .noBaseBranch:
            "Le dépôt n'est sur aucune branche : impossible de savoir où fusionner."
        case .unfinished(let operation, let place):
            "\(operation.sentence) dans \(place), à finir ou à abandonner avant de fusionner. Kōbō n'a rien touché."
        }
    }
}
