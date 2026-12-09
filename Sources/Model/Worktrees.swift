import Foundation

/// A Git worktree Claude Code made for a session under `<repository>/.claude/worktrees/<name>`,
/// and how far its branch is from the branch checked out in the repository.
struct WorktreeStatus: Sendable, Hashable, Identifiable {
    let name: String
    let path: String
    let repositoryPath: String
    let branch: String
    /// The branch checked out in the repository, where the work is merged.
    let baseBranch: String
    /// Commits on the worktree's branch that the base branch doesn't have.
    let commitsAhead: Int
    /// Files changed in the worktree and not committed yet.
    let uncommittedFiles: Int

    var id: String { path }

    var hasWork: Bool {
        commitsAhead > 0 || uncommittedFiles > 0
    }

    /// "3 commits et 2 fichiers pas encore fusionnés dans main", or that everything is already in it.
    var summary: String {
        var parts: [String] = []
        if commitsAhead > 0 {
            parts.append(commitsAhead == 1 ? "1 commit" : "\(commitsAhead) commits")
        }
        if uncommittedFiles > 0 {
            parts.append(uncommittedFiles == 1 ? "1 fichier modifié" : "\(uncommittedFiles) fichiers modifiés")
        }
        guard !parts.isEmpty else {
            return "Tout est déjà dans \(baseBranch)"
        }
        return parts.joined(separator: " et ") + " pas encore dans \(baseBranch)"
    }
}

enum WorktreeError: LocalizedError {
    case git(String)
    /// The merge stopped on these files; it was undone, so the base branch is as before.
    case conflicts([String])
    case noBaseBranch

    var errorDescription: String? {
        switch self {
        case .git(let message):
            message
        case .conflicts(let files):
            "Conflit sur \(files.count == 1 ? "1 fichier" : "\(files.count) fichiers") (\(files.prefix(3).joined(separator: ", "))). La fusion a été annulée : rien n'a changé."
        case .noBaseBranch:
            "Le dépôt n'est sur aucune branche : impossible de savoir où fusionner."
        }
    }
}

/// Reads, merges and removes the worktrees of a repository with the `git` command.
enum Worktrees {
    static let marker = "/.claude/worktrees/"

    /// The worktrees Claude Code made in this repository, with their state.
    static func list(in repositoryPath: String) async -> [WorktreeStatus] {
        let output = await git(["worktree", "list", "--porcelain"], in: repositoryPath)
        guard output.succeeded else {
            return []
        }
        let paths = output.text
            .split(separator: "\n")
            .compactMap { $0.hasPrefix("worktree ") ? String($0.dropFirst("worktree ".count)) : nil }
            .filter { $0.contains(marker) }
        var statuses: [WorktreeStatus] = []
        for path in paths {
            let name = URL(fileURLWithPath: path).lastPathComponent
            if let status = await status(repositoryPath: repositoryPath, name: name) {
                statuses.append(status)
            }
        }
        return statuses
    }

    static func path(repositoryPath: String, name: String) -> String {
        URL(fileURLWithPath: repositoryPath).appending(path: ".claude/worktrees/\(name)").path
    }

    /// The state of one worktree, or nil when it no longer exists.
    static func status(repositoryPath: String, name: String) async -> WorktreeStatus? {
        let path = path(repositoryPath: repositoryPath, name: name)
        guard FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        let branch = await git(["rev-parse", "--abbrev-ref", "HEAD"], in: path).text
        guard !branch.isEmpty, branch != "HEAD" else {
            return nil
        }
        let base = await git(["rev-parse", "--abbrev-ref", "HEAD"], in: repositoryPath).text
        let ahead = await git(["rev-list", "--count", "\(base)..\(branch)"], in: repositoryPath).text
        let changes = await git(["status", "--porcelain"], in: path).text
        return WorktreeStatus(
            name: name,
            path: path,
            repositoryPath: repositoryPath,
            branch: branch,
            baseBranch: base,
            commitsAhead: Int(ahead) ?? 0,
            uncommittedFiles: changes.split(separator: "\n").count
        )
    }

    /// Commits what is left in the worktree, then merges its branch into the repository's branch.
    /// On a conflict the merge is undone, so the repository is left exactly as it was.
    static func merge(_ worktree: WorktreeStatus, title: String) async throws {
        guard !worktree.baseBranch.isEmpty, worktree.baseBranch != "HEAD" else {
            throw WorktreeError.noBaseBranch
        }
        if worktree.uncommittedFiles > 0 {
            try await run(["add", "-A"], in: worktree.path)
            try await run(["commit", "-m", title], in: worktree.path)
        }
        let merge = await git(
            ["merge", "--no-ff", "-m", "Fusion de la copie de travail \(worktree.name) : \(title)", worktree.branch],
            in: worktree.repositoryPath
        )
        guard !merge.succeeded else {
            return
        }
        let conflicted = await git(["diff", "--name-only", "--diff-filter=U"], in: worktree.repositoryPath).text
            .split(separator: "\n").map(String.init)
        if !conflicted.isEmpty {
            _ = await git(["merge", "--abort"], in: worktree.repositoryPath)
            throw WorktreeError.conflicts(conflicted)
        }
        throw WorktreeError.git(merge.message)
    }

    /// Removes the worktree folder and its branch. Without `discardingWork`, Git refuses to drop a branch that isn't merged.
    static func remove(_ worktree: WorktreeStatus, discardingWork: Bool) async throws {
        // Check before touching anything, so a refusal never leaves the folder gone and the branch behind.
        if !discardingWork, let current = await status(repositoryPath: worktree.repositoryPath, name: worktree.name), current.hasWork {
            throw WorktreeError.git("La copie \(worktree.name) a du travail qui n'est pas dans \(current.baseBranch) : fusionne-la d'abord.")
        }
        _ = await git(["worktree", "unlock", worktree.path], in: worktree.repositoryPath)
        if discardingWork {
            try await run(["worktree", "remove", "--force", worktree.path], in: worktree.repositoryPath)
        } else {
            try await run(["worktree", "remove", worktree.path], in: worktree.repositoryPath)
        }
        try await run(["branch", discardingWork ? "-D" : "-d", worktree.branch], in: worktree.repositoryPath)
    }

    /// Makes a worktree the way Claude Code does (folder under .claude/worktrees, branch worktree-<name>),
    /// from the repository's current commit, and returns its path.
    static func create(repositoryPath: String, name: String) async throws -> String {
        let path = path(repositoryPath: repositoryPath, name: name)
        try await run(["worktree", "add", "-b", "worktree-\(name)", path, "HEAD"], in: repositoryPath)
        return path
    }

    // MARK: git

    private struct Output: Sendable {
        let status: Int32
        let text: String
        let error: String

        var succeeded: Bool { status == 0 }
        var message: String {
            let message = error.isEmpty ? text : error
            return message.isEmpty ? "git a échoué (code \(status))." : message
        }
    }

    private static func run(_ arguments: [String], in directory: String) async throws {
        let output = await git(arguments, in: directory)
        guard output.succeeded else {
            throw WorktreeError.git(output.message)
        }
    }

    private static func git(_ arguments: [String], in directory: String) async -> Output {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: directory)
            let out = Pipe()
            let err = Pipe()
            process.standardOutput = out
            process.standardError = err
            do {
                try process.run()
            } catch {
                return Output(status: -1, text: "", error: error.localizedDescription)
            }
            let text = out.fileHandleForReading.readDataToEndOfFile()
            let error = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Output(
                status: process.terminationStatus,
                text: String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                error: String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }.value
    }
}
